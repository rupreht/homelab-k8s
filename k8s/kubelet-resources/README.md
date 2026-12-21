# kubelet-resources — резервы памяти/CPU и пороги вытеснения kubelet

Компонент закрывает инцидент 21.12.2026 (`nuc3`, 4 CPU / ~3.9 GiB, дважды
уходила в `NodeNotReady`): у kubelet не было резервов (`systemReserved = 0`,
`kubeReserved = 0`) и стоял дефолтный `evictionHard` `memory.available < 100Mi`,
поэтому page cache подов вытеснял control-plane. Change:
`openspec/changes/nuc3-node-memory-resilience/` (design D1).

## Файлы

| Файл | Назначение |
| --- | --- |
| `patch-kubelet-config.py` | Идемпотентный патч `kube-system/kubelet-config` (`data.kubelet`) — источник KubeletConfiguration для `kubeadm join/upgrade`; бэкап `/tmp/kubelet-config-<timestamp>.yaml`, `--rollback <backup>` |
| `apply-node-config.sh` | Пер-нодовый скрипт (root, по одной ноде): читает `data.kubelet` из `kubelet-config` через `/etc/kubernetes/admin.conf`, сверяет с `/var/lib/kubelet/config.yaml`, бэкапит в `/var/backups/kubelet-resources-<timestamp>/`, атомарно обновляет конфиг, перезапускает `kubelet`, ждёт `Ready`; `--rollback <backup>` |
| `README.md` | Этот документ |

Значения (design D1, одинаковые для всех трёх нод):

| Параметр | Значение |
| --- | --- |
| `systemReserved` | `cpu: 250m`, `memory: 512Mi`, `ephemeral-storage: 1Gi` |
| `kubeReserved` | `cpu: 500m`, `memory: 512Mi`, `ephemeral-storage: 1Gi` |
| `evictionHard` | `memory.available: 300Mi`, `nodefs.available: 10%`, `imagefs.available: 15%` |
| `evictionSoft` / grace | `memory.available: 500Mi` / `1m` |
| `evictionPressureTransitionPeriod` | `30s` |

После резервов на `nuc3` (capacity `3946636Ki`): allocatable memory
`2590860Ki` (`3946636Ki − 512Mi − 512Mi − 300Mi`), `kubepods.slice/memory.max`
`2967613440` байт (`3946636Ki − 512Mi − 512Mi`).

## Предварительные требования

1. Кластер поднят, все три ноды `Ready`: `kubectl get nodes` → `nuc1`, `nuc2`,
   `nuc3` `Ready`, версия `v1.36.8`.
2. На рабочей машине есть `kubectl` с доступом администратора (`kubectl auth
   whoami` → `kubernetes-admin`), `python3`.
3. На нодах доступен SSH с `sudo` без пароля, есть `/etc/kubernetes/admin.conf`,
   `kubectl`, `python3`; `systemctl is-active kubelet` → `active`.
4. Кворум etcd 2/3 и все три ноды `Ready` до начала раскатки:
   `kubectl -n kube-system exec etcd-nuc1 -- etcdctl ... member list -w table` →
   3 `started`.
5. До начала изменений сняты бэкапы: etcd snapshot и
   `kubectl -n kube-system get cm kubelet-config -o yaml >
   /tmp/kubelet-config-before.yaml`.

## Установка

Порядок важен: сначала ConfigMap (источник истины), затем ноды по одной
(`nuc1 → nuc2 → nuc3`), между нодами проверять `Ready` и кворум etcd.

```bash
# 1. Патч ConfigMap (идемпотентно; бэкап в /tmp/kubelet-config-<ts>.yaml)
python3 k8s/kubelet-resources/patch-kubelet-config.py

# 2. Ноды по одной: скопировать скрипт и запустить на ноде
scp k8s/kubelet-resources/apply-node-config.sh 192.168.88.11:/tmp/
ssh 192.168.88.11 'sudo bash /tmp/apply-node-config.sh'
# → проверить: kubectl get node nuc1 -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' == True,
#   etcdctl endpoint health --cluster → все healthy, kubectl -n kube-system get pods | rg kube-apiserver
scp k8s/kubelet-resources/apply-node-config.sh 192.168.88.12:/tmp/
ssh 192.168.88.12 'sudo bash /tmp/apply-node-config.sh'
scp k8s/kubelet-resources/apply-node-config.sh 192.168.88.13:/tmp/
ssh 192.168.88.13 'sudo bash /tmp/apply-node-config.sh'
```

## Проверка

```bash
# ConfigMap содержит резервы и пороги
kubectl -n kube-system get cm kubelet-config -o jsonpath='{.data.kubelet}' \
  | rg -n 'systemReserved|kubeReserved|memory.available|evictionSoft|30s'

# На каждой ноде локальный конфиг содержит резервы
ssh 192.168.88.11 'sudo awk "/systemReserved|kubeReserved|memory.available|evictionSoft|gracePeriod|30s/memory: 512Mi/" /var/lib/kubelet/config.yaml'

# Allocatable и лимит kubepods
kubectl get nodes -o custom-columns=NAME:.metadata.name,MEM:.status.allocatable.memory
ssh 192.168.88.13 'cat /sys/fs/cgroup/kubepods.slice/memory.max'
```

Ожидаемо: в `data.kubelet` и в `/var/lib/kubelet/config.yaml` на всех трёх
нодах есть `systemReserved`/`kubeReserved` (`memory: 512Mi`),
`evictionHard.memory.available: 300Mi`, `evictionSoft.memory.available: 500Mi`
с `gracePeriod: 1m`, `evictionPressureTransitionPeriod: 30s`;
`allocatable.memory` у каждой ноды уменьшился на `1324Mi`
(`nuc3` → `2590860Ki`), `kubepods.slice/memory.max` на `nuc3` равен
`2967613440`; повторный запуск `patch-kubelet-config.py` и
`apply-node-config.sh` печатает «уже обновлён»/«уже актуально» и не меняет
файлы, `kubelet` не перезапускается.

## Полезные параметры

| Параметр | Где задаётся | Назначение |
| --- | --- | --- |
| `kubelet-config` ConfigMap | `patch-kubelet-config.py` (`TOP_SCALARS`, `MAPPING_BLOCKS`) | Значения резервов/порогов; источник для `kubeadm join/upgrade` |
| `/var/lib/kubelet/config.yaml` | `apply-node-config.sh` | Локальный конфиг, который читает kubelet |
| `/tmp/kubelet-config-<ts>.yaml` | `patch-kubelet-config.py` | Бэкап ConfigMap до патча (аргумент `--rollback`) |
| `/var/backups/kubelet-resources-<ts>/config.yaml` | `apply-node-config.sh` | Бэкап локального конфига ноды (аргумент `--rollback`) |

`apply-node-config.sh` сохраняет локальный непустой
`containerRuntimeEndpoint` (`unix:///var/run/containerd/containerd.sock`), если
в ConfigMap это поле пустое (`""`) — иначе kubelet не найдёт CRI-сокет.

## Диагностика

- `systemctl status kubelet` / `journalctl -u kubelet -n 50 --no-pager` — статус
  и ошибки парсинга конфига после раскатки.
- `kubectl get node <нода> -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}'`
  → `True`; `kubectl describe node <нода> | rg -n 'Allocatable' -A 6` → память
  уменьшена на резервы.
- `kubectl -n kube-system get cm kubelet-config -o yaml | rg -n
  'systemReserved|evictionHard'` — если пусто, ConfigMap не пропатчен
  (`patch-kubelet-config.py`).
- На `nuc3` в `/sys/fs/cgroup/kubepods.slice/memory.events` счётчик `max` не
  должен расти под штатной нагрузкой; `awk '/MemAvailable/{print
  int($2/1024)}' /proc/meminfo` ≥ 500 (MiB).
- Если после рестарта kubelet нода не `Ready` — откатить конфиг на ноде
  (`apply-node-config.sh --rollback <каталог бэкапа>`) и проверить
  `journalctl -u kubelet`.

## Удаление / откат

```bash
# 1. Откатить конфиг на нодах по одной (nuc1 → nuc2 → nuc3)
ssh 192.168.88.11 'sudo bash /tmp/apply-node-config.sh --rollback /var/backups/kubelet-resources-<ts>'

# 2. Вернуть kube-system/kubelet-config из бэкапа
python3 k8s/kubelet-resources/patch-kubelet-config.py --rollback /tmp/kubelet-config-<timestamp>.yaml
```

Ожидаемо: `kubectl get node <нода> -o jsonpath='{.status.available.memory}'`
(и `allocatable.memory`) вернулся к значению до изменений
(`nuc3` — `3844236Ki`), `kubelet` `active`, ноды `Ready`, etcd 3/3 healthy.
Бэкапы в `/tmp` и `/var/backups/kubelet-resources-*` после отката можно
удалить вручную; после отката ConfigMap новые ноды при `kubeadm join` снова
получат KubeletConfiguration без резервов.

# Добавление нод — nuc3, третья control-plane нода (`192.168.88.13`)

Runbook: как ввести третий Intel NUC в лабораторию — от DHCP-резервации до
`ESTABLISHED` BGP-сессии и thin-pool под тома TopoLVM на новой ноде.

> **Выполнено 02.12.2026 (шаги 1–4, 6–7):** `nuc3` в кластере — `Ready control-plane`,
> etcd — 3 участника (кворум 2/3), на MikroTik 3× `ESTABLISHED`, пир на самой ноде
> — `established`; `lvmd` и `topolvm-node` работают на всех трёх нодах.
> **Не выполнено:** шаг 5 в части `vip_interface` — манифест
> kube-vip на `nuc3` скопирован, но `vip_interface` остался `wlp0s20f3`, а
> интерфейс ноды — `wlo1` (нужен `sed` из шага 5 + `systemctl restart kubelet`).
> Runbook оставлен как памятка для повторного ввода или добавления следующей ноды.
>
> Для нод, установленных из [`../images/onprem/README.md`](../images/onprem/README.md):
> шаги bootstrap (containerd/kubeadm) и автоустановка стека уже выполнены;
> `kubeadm init` на `nuc1` делается автоматически (`nuc-bootstrap`), а после
> `kubeadm join --control-plane` юнит `nuc-stack` при числе нод ≤ 3 сам снимает
> taint control-plane со всех нод. Ручная команда ниже нужна только для
> кластера > 3 нод или при отладке.

## Что меняется по шагам

| Слой | Изменение | Где описано |
| --- | --- | --- |
| MikroTik DHCP | статический lease `192.168.88.13` → MAC `nuc3` | [`../mikrotik/dhcp-reservations.rsc`](../mikrotik/dhcp-reservations.rsc) |
| ОС | Debian 13.8, hostname `nuc3`, VG `nuc-vg` | [`usb-install-debian.md`](usb-install-debian.md) |
| Нода | containerd 2.4.2, kubeadm/kubelet/kubectl v1.36.8, swap off | [`bootstrap-nodes.md`](bootstrap-nodes.md) |
| Кластер | `kubeadm join --control-plane` + kube-vip static pod | [`../k8s/kube-vip/README.md`](../k8s/kube-vip/README.md) |
| Cilium BGP | ничего менять не нужно: `nodeSelector` — `kubernetes.io/os: linux` | [`../k8s/cilium/bgp-cluster-config.yaml`](../k8s/cilium/bgp-cluster-config.yaml) |
| MikroTik BGP | третья eBGP-сессия `nuc3` (`n3ip` уже задан) | [`../mikrotik/bgp.rsc`](../mikrotik/bgp.rsc) |
| Хранилище | thin-pool `nuc-vg/topolvm_thinpool` на новой ноде, `lvmd`/`topolvm-node` поднимаются сами | [`../k8s/storage/topolvm/README.md`](../k8s/storage/topolvm/README.md) |

## Предварительные требования

1. NUC физически подключён к LAN `192.168.88.0/24`, BIOS: VT-x/VT-d **on**,
   Secure Boot **off** (см. [`usb-install-debian.md`](usb-install-debian.md)).
2. Известен MAC сетевого интерфейса ноды (проверяется на ноде:
   `cat /sys/class/net/<iface>/address`) — он вписан в `n3mac` в
   `mikrotik/dhcp-reservations.rsc`. В git хранится заглушка
   `AA:BB:CC:DD:EE:33`, реальный MAC — только в рабочей копии.
3. Кластер жив, API доступен через VIP:
   `curl -k https://192.168.88.2:6443/livez` → `ok`.
4. `kubectl` на рабочей машине настроен на VIP (см.
   [`../k8s/kube-vip/README.md`](../k8s/kube-vip/README.md)).
5. `admin.conf` на `nuc1` доступен — `kubeadm join` берёт токен и
   `certificate-key` с существующей control-plane ноды.

## Шаг 1. Резервация `.13` на MikroTik

1. В `mikrotik/dhcp-reservations.rsc` проверьте `SETTINGS`: `dhcpServer`,
   `poolName`, `n3mac` = реальный MAC, `n3ip = 192.168.88.13`.
2. Импорт (идемпотентен, старые lease нод пересоздаются):

```text
/import file=dhcp-reservations.rsc
```

3. Проверка на роутере:

```text
/ip/dhcp-server/lease/print where comment~"k8s"
```

Ожидаемо: три статических записи без флага `D` — `nuc1` `.11`, `nuc2` `.12`,
`nuc3` `.13`.

> Скрипт **не** трогает уже выданные аренды, пока клиент их не продлит; новая
> нода получит `.13` при первом DHCP-запросе инсталлятора. Если `nuc3` успела
> получить адрес из динамического пула — после импорта перезагрузите её
> (или `sudo dhclient -r <iface> && sudo dhclient -v <iface>`).

## Шаг 2. Установка Debian 13.8

Полная процедура записи флешки — [`usb-install-debian.md`](usb-install-debian.md).
Критичные для кластера пункты:

- hostname — **`nuc3`**, domain `homelab.local`;
- сеть — DHCP (адрес выдаст резервация `.13`);
- пользователь `user` в группе `sudo`, установлен **SSH server**;
- разметка — LVM, имя VG **`nuc-vg`** (не `nuc3-vg`);
- swap при разметке лучше не создавать (иначе выключим на шаге 3).

Проверка сразу после установки:

```bash
ssh 192.168.88.13
hostname                        # nuc3
ip -4 addr show <iface>         # 192.168.88.13
ping -c 2 192.168.88.1
```

## Шаг 3. Bootstrap ноды

Пройдите [`bootstrap-nodes.md`](bootstrap-nodes.md) целиком **на `nuc3`**
(разделы 1–5): swap off, `overlay`/`br_netfilter`, sysctl, containerd 2.4.2,
kubeadm/kubelet/kubectl v1.36.8, `/etc/crictl.yaml`, `kubeadm config images pull`.

Отдельно проверьте hostname и `/etc/hosts` — kubeadm падает, если имя не
резолвится:

```bash
grep -q ' nuc3' /etc/hosts || \
  echo '192.168.88.13 nuc3' | sudo tee -a /etc/hosts
getent hosts "$(hostname)"      # 192.168.88.13 nuc3
```

`lvmd` TopoLVM выполняет `lvm`-команды на хосте через `nsenter`, а форматирует
тома kubelet — проверьте, что пакеты на месте (обычно стоят с инсталляции, если
диск размечался через LVM):

```bash
sudo apt-get update
sudo apt-get install -y lvm2 xfsprogs   # xfsprogs — если StorageClass с fsType: xfs
```

## Шаг 4. `kubeadm join --control-plane`

На **любой существующей control-plane ноде** (например `nuc1`):

```bash
ssh 192.168.88.11

# 1) bootstrap-token + discovery hash (живёт 24 ч)
sudo kubeadm token create --print-join-command

# 2) certificate-key для control-plane (живёт 2 ч) — печатает ключ в stdout
sudo kubeadm init phase upload-certs --upload-certs
```

`--upload-certs` уже использовался при `kubeadm init`, поэтому сертификаты
лежат в секрете `kube-system/kubeadm-certs`, и `join --control-plane` скачает
их по `--certificate-key`.

На `nuc3` выполните join, подставив token/hash/ключ из вывода выше:

```bash
sudo kubeadm join 192.168.88.2:6443 \
  --token <token> \
  --discovery-token-ca-cert-hash sha256:<hash> \
  --control-plane --certificate-key <certificate-key>
```

- endpoint — **VIP** `192.168.88.2:6443`, а не адрес ноды: так kubeconfig на
  новой ноде сразу указывает на отказоустойчивый endpoint.
- `--control-plane` поднимает на ноде `kube-apiserver`,
  `kube-controller-manager`, `kube-scheduler` и добавляет её в etcd
  (кворум становится 2 из 3).
- `--skip-phases=addon/kube-proxy` при join не нужен: addon-фазы выполняются
  только при `init`, а kube-proxy в кластере нет.

Ожидаемо в конце: `This node has joined the cluster and a new control plane
instance was created`.

> На preseed-ноде после join сработает `nuc-stack.service`: стек уже установлен,
> helm пропускается, а при числе нод ≤ 3 выполняется
> `kubectl taint nodes --all node-role.kubernetes.io/control-plane-`.
> Проверка: `kubectl get nodes -o custom-columns=NAME:.metadata.name,TAINTS:.spec.taints --no-headers`.

## Шаг 5. kube-vip на `nuc3`

Манифест копируется **после** join (kubelet подхватит файл сам). С рабочей
машины, из корня репозитория:

```bash
scp k8s/kube-vip/kube-vip.yaml 192.168.88.13:/tmp/kube-vip.yaml

ssh 192.168.88.13 \
  'sudo cp /tmp/kube-vip.yaml /etc/kubernetes/manifests/kube-vip.yaml'
```

Перед копированием сверьте `vip_interface` в манифесте с реальным интерфейсом
ноды (`ip -br link`); при несовпадении kube-vip не стартует
(`could not get link for interface ...`).

Ожидаемо: третий под kube-vip в `Running`, но **standby** — VIP остаётся у
текущего лидера.

## Шаг 6. BGP: MikroTik и Cilium

Cilium на новой ноде стартует автоматически (DaemonSet), а
`CiliumBGPClusterConfig` выбирает ноды по `kubernetes.io/os: linux` — манифесты
**менять не нужно**. Проверьте, что под Cilium на `nuc3` `Running`:

```bash
kubectl -n kube-system get pods -o wide -l k8s-app=cilium | grep nuc3
```

Затем на MikroTik импортируйте обновлённый `bgp.rsc` (`n3ip` уже равен
`192.168.88.13`):

```text
/import file=bgp.rsc
```

Скрипт идемпотентно удаляет и пересоздаёт все сессии `nuc*` — это кратковременный
разрыв BGP, LB-адреса восстанавливаются за секунды.

Проверка на роутере:

```text
/routing/bgp/session/print
```

Ожидаемо: **3×** `ESTABLISHED` (`nuc1`, `nuc2`, `nuc3`).

## Шаг 7. Хранилище: thin-pool и TopoLVM на `nuc3`

1. На `nuc3` должна быть та же VG и тот же thin-pool, что и на остальных нодах
   (`lvmd` ищет их по именам из `k8s/storage/topolvm/values.yaml`):

   ```bash
   sudo lsblk                                # ПРОВЕРЬТЕ диск, который отдаём под пул
   sudo pvcreate /dev/sdX                    # если диск ещё не в LVM
   sudo vgcreate nuc-vg /dev/sdX             # если VG ещё нет
   sudo lvcreate --name topolvm_thinpool --size <размер> --thin nuc-vg
   sudo vgs nuc-vg && sudo lvs nuc-vg/topolvm_thinpool
   ```

   > Если VG `nuc-vg` уже создана инсталлятором Debian (обычный случай) —
   > `pvcreate`/`vgcreate` пропустите. Важно только, чтобы в VG было свободное
   > место под thin-pool.

2. `topolvm-lvmd-0` и `topolvm-node` — DaemonSet'ы, на новую ноду поднимутся
   сами (tolerations на taint control-plane уже в `values.yaml`). Проверка:

   ```bash
   kubectl -n topolvm-system get pods -o wide | grep nuc3
   kubectl -n topolvm-system logs -l app.kubernetes.io/component=lvmd --tail=20
   kubectl get csistoragecapacities -A -o wide
   ```

   Ожидаемо: `topolvm-lvmd-0-*` и `topolvm-node-*` в `Running` на `nuc3`;
   в логах `lvmd` нет `Thin pool not found`; `CSIStorageCapacity` содержит
   запись для `nuc3`.

3. Контроллер — Deployment с `replicaCount: 3` и anti-affinity по
   `kubernetes.io/hostname`; при вводе новой ноды править ничего не нужно.
   Если подов контроллера меньше трёх — примените чарт заново (из корня репо):

   ```bash
   helm upgrade --install topolvm topolvm/topolvm --version 17.4.0 \
     --namespace topolvm-system -f k8s/storage/topolvm/values.yaml
   ```

## Проверка

```bash
# нода в кластере в статусе Ready, роль control-plane
kubectl get nodes -o wide

# по три kube-apiserver/etcd/scheduler/controller-manager
kubectl -n kube-system get pods -o wide | grep -E 'etcd|kube-apiserver|kube-scheduler|kube-controller-manager'

# кворум etcd: 3 участника, все healthy
kubectl -n kube-system exec etcd-nuc1 -- etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  member list -w table

# kube-vip: три пода, VIP по-прежнему у одного лидера
kubectl -n kube-system get pods | grep kube-vip
kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}{"\n"}'
curl -k https://192.168.88.2:6443/livez

# BGP на новой ноде
kubectl -n kube-system exec \
  $(kubectl -n kube-system get pod -l k8s-app=cilium \
      --field-selector spec.nodeName=nuc3 -o name) \
  -- cilium-dbg bgp peers
```

Ожидаемо: `nuc3` — `Ready control-plane`; три `etcd`-пода; кворум 3/3
(допустима потеря одной ноды); `livez` → `ok`; на `nuc3` пир `192.168.88.1`
в состоянии `established`; на MikroTik — 3× `ESTABLISHED`.

Статус `nuc3` в [`plan.md`](plan.md) и [`../README.md`](../README.md) актуализирован
02.12.2026: все три ноды в кластере (etcd 2/3).

## Диагностика

| Симптом | Причина и решение |
| --- | --- |
| `kubeadm join`: `couldn't validate the identity of the API Server ... x509` | устарел bootstrap-token (24 ч) — пересоздайте: `kubeadm token create --print-join-command` |
| `kubeadm join --control-plane`: `certificate key ... not found / expired` | `--certificate-key` живёт 2 ч — повторите `kubeadm init phase upload-certs --upload-certs` на `nuc1` и возьмите новый ключ |
| `preflight`: `hostname "nuc3" could not be resolved` | нет записи в `/etc/hosts` (шаг 3) |
| `nuc3` получает адрес из пула `.100–199` | резервация `.13` не применилась или MAC в `n3mac` другой — сверьте `/ip/dhcp-server/lease/print` с MAC на ноде; затем `dhclient -r/-v` |
| kube-vip на `nuc3` в `CrashLoopBackOff`, `could not get link for interface` | неверный `vip_interface` в манифесте — сверьте с `ip -br link` |
| На MikroTik только 2 сессии `ESTABLISHED` | на `nuc3` нет пода Cilium или BGP не поднялся: `kubectl -n kube-system logs -l k8s-app=cilium --field-selector spec.nodeName=nuc3`, `cilium-dbg bgp peers`; проверьте `179/tcp` между нодой и `.1` |
| `etcd` на `nuc3` не поднимается | расходятся часы (`chronyc tracking`), нет связности `2379–2380/tcp` или истёк certificate-key при join — смотрите `kubectl -n kube-system logs etcd-nuc3` |
| `lvmd` на новой ноде в `CrashLoopBackOff`, `Thin pool not found` | на ноде нет пула `nuc-vg/topolvm_thinpool` или VG названа иначе: `sudo vgs; sudo lvs nuc-vg`, затем создайте пул (шаг 7) |
| Нода `NotReady` после join | Cilium-под не запустился (образ не скачался, `8472/udp` закрыт) — `kubectl describe node nuc3`, `kubectl -n kube-system logs <cilium-pod>` |

## Откат (повторная установка или вывод ноды)

```bash
# 1) на nuc3: остановить kubelet/static pods, снять VIP и очистить состояние
sudo kubeadm reset -f
sudo rm -f /etc/kubernetes/manifests/kube-vip.yaml
sudo systemctl restart kubelet

# 2) с рабочей машины: убрать объект ноды
kubectl delete node nuc3 --ignore-not-found
```

Если нода выводится **навсегда**, обязательно удалите её участника из etcd
(иначе кворум останется с «мёртвым» голосом):

```bash
kubectl -n kube-system exec etcd-nuc1 -- etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  member list -w table

kubectl -n kube-system exec etcd-nuc1 -- etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  member remove <member-id>
```

На MikroTik уберите сессию и резервацию: в `bgp.rsc` очистите `n3ip`, в
`dhcp-reservations.rsc` — `n3mac`, затем импортируйте оба скрипта. Вручную
удалять lease не нужно — скрипт пересоздаёт записи `nuc*`.

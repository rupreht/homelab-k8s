# Tasks

## 1. Подготовка

- [x] 1.1 [US1][US2] Зафиксировать текущее состояние кластера перед окном:
      `kubectl get nodes -o wide` (ожидаемо: 3× `Ready`, `v1.36.7`);
      `kubectl -n kube-system get pod -o wide | rg kube-vip` (3× `Running`);
      `curl -k https://192.168.88.2:6443/livez` (`ok`);
      `kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}'` (`nuc2`);
      `kubectl -n kube-system get cm kubeadm-config -o jsonpath='{.data.ClusterConfiguration}' | rg -n 'kubernetesVersion|authentication-config|certSANs'`
      (v1.36.7, OIDC/аудит/certSAN на месте); на каждой ноде
      `dpkg-query -W -f='${Version}\n' kubeadm kubelet kubectl` (`1.36.7-1.1`).
      Проверка (ожидаемо): все команды соответствуют выводу выше; расхождений
      нет — при расхождении апгрейд не начинать.
- [x] 1.2 [US2] Сделать страховочные копии на `nuc1` (`192.168.88.11`):
      `sudo mkdir -p /var/backups` и snapshot etcd командой:
      `sudo ETCDCTL_API=3 etcdctl --endpoints=https://127.0.0.1:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt --key=/etc/kubernetes/pki/etcd/server.key snapshot save /var/backups/etcd-1.36.7-$(date +%F-%H%M).db`
      и `kubectl -n kube-system get cm kubeadm-config -o yaml > /tmp/kubeadm-config-v1.36.7.yaml`
      с копированием на ноду. Проверка (ожидаемо):
      `ls -la /var/backups/etcd-*.db` — файл ненулевого размера; `etcdctl snapshot status <файл> -w table`
      показывает `revision`/`totalKey` без ошибок.
- [x] 1.3 [US1] Восстановить apt-репозиторий `pkgs.k8s.io` ветки `v1.36` на
      **каждой** ноде по `docs/bootstrap-nodes.md` (раздел 4): создать
      `/etc/apt/keyrings`, скачать `Release.key` в
      `/etc/apt/keyrings/kubernetes-apt-keyring.gpg`, записать
      `/etc/apt/sources.list.d/kubernetes.list` с
      `https://pkgs.k8s.io/core:/stable:/v1.36/deb/`, выполнить
      `sudo apt-get update`. Проверка (ожидаемо): на каждой ноде
      `apt-cache madison kubeadm | head -3` содержит `1.36.8-1.1`, а
      `cat /etc/apt/sources.list.d/kubernetes.list` — строку `v1.36`.
      Fallback, если `pkgs.k8s.io` недоступен: скопировать с машины оператора
      `images/onprem/assets/offline/debs/{kubeadm,kubelet,kubectl}_1.36.8-1.1_amd64.deb`
      в `/var/tmp/k8s-1.36.8/` на ноду и проверить
      `ls /var/tmp/k8s-1.36.8/*.deb` (3 файла).
- [x] 1.4 [US1] Подготовить образы control-plane 1.36.8 на **каждой** ноде:
      импортировать tar-файлы из `images/onprem/assets/offline/images/`
      (`registry.k8s.io_kube-apiserver_v1.36.8.tar`,
      `registry.k8s.io_kube-controller-manager_v1.36.8.tar`,
      `registry.k8s.io_kube-scheduler_v1.36.8.tar`,
      `registry.k8s.io_etcd_3.6.8-0.tar`,
      `registry.k8s.io_coredns_coredns_v1.14.2.tar`,
      `registry.k8s.io_pause_3.10.2.tar`) через
      `sudo ctr -n k8s.io images import <tar>` (или дать kubeadm скачать из
      `registry.k8s.io`). Проверка (ожидаемо): `sudo crictl images` на каждой
      ноде содержит `kube-apiserver`, `kube-controller-manager`,
      `kube-scheduler` с тегом `v1.36.8`, `etcd` `3.6.8-0`, `coredns` `v1.14.2`,
      `pause` `3.10.2`.

## 2. Основа: runbook и единый порядок нод

- [x] 2.1 [US2][US3] Исправить противоречие порядка нод в
      `docs/upgrade-k8s-patch.md`: единый порядок во всех разделах —
      **`nuc1` (`kubeadm upgrade apply`) → `nuc3` → `nuc2`**; обоснование —
      текущий лидер kube-vip `nuc2` обновляется последним. Проверка
      (ожидаемо): `rg -n 'Порядок нод|nuc2 → nuc3 → nuc1|Первая control-plane'
      docs/upgrade-k8s-patch.md` показывает только порядок `nuc1` → `nuc3` →
      `nuc2` и лидер `nuc2`; упоминаний `nuc2 → nuc3 → nuc1` нет.
- [x] 2.2 [US1][US2] Дополнить `docs/upgrade-k8s-patch.md` шагами подготовки:
      восстановление `kubernetes.list`/keyring `v1.36` (или офлайн-`.deb`),
      snapshot etcd и дамп `kubeadm-config`, проверка/импорт образов 1.36.8,
      проверки после `kubeadm upgrade apply`/`node`: `kubeadm-config`
      (`kubernetesVersion: v1.36.8`, `authentication-config`,
      `audit-*`, `certSANs: kube.homelab.rupreht.ru`), OIDC discovery Keycloak
      `200`, новые записи в `/var/log/kubernetes/audit/audit.log`, `openssl s_client`
      с SNI `kube.homelab.rupreht.ru` показывает SAN. Проверка (ожидаемо):
      `rg -n 'kubernetes-apt-keyring|snapshot save|authentication-config|kube.homelab.rupreht.ru' docs/upgrade-k8s-patch.md`
      находит соответствующие разделы; `openspec validate k8s-upgrade-1-36-8 --strict`
      по-прежнему чист.
- [x] 2.3 [US2][US3] Актуализировать шаг 0 и откат в
      `docs/upgrade-k8s-patch.md`: пометить, что дефект `nuc3` (`vip_interface`)
      снят 19.12.2026, а лидер kube-vip — проверяемое значение; в откат
      добавить процедуру восстановления etcd из snapshot и явно указать, что
      остаётся после возврата пакетов `1.36.7-1.1` (snapshot, дамп
      `kubeadm-config`, образы 1.36.8 в containerd, keyring/`kubernetes.list`).
      Проверка (ожидаемо): `rg -n 'nuc3|восстановлени|Остаётся после' docs/upgrade-k8s-patch.md`
      показывает обновлённые формулировки.

## 3. Сценарии (P1 → P2 → P3): апгрейд нод

- [x] 3.1 [US1][US2] P1 — `nuc1` (`192.168.88.11`): `sudo kubeadm upgrade plan`
      (ожидаемо `Target version: v1.36.8`), затем
      `sudo apt-mark unhold kubeadm && sudo apt-get update && sudo apt-get install -y kubeadm=1.36.8-1.1 && sudo apt-mark hold kubeadm`
      и `sudo kubeadm upgrade apply v1.36.8 -y`. Проверка (ожидаемо): команда
      завершилась успешно; `kubectl -n kube-system get cm kubeadm-config -o jsonpath='{.data.ClusterConfiguration}' | rg 'kubernetesVersion'`
      → `v1.36.8`; static-под `kube-apiserver` на `nuc1` содержит
      `--authentication-config`, `--audit-log-path`, `--audit-policy-file`;
      etcd member list — 3× `started`; `curl -k https://192.168.88.2:6443/livez`
      → `ok`.
- [x] 3.2 [US1] P1 — `nuc1`: `kubectl drain nuc1 --ignore-daemonsets --delete-emptydir-data`;
      на ноде `sudo apt-mark unhold kubelet kubectl && sudo apt-get install -y kubelet=1.36.8-1.1 kubectl=1.36.8-1.1 && sudo apt-mark hold kubelet kubectl && sudo systemctl daemon-reload && sudo systemctl restart kubelet`;
      `kubectl uncordon nuc1`. Проверка (ожидаемо):
      `kubectl get node nuc1 -o wide` → `Ready`, `v1.36.8`;
      `dpkg-query -W -f='${Package} ${Version}\n' kubeadm kubelet kubectl` →
      `1.36.8-1.1` у всех трёх; `apt-mark showhold` содержит `kubeadm`,
      `kubelet`, `kubectl`, `cri-tools`, `containerd.io`, `kubernetes-cni`;
      `curl -sk -o /dev/null -w '%{http_code}' --resolve sso.homelab.lan:443:192.168.88.211 https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration`
      → `200`.
- [x] 3.3 [US1][US2] P2 — `nuc3` (`192.168.88.13`): `sudo apt-mark unhold kubeadm && sudo apt-get update && sudo apt-get install -y kubeadm=1.36.8-1.1 && sudo apt-mark hold kubeadm && sudo kubeadm upgrade node`;
      `kubectl drain nuc3 --ignore-daemonsets --delete-emptydir-data`; пакеты
      `kubelet=1.36.8-1.1 kubectl=1.36.8-1.1` (unhold → install → hold);
      `daemon-reload` + restart kubelet; `kubectl uncordon nuc3`. Проверка
      (ожидаемо): `kubectl get nodes -o wide` — `nuc1` и `nuc3` `Ready`
      `v1.36.8`, `nuc2` ещё `v1.36.7`; etcd — 3× `started`; `livez` → `ok`;
      OIDC discovery `200`; `sudo tail -5 /var/log/kubernetes/audit/audit.log`
      на `nuc3` содержит новые записи.
- [x] 3.4 [US1][US2] P3 — `nuc2` (`192.168.88.12`, лидер kube-vip):
      `kubeadm=1.36.8-1.1` (unhold → install → hold) → `sudo kubeadm upgrade node`;
      `kubectl drain nuc2 --ignore-daemonsets --delete-emptydir-data`; пакеты
      `kubelet=1.36.8-1.1 kubectl=1.36.8-1.1`; `daemon-reload` + restart
      kubelet; `kubectl uncordon nuc2`. Проверка (ожидаемо):
      `kubectl get nodes -o wide` — 3× `Ready`, `v1.36.8`;
      `kubectl get --raw='/readyz?verbose' | tail -3` → `readyz check passed`;
      `kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}'`
      возвращает имя ноды; `curl -k https://192.168.88.2:6443/livez` → `ok`;
      `kubectl -n kube-system exec etcd-nuc1 -- etcdctl ... member list -w table`
      → 3× `started`.
- [x] 3.5 [US2] Финальная проверка сетевого слоя и хранилища: для каждого
      пода `kubectl -n kube-system get pod -l k8s-app=cilium -o name` выполнить
      `cilium-dbg status` и `cilium-dbg bgp peers`; `kubectl get pvc -A` (все
      `Bound`); `kubectl -n topolvm-system get pods` (3/3 node, controller 3/3);
      `curl -sS -o /dev/null -w '%{http_code}\n' http://192.168.88.200/`
      (для gateway-demo `200`); `kubectl top nodes` работает. Проверка
      (ожидаемо): все Cilium-агенты здоровы, BGP-пир `192.168.88.1` —
      `established` (MikroTik: 3× `ESTABLISHED`), PVC `Bound`, LB-IP отвечает
      (не `000`/`502`), TopoLVM 3/3, `kubectl top nodes` показывает метрики.
- [x] 3.6 [US1] Проверить идемпотентность и отсутствие дрейфа: повторно
      `sudo kubeadm upgrade plan` на одной ноде (ожидаемо: версия актуальна,
      `kubeadm upgrade apply` не требуется), повторный
      `sudo apt-get install -y kubeadm=1.36.8-1.1` (ожидаемо: `0 newly
      installed, 0 upgraded`), `kubectl get nodes` — версии не меняются,
      `apt-mark showhold` содержит все шесть пакетов. Проверка (ожидаемо):
      вывод соответствует ожидаемому, дрейфа версий нет.

## 4. Доводка

- [x] 4.1 [US3] Обновить `docs/versions.md`: дату последней проверки, блок
      «Пины ≠ фактическое состояние» (кластер теперь на v1.36.8), добавить
      запись журнала с датой апгрейда, командами проверки
      (`kubectl get nodes -o wide`, `kubeadm version`, `etcdctl member list`,
      `livez`, OIDC discovery) и фактическими результатами. Проверка
      (ожидаемо): `rg -n 'Пины ≠ фактическое состояние|живой кластер' docs/versions.md`
      не утверждает, что кластер на 1.36.7; запись журнала содержит v1.36.8 и
      результаты проверок.
- [x] 4.2 [US3] Обновить `docs/plan.md`: «Текущее состояние» — ноды на
      `v1.36.8`, таблица «Что развёрнуто» — `v1.36.8`, убрать пометку «Пины
      репозитория опережают кластер» и обновить дату раздела. Проверка
      (ожидаемо): `rg -n 'v1\\.36\\.7' docs/plan.md` пуст (кроме исторических
      записей, если они явно датированы); `rg -n 'v1\\.36\\.8' docs/plan.md`
      находит «Текущее состояние» и таблицу.
- [x] 4.3 [US3] Обновить `k8s/keycloak/README.md` (пример вывода
      `kubectl get nodes` с `v1.36.7`) — заменить на `v1.36.8` либо пометить
      пример как исторический. Проверка (ожидаемо):
      `rg -n 'v1\\.36\\.7' k8s/keycloak/README.md` пуст или строка помечена
      как историческая.
- [x] 4.4 [US1][US2][US3] Закрыть change: отметить все пункты `[x]`,
      выполнить `openspec validate --all --strict` (чисто), затем
      `openspec archive k8s-upgrade-1-36-8`. Проверка (ожидаемо): в
      `openspec/specs/cluster/k8s-version/spec.md` появились требования
      capability, change перенесён в `openspec/changes/archive/`,
      `openspec list` не показывает активный `k8s-upgrade-1-36-8`.

## Workflow follow-up

- Закоммитить изменения в ветке `docs/k8s-upgrade-1.36.8` (без `main`) и
  открыть Pull Request; `main` не трогать локально.

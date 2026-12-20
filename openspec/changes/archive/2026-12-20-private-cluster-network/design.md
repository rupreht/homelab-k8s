# Design: приватная сеть кластера на eno1 (`10.10.200.0/24`)

## Целевая среда

- 3× Intel NUC (`nuc1`, `nuc2`, `nuc3`), Debian 13.8 (trixie), amd64, все
  control-plane + worker, etcd-кворум 2/3.
- Kubernetes v1.36.8 (kubeadm), etcd 3.6.8-0 (static pods), Cilium 1.20.5
  (`kubeProxyReplacement=true`, туннель VXLAN, BGP Control Plane, LB IPAM,
  L2-анонсы `^wl`), kube-vip v1.3.2 (VIP `192.168.88.2`).
- Интерфейсы нод: `eno1` (Intel I219-V, провод, сейчас DHCP `10.10.100.0/24` —
  чужой шлюз `10.10.100.1` и DNS `1.1.1.1`), Wi-Fi `wlp0s20f3` (`nuc1`/`nuc2`)
  или `wlo1` (`nuc3`) — LAN `192.168.88.0/24` (MikroTik `192.168.88.1`).
- Текущие внутренние адреса нод `192.168.88.11–13`; `kubelet.conf` на каждой
  ноде указывает на собственный LAN-адрес `https://192.168.88.<x>:6443`;
  `kubeadm-config` уже содержит `controlPlaneEndpoint: 192.168.88.2:6443`.
- `ciliumbgpnodeconfigoverrides.cilium.io` (CRD Cilium 1.20.5) в кластере есть,
  ресурсов-override нет.

## Пины и поставка (закрытый контур)

Новых образов, чартов и пакетов нет — используются уже установленные
`kubeadm`/`kubelet`/`kubectl` v1.36.8, `etcd` 3.6.8-0, `cilium` 1.20.5,
`kube-vip` v1.3.2, `openssl` и `systemd-networkd` из Debian 13.8. Источники
пинов — [`docs/versions.md`](../../../docs/versions.md) и фактические версии в
кластере (`kubectl get nodes`, `kubectl -n kube-system get pods -o wide`).
Скрипты (`k8s/private-network/`, `images/onprem/`) поставляются в git и в ISO
образа ноды; установка сети/миграция работает без интернета.

## Схема сети

```
         LAN 192.168.88.0/24 (Wi-Fi: wlp0s20f3 / wlo1 — единственный uplink)
  MikroTik 192.168.88.1 ──┬── nuc1 192.168.88.11 ── VIP .2 (kube-vip, ARP+lease)
                          ├── nuc2 192.168.88.12 ── BGP-пир AS64513↔64512, next-hop 192.168.88.x
                          └── nuc3 192.168.88.13 ── L2-анонсы LB-IP .200–240 (^wl)
                                   │ (Wi-Fi ~2.5–4.4 ms)
         Приватная сеть 10.10.200.0/24 на eno1 (100 Mbps, без шлюза/DNS/DHCP)
                          nuc1 10.10.200.11 ── nuc2 10.10.200.12 ── nuc3 10.10.200.13
                          etcd peers/API/kubelet/InternalIP, VXLAN Cilium (<1 ms)
```

| Нода | `eno1` (приватная сеть) | Wi-Fi (LAN) | PiN |
| --- | --- | --- | --- |
| `nuc1` | `10.10.200.11/24` | `192.168.88.11/24` (`wlp0s20f3`) | — |
| `nuc2` | `10.10.200.12/24` | `192.168.88.12/24` (`wlp0s20f3`) | — |
| `nuc3` | `10.10.200.13/24` | `192.168.88.13/24` (`wlo1`) | — |

Подсеть `10.10.200.0/24` не пересекается с LAN `192.168.88.0/24`, Pod
`10.42.0.0/16`, Service `10.96.0.0/12` и существующим сегментом
`10.10.100.0/24`. Сеть логически изолирована: статика без шлюза/DNS/DHCP,
`IPv4Forwarding=no`/`IPv6Forwarding=no` на `eno1` (нода не маршрутизирует между приватной сетью и LAN),
Wi-Fi остаётся единственным default route.

## Сетевая конфигурация ноды

Файл `/etc/systemd/network/05-private-net.network` (сортируется раньше
`10-dhcp-uplink.network`, поэтому перекрывает DHCP для `eno1`):

```ini
[Match]
Name=eno1

[Link]
RequiredForOnline=no

[Network]
Address=10.10.200.11/24
DHCP=no
IPv6AcceptRA=no
LinkLocalAddressing=no
IPv4Forwarding=no
IPv6Forwarding=no
```

- `RequiredForOnline=no` — выключенный/неподключённый `eno1` не блокирует
  `network-online.target` и загрузку (Wi-Fi основной uplink).
- `IPv4Forwarding=no`/`IPv6Forwarding=no` — per-interface forwarding
  `net.ipv4.conf.eno1.forwarding=0` (в systemd 257 `IPForward=` объявлен
  устаревшим и не применялся — проверено на живой ноде);
  локально сгенерированный трафик (etcd/API/VXLAN) уходит в `eno1`, но нода не
  роутит пакеты между `eno1` и Wi-Fi/LAN.
- Устаревший `/etc/systemd/network/20-static.network` (создан `nuc-setup` с
  `Name=eno1` и LAN-адресом `192.168.88.x`, фактически не применялся из-за
  приоритета `10-dhcp-uplink.network`) удаляется после бэкапа.
- `/etc/hosts`: запись `<hostname>` переводится на приватный адрес (одна
  строка, дубликаты убираются); `nameserver` в `/etc/resolv.conf` остаётся
  `192.168.88.1` (MikroTik).
- Маршруты: default only via Wi-Fi `192.168.88.1`; в таблице только
  `10.10.200.0/24 dev eno1`.

## Изменения Kubernetes и сертификатов

### 1. `kube-system/kubeadm-config`

В `ClusterConfiguration` (перед миграцией нод, один раз):
- `apiServer.certSANs`: добавить `192.168.88.11`, `192.168.88.12`,
  `192.168.88.13`, `10.10.200.11`, `10.10.200.12`, `10.10.200.13` (сохранив
  `kube.homelab.rupreht.ru`).
- `etcd.local.serverCertSANs` и `etcd.local.peerCertSANs`: те же шесть IP.
- `controlPlaneEndpoint` остаётся `192.168.88.2:6443`.

### 2. Сертификаты (на каждой ноде, перед перезапуском компонентов)

Бэкап в `/var/backups/private-net-<date>/pki/` (`apiserver.crt/key`,
`etcd/peer.crt/key`, `etcd/server.crt/key`, манифесты, `kubelet.conf`,
`/etc/default/kubelet`, networkd-файлы).

- `kube-apiserver` (`kubeadm init phase certs apiserver`, старые
  `apiserver.crt/key` убраны в бэкап):
  `--apiserver-advertise-address=10.10.200.<x>`,
  `--control-plane-endpoint=192.168.88.2:6443`,
  `--apiserver-cert-extra-sans=192.168.88.11,192.168.88.12,192.168.88.13,10.10.200.11,10.10.200.12,10.10.200.13,kube.homelab.rupreht.ru`,
  `--service-cidr=10.96.0.0/12 --service-dns-domain=cluster.local
  --kubernetes-version=v1.36.8`.
- etcd (`kubeadm init phase certs etcd-peer` и `etcd-server` с временным
  `ClusterConfiguration`, `certificatesDir: /etc/kubernetes/pki`,
  `serverCertSANs`/`peerCertSANs` = 6 IP; старые `peer.crt/key`,
  `server.crt/key` в бэкап).
- Проверка SAN: `openssl x509 -noout -ext subjectAltName` (apiserver — все 6 IP
  + `.2` + `kube.homelab.rupreht.ru` + DNS Kubernetes; etcd peer/server — свой
  приватный и LAN IP, `127.0.0.1`/`::1` для server).

### 3. etcd (по одной ноде)

1. `etcdctl member update <member-id> --peer-urls=https://10.10.200.<x>:2380`
   (локальный etcd endpoint `https://127.0.0.1:2379`, клиентские
   сертификаты `/etc/kubernetes/pki/etcd/server.crt/key`).
2. В `/etc/kubernetes/manifests/etcd.yaml` заменить LAN-IP на приватный:
   `--advertise-client-urls`, `--initial-advertise-peer-urls`,
   `--listen-client-urls=https://127.0.0.1:2379,https://10.10.200.<x>:2379`,
   `--listen-peer-urls`, `--initial-cluster` (все 3 участника по приватным
   адресам), аннотация `kubeadm.kubernetes.io/etcd.advertise-client-urls`.
3. kubelet перезапускает static pod; ждём `etcd` Ready и `member list` (все
   `started`), проверяем quorum/health.

### 4. kube-apiserver (по одной ноде)

В `/etc/kubernetes/manifests/kube-apiserver.yaml` заменить LAN-IP на приватный:
`--advertise-address=10.10.200.<x>`, аннотация
`kubeadm.kubernetes.io/kube-apiserver.advertise-address.endpoint`, `host:` в
liveness/readiness/startup-пробах. `--etcd-servers=https://127.0.0.1:2379` и
`--bind-address` не меняются (apiserver слушает 0.0.0.0:6443, VIP .2 работает
через kube-vip).

### 5. kubelet (по одной ноде)

- `/etc/default/kubelet`: `KUBELET_EXTRA_ARGS="--node-ip=10.10.200.<x>"`
  (сохраняется при апгрейдах, в отличие от `kubeadm-flags.env`).
- `/etc/kubernetes/kubelet.conf`: `server: https://10.10.200.<x>:6443` (новый
  сертификат apiserver уже отдаётся; старое значение — в бэкап).
- `systemctl restart kubelet`; Node `InternalIP` становится `10.10.200.<x>`.
  Kubelet self-signed serving-сертификат (`/var/lib/kubelet/pki/kubelet.crt`,
  только DNS hostname) не меняется: kube-apiserver не настроен на его проверку
  (`--kubelet-certificate-authority` не задан), `kubectl logs/exec` через новый
  InternalIP проверены.

### 6. Cilium и BGP

- Раньше миграции нод применить `CiliumBGPNodeConfigOverride` для `nuc1`,
  `nuc2`, `nuc3`: `routerID: 192.168.88.<x>`, пир `mikrotik`
  `localAddress: 192.168.88.<x>` — BGP-сессия и next-hop `/32` остаются на
  LAN-адресе независимо от смены Node InternalIP.
- Cilium agent пишет `InternalIP` в `CiliumNode` только при старте (на смену
  Node `InternalIP` сам не реагирует — проверено: `CiliumNode` оставался со
  старым адресом, пока pod агента не пересоздан). Поэтому после смены
  `InternalIP` скрипт `migrate-node.sh` перезапускает cilium-agent на этой ноде
  (delete pod, DaemonSet пересоздаёт) и ждёт Ready + новый `InternalIP` в
  `CiliumNode`; после этого VXLAN endpoints и health используют приватную сеть.
  L2-анонсы остаются на `^wl`, `CiliumL2AnnouncementPolicy` не меняется.
- `k8s/cilium/values.yaml` не меняется (`k8sServiceHost` = VIP `.2`, devices
  авто-детект `eno1` + Wi-Fi).

## Порядок применения

Подготовка (один раз, с рабочей машины):
1. Бэкап `kubeadm-config` и `kubeadm-config`-патч (`patch-kubeadm-config.py`);
   повторный запуск скрипта — без изменений.
2. `kubectl apply -f k8s/cilium/bgp-node-config-overrides.yaml`; проверить, что
   BGP-сессии `established`, next-hop остался `192.168.88.x`.
3. Настроить сеть на **всех трёх** нодах (`nuc-private-net` через
   `images/onprem/private-net-setup.sh`), проверить `eno1` и ping mesh
   `10.10.200.11–13` с каждой ноды (без этого `etcd member update` на приватный
   peer URL недоступен с соседних нод).
4. Только после успешного ping mesh — миграция Kubernetes-компонентов.

Миграция нод — строго по одной, `nuc1` → `nuc2` → `nuc3`; лидер kube-vip
(`kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}'`,
на момент работ `nuc3`) мигрируется последним. Манифесты etcd/apiserver
переписываются атомарно через временный файл **вне** `/etc/kubernetes/manifests`
(kubelet читает все файлы каталога и принял бы `*.tmp` за под — инцидент на
`nuc2` 20.12.2026, исправлено в `migrate-node.sh`). После каждой ноды — гейты:
- `etcdctl member list` — 3 `started`, `endpoint health` локально `healthy`;
- `kubectl get --raw /readyz` (через VIP и напрямую по приватному IP) — `ok`;
- `kubectl get nodes -o wide` — нода `Ready`, её `INTERNAL-IP` = приватный;
- `kubectl get ciliumnode <node>` — `InternalIP` приватный, `cilium-dbg status`
  на ноде — `Cluster health 3/3`, BGP `established`;
- `cilium-dbg bgp routes advertised` — next-hop `192.168.88.<x>`;
- с LAN: LB-IP `.210`/`.211`/`.212` отвечает `200`/`302`, VIP `.2:6443` жив;
- поды на мигрированной ноде и на других нодах доступны (HTTP-тест между
  подами разных нод, `kubectl logs` через apiserver→kubelet).

Только после успешной проверки ноды переходить к следующей.

## Проверка

Команды проверки и ожидаемые результаты — в `k8s/private-network/README.md`
(раздел «Проверка») и сценариях
`specs/network/private-cluster-network/spec.md`. Ключевые:
- `ip -br addr show eno1` → `10.10.200.11/24` (и `.12`/`.13`), нет `10.10.100.x`;
- `ip route get 1.1.1.1` → `via 192.168.88.1 dev wlp0s20f3`/`wlo1`;
  `sysctl -n net.ipv4.conf.eno1.forwarding` → `0`;
- `kubectl get nodes -o wide` → `INTERNAL-IP` `10.10.200.11–13`;
- `kubectl get endpointslices -n default -l kubernetes.io/service-name=kubernetes -o wide`
  → `10.10.200.11,10.10.200.12,10.10.200.13`;
- `etcdctl member list -w table` → peer URL `https://10.10.200.11–13:2380`;
- BGP: 3× `peeringState: established`, next-hop `192.168.88.11–13`;
- `kubectl -n kube-system exec <cilium> -- cilium-dbg status` → `Cluster health 3/3`.

## Откат

По одной ноде (в обратном порядке, лидер VIP — первым/последним по ситуации):
1. Восстановить из `/var/backups/private-net-<date>/` манифесты etcd/apiserver,
   сертификаты (`pki/`), `kubelet.conf`, `/etc/default/kubelet` (вернуть пустой
   `KUBELET_EXTRA_ARGS`), `/etc/hosts`, networkd-файлы
   (`05-private-net.network` удалить, `20-static.network` вернуть; при
   необходимости вернуть DHCP на `eno1`).
2. `systemctl restart systemd-networkd` (или `networkctl reload && networkctl
   reconfigure eno1`), `systemctl restart kubelet` — Node InternalIP вернётся на
   `192.168.88.<x>`.
3. `etcdctl member update <id> --peer-urls=https://192.168.88.<x>:2380` до
   возврата манифеста etcd на LAN-IP; дождаться `member list` 3 `started`.
4. Восстановить `kubeadm-config` из бэкапа; удалить
   `CiliumBGPNodeConfigOverride` (или оставить — они совместимы, но без
   приватной сети не нужны).
5. Перезапустить cilium-agent на ноде (delete pod), чтобы `CiliumNode` снова
   получил LAN `InternalIP`; проверить VIP/BGP/LB и `Cluster health 3/3`.

Остаётся после отката: удалённые `CiliumBGPNodeConfigOverride` (если удалены),
бэкапы в `/var/backups/private-net-<date>/`, стандартные DNS-записи MikroTik не
затрагивались. Полный откат на живой кластер **не проверялся** (проверка
потребовала бы второй полной миграции control-plane; порядок выше основан на
обратных шагах и бэкапах; проверены только создание бэкапов и идемпотентность
прямого применения).

## Риски

- **etcd-кворум 2/3.** Миграция строго по одной ноде; перед следующей — все 3
  `started` и `healthy`. Не выводить две ноды одновременно.
- **VIP-лидер.** `nuc3` держит `plndr-cp-lock`; её apiserver перезапускается
  последней; перезапуск static pod занимает секунды (в пределах lease 15 с).
- **Провод 100 Mbps.** `eno1` слинкован на 100 Mbps (I219-V умеет 1G) — узкое
  место для будущего трафика подов; для etcd/API/VXLAN лаборатории достаточно,
  но кабель/свитч стоит проверить отдельно.
- **Общий L2 с `10.10.100.0/24`.** Физически `eno1` подключён к сегменту с
  чужим DHCP; логическая изоляция — статика, отсутствие шлюза/DNS и
  `IPForward=no`. Для полной физической изоляции нужен отдельный свитч/VLAN
  (вне области).
- **Cilium overlay.** Смена InternalIP перестраивает VXLAN endpoints (до ~15 с)
  и может кратковременно прерывать трафик подов на мигрируемой ноде; BGP
  закреплён override'ами, L2-анонсы на `^wl`.
- **TopoLVM** без репликации — миграция сети тома не затрагивает, но при
  потере ноды данные на её локальных томах недоступны (как и раньше).
- **Ёмкость `nuc3`** (4 CPU / ~3.9 GiB) — новых подов/образов нет, нагрузка не
  растёт.

## Проверка принципов проекта

| Гейт | Статус | Как проверено |
| --- | --- | --- |
| Spec-First | соблюдён | change `private-cluster-network` с proposal/spec/design/tasks до изменений |
| Воспроизводимость и пины | соблюдён | новых версий/образов нет; используются пины `docs/versions.md` (k8s v1.36.8, etcd 3.6.8-0, Cilium 1.20.5, kube-vip v1.3.2) |
| Идемпотентность и обратимость | соблюдён | скрипты `k8s/private-network/*.sh` проверяют текущее состояние и перезапускаемы; бэкап и порядок отката в design/README |
| Проверяемость | соблюдён | у каждой задачи/сценария команда и ожидаемый вывод, факты фиксируются в README и `docs/versions.md` |
| Документация на русском, без секретов | соблюдён | README компонента по шаблону, MAC/ключи не коммитятся |
| IP-план | соблюдён | новая подсеть `10.10.200.0/24` добавлена в `docs/plan.md` и README компонента |
| Топология (etcd 2/3) | соблюдён | миграция по одной ноде, гейты между нодами |
| Закрытый контур | соблюдён | без новых пакетов/образов; `eno1` без DHCP/DNS/шлюза, Wi-Fi — единственный uplink |
| TopoLVM без репликации | учтён | томa не мигрируют, риск зафиксирован |

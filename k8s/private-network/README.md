# private-network — приватная сеть кластера `10.10.200.0/24` на `eno1`

Изолированная проводная сеть для внутреннего трафика кластера (etcd,
kube-apiserver, kubelet, overlay Cilium) на интерфейсе `eno1`. LAN-контур
(VIP `192.168.88.2`, BGP с MikroTik, LB-IP `192.168.88.200–240`, L2-анонсы)
остаётся на Wi-Fi (`wlp0s20f3`/`wlo1`), Wi-Fi — единственный uplink.

## Файлы

| Файл | Назначение |
| --- | --- |
| `k8s/private-network/migrate-node.sh` | пер-нодовая миграция control-plane: сертификаты (etcd/apiserver SAN), `etcd member update` + static-манифест, `kube-apiserver --advertise-address` и пробы, `kubelet.conf`/Node InternalIP, перезапуск cilium-agent; идемпотентно, с бэкапом в `/var/backups/private-net-<date>/` |
| `k8s/private-network/patch-kubeadm-config.py` | патч `kube-system/kubeadm-config`: `apiServer.certSANs`, `etcd.local.serverCertSANs`/`peerCertSANs` (LAN + приватные IP); идемпотентно |
| `k8s/cilium/bgp-node-config-overrides.yaml` | `CiliumBGPNodeConfigOverride` для `nuc1`–`nuc3`: `routerID` и `localAddress` пира `mikrotik` = `192.168.88.11–13`, чтобы BGP и next-hop `/32` остались на Wi-Fi |
| `images/onprem/private-net-setup.sh` | установщик `/usr/local/sbin/nuc-private-net` (в образе ноды ставится `late-command.sh`, копируется `build.sh`): `/etc/systemd/network/05-private-net.network`, `/etc/hosts`, `--node-ip` в `/etc/default/kubelet` |

## Схема

```
LAN 192.168.88.0/24 (Wi-Fi: wlp0s20f3 / wlo1 — единственный uplink)
MikroTik 192.168.88.1 ──┬── nuc1 192.168.88.11 ── VIP 192.168.88.2 (kube-vip)
                        ├── nuc2 192.168.88.12 ── BGP 192.168.88.1 ↔ 192.168.88.11–13
                        └── nuc3 192.168.88.13 ── LB-IP .200–240 + L2-анонсы (^wl)
                                 │ Wi-Fi ~2.5–4.4 мс
Приватная сеть 10.10.200.0/24 (eno1, 100 Mbps, без шлюза/DNS/DHCP, forwarding=1)
                        nuc1 10.10.200.11 ── nuc2 10.10.200.12 ── nuc3 10.10.200.13
                        etcd peers/API/kubelet/InternalIP, VXLAN Cilium (~0.1 мс)
```

| Нода | `eno1` | Wi-Fi (LAN) | Роль |
| --- | --- | --- | --- |
| `nuc1` | `10.10.200.11/24` | `192.168.88.11/24` (`wlp0s20f3`) | control-plane, лидер kube-vip после миграции |
| `nuc2` | `10.10.200.12/24` | `192.168.88.12/24` (`wlp0s20f3`) | control-plane |
| `nuc3` | `10.10.200.13/24` | `192.168.88.13/24` (`wlo1`) | control-plane |

## Предварительные требования

1. Доступ root по SSH к `nuc1`–`nuc3` (по LAN-адресам `192.168.88.11–13`) и
   `kubectl` с правами администратора кластера (`admin.conf`).
2. На каждой ноде: Debian 13.8, kubeadm/kubelet/kubectl v1.36.8, etcd 3.6.8-0
   (static pod), Cilium 1.20.5, kube-vip v1.3.2, интерфейс `eno1` с линком
   (проверить `ip -br link show eno1`). Текущая скорость линка — 100 Mbps
   (I219-V умеет 1G; кабель/свитч стоит проверить отдельно).
3. `eno1` физически подключён к общему L2-сегменту (ранее получал DHCP
   `10.10.100.0/24` от `10.10.100.1`); изоляция логическая: статика без
   шлюза/DNS/DHCP. `IPv4Forwarding=yes` на `eno1` обязателен — иначе поды не
   могут обращаться к `InternalIP` других нод (kubelet `:10250`, metrics-server).
   Для физической изоляции нужен отдельный свитч/VLAN (вне области change).
4. Кворум etcd 2/3: миграция строго по одной ноде, гейты между нодами; лидер
   kube-vip мигрируется последним.
5. Скрипты применять с рабочей машины/нод из репозитория; секретов и реальных
   MAC в репозитории нет.

## Установка

### 0. Подготовка (один раз, с рабочей машины)

```bash
# бэкап и патч kubeadm-config (SAN + etcd SAN), идемпотентно
python3 k8s/private-network/patch-kubeadm-config.py

# закрепить BGP на LAN-адресах (router-id/localAddress = 192.168.88.11–13)
kubectl apply -f k8s/cilium/bgp-node-config-overrides.yaml
kubectl get ciliumbgpnodeconfigoverrides          # 3 ресурса
kubectl get ciliumbgpnodeconfigs \
  -o custom-columns='NAME:.metadata.name,STATE:.status.bgpInstances[0].peers[0].peeringState'
# Ожидаемо: nuc1/nuc2/nuc3 established

# скопировать скрипты на все ноды
for n in 11 12 13; do
  scp images/onprem/private-net-setup.sh k8s/private-network/migrate-node.sh \
    192.168.88.$n:/tmp/
done
```

### 1. Сеть на всех трёх нодах (до миграции Kubernetes-компонентов)

```bash
for n in 11 12 13; do
  ssh 192.168.88.$n \
    'sudo bash /tmp/private-net-setup.sh && sudo nuc-private-net'
done
```

`nuc-private-net` пишет `/etc/systemd/network/05-private-net.network`:

```ini
[Match]
Name=eno1

[Link]
RequiredForOnline=no

[Network]
Address=10.10.200.11/24   # .12/.13 на nuc2/nuc3
DHCP=no
IPv6AcceptRA=no
LinkLocalAddressing=no
IPv4Forwarding=yes
```

> `IPForward=` в systemd 257 объявлен устаревшим; используется
> `IPv4Forwarding=yes` — forwarding на `eno1` нужен для трафика подов к
> `InternalIP` других нод (kubelet `:10250`). Файл `05-` сортируется раньше
> `10-dhcp-uplink.network` и перекрывает DHCP для `eno1`; устаревший
> `20-static.network` (создан `nuc-setup` с `Name=eno1`) удаляется после бэкапа.

Проверить ping mesh (без этого `etcd member update` на приватный peer URL
недоступен с соседних нод):

```bash
for n in 11 12 13; do
  ssh 192.168.88.$n 'for p in 10.10.200.11 10.10.200.12 10.10.200.13; do ping -c1 -W2 -q $p >/dev/null && echo "$p ok"; done'
done
# Ожидаемо: все три адреса ok на каждой ноде; RTT ~0.06–0.9 мс (ip -4 -o addr show dev eno1)
```

### 2. Миграция Kubernetes-компонентов по одной ноде

Порядок: `nuc1` → `nuc2` → `nuc3`; лидер kube-vip — последним. Лидер
проверяется командой:

```bash
kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}{"\n"}'
```

На каждой ноде (после проверки гейтов предыдущей):

```bash
ssh 192.168.88.11 'sudo bash /tmp/migrate-node.sh --ip 10.10.200.11'
ssh 192.168.88.12 'sudo bash /tmp/migrate-node.sh --ip 10.10.200.12'
ssh 192.168.88.13 'sudo bash /tmp/migrate-node.sh --ip 10.10.200.13'
```

`migrate-node.sh` идемпотентен и на каждой ноде:
1. проверяет сеть `eno1` и ping двух других приватных адресов;
2. бэкапит манифесты, сертификаты, `kubelet.conf`, `/etc/default/kubelet`,
   `/etc/hosts`, `/etc/systemd/network/` в `/var/backups/private-net-<date>/`;
3. перегенерирует `kube-apiserver` (SAN: LAN+приватные IP, `192.168.88.2`,
   `10.96.0.1`, `kube.homelab.rupreht.ru`, DNS Kubernetes) и etcd
   peer/server (SAN: 6 IP + `127.0.0.1`/`::1`/hostname);
4. `etcdctl member update <id> --peer-urls=https://10.10.200.<x>:2380`, правит
   `etcd.yaml` (`--advertise-client-urls`, `--listen-client-urls`,
   `--listen-peer-urls`, `--initial-advertise-peer-urls`, `--initial-cluster`,
   аннотация), ждёт `healthy` и 3 `started`;
5. правит `kube-apiserver.yaml` (`--advertise-address`, аннотация, `host:` проб),
   ждёт `readyz` на приватном IP;
6. правит `kubelet.conf` (`server: https://10.10.200.<x>:6443`), перезапускает
   kubelet, ждёт Node `Ready` с новым `InternalIP`;
7. пересоздаёт cilium-agent на ноде (Cilium записывает `InternalIP` в
   `CiliumNode` только при старте) и ждёт новый `InternalIP` в `CiliumNode`.

> Манифесты переписываются атомарно через временный файл **вне**
> `/etc/kubernetes/manifests` (kubelet читает все файлы каталога и принял бы
> `*.tmp` за под — инцидент на `nuc2` 20.12.2026, исправлено в скрипте).

Гейты после каждой ноды:

```bash
kubectl get nodes -o wide
kubectl get endpointslices -n default -l kubernetes.io/service-name=kubernetes -o wide
kubectl -n kube-system get ciliumnodes -o custom-columns='NAME:.metadata.name,IP:.spec.addresses[0].ip'
kubectl get ciliumbgpnodeconfigs \
  -o custom-columns='NAME:.metadata.name,STATE:.status.bgpInstances[0].peers[0].peeringState'
curl -s -o /dev/null -w 'registry=%{http_code}\n' http://192.168.88.210:5000/v2/_catalog
curl -sk -o /dev/null -w 'sso=%{http_code}\n' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration
curl -sk https://192.168.88.2:6443/livez; echo
```

## Проверка

Фактический вывод после миграции всех трёх нод (20.12.2026):

```bash
kubectl get nodes -o wide
# nuc1 Ready control-plane v1.36.8 10.10.200.11
# nuc2 Ready control-plane v1.36.8 10.10.200.12
# nuc3 Ready control-plane v1.36.8 10.10.200.13

kubectl get endpointslices -n default -l kubernetes.io/service-name=kubernetes -o wide
# ENDPOINTS: 10.10.200.11,10.10.200.12,10.10.200.13

# на каждой ноде
ip -br addr show eno1                 # 10.10.200.11/24 (и .12/.13), адресов 10.10.100.x нет
ip route show default                 # default via 192.168.88.1 dev wlp0s20f3 (wlo1 на nuc3)
ip route get 1.1.1.1 | head -1        # via 192.168.88.1 dev wlp0s20f3/wlo1
cat /proc/sys/net/ipv4/conf/eno1/forwarding   # 1 (трафик подов к InternalIP других нод)
kubectl top nodes                     # метрики nuc1/nuc2/nuc3 без <unknown>
grep nameserver /etc/resolv.conf      # nameserver 192.168.88.1
tail -1 /etc/hosts                    # 10.10.200.N nucN
cat /etc/default/kubelet              # KUBELET_EXTRA_ARGS="--node-ip=10.10.200.N"
sudo grep server /etc/kubernetes/kubelet.conf   # server: https://10.10.200.N:6443

# etcd на ноде
sudo crictl exec $(sudo crictl ps -q --name etcd | head -1) etcdctl \
  --endpoints=https://127.0.0.1:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt --key=/etc/kubernetes/pki/etcd/server.key \
  member list
# nuc1 https://10.10.200.11:2380 / nuc2 https://10.10.200.12:2380 / nuc3 https://10.10.200.13:2380, все started

# health всех etcd с nuc1
sudo crictl exec $(sudo crictl ps -q --name etcd | head -1) etcdctl \
  --endpoints=https://10.10.200.11:2379,https://10.10.200.12:2379,https://10.10.200.13:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key endpoint health
# все три https://10.10.200.1x:2379 is healthy

# SAN сертификатов
echo | openssl s_client -connect 192.168.88.11:6443 2>/dev/null | openssl x509 -noout -ext subjectAltName
# IP Address:10.10.200.11, 10.10.200.12, 10.10.200.13, 192.168.88.11, 192.168.88.12, 192.168.88.13, 192.168.88.2, 10.96.0.1
# DNS:kube.homelab.rupreht.ru, kubernetes.default.svc, ...
sudo openssl x509 -in /etc/kubernetes/pki/etcd/peer.crt -noout -ext subjectAltName
# содержит 10.10.200.N (и LAN IP), server.crt также 127.0.0.1

# Cilium
kubectl get ciliumnodes -o custom-columns='NAME:.metadata.name,IP:.spec.addresses[0].ip'
# nuc1 10.10.200.11; nuc2 10.10.200.12; nuc3 10.10.200.13
kubectl -n kube-system exec <cilium-под> -c cilium-agent -- cilium-dbg node list
# все три ноды с приватными IPv4
kubectl -n kube-system exec <cilium-под> -c cilium-agent -- cilium-dbg status | grep 'Cluster health'
# 3/3 reachable на каждой ноде

# BGP и LAN-контур
kubectl get ciliumbgpnodeconfigs -o custom-columns='NAME:.metadata.name,STATE:.status.bgpInstances[0].peers[0].peeringState'
# nuc1/nuc2/nuc3 established
kubectl -n kube-system exec <cilium-под> -c cilium-agent -- cilium-dbg bgp routes advertised
# NextHop 192.168.88.11/12/13 для 192.168.88.210/32, .211/32, .212/32, .220/32
kubectl get ciliuml2announcementpolicies lab-l2 -o jsonpath='{.spec.interfaces}'
# ["^wl"]
curl -s -o /dev/null -w '%{http_code}\n' http://192.168.88.210:5000/v2/_catalog          # 200
curl -sk -o /dev/null -w '%{http_code}\n' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration  # 200
curl -sk https://192.168.88.2:6443/livez; echo                                        # ok
```

Межнодовый трафик подов (busybox на `nuc1` и `nuc3`):

```bash
kubectl exec <под-на-nuc1> -- wget -q -O- -T 5 http://10.42.2.106:8080/health  # OK (CoreDNS на nuc3)
kubectl exec <под-на-nuc3> -- wget -q -O- -T 5 http://10.42.0.183:8080/health  # OK (CoreDNS на nuc1)
```

Идемпотентность: повторный `sudo nuc-private-net` и
`sudo bash /tmp/migrate-node.sh --ip 10.10.200.N` на всех нодах завершаются
`ГОТОВО` без изменения адресов, сертификатов и манифестов.

## Диагностика / частые проблемы

| Симптом | Причина / решение |
| --- | --- |
| `etcd` не поднимается после правки манифеста | в `/etc/kubernetes/manifests` попал временный файл (`*.tmp`): kubelet читает все файлы каталога. Пишите временный файл в `/etc/kubernetes/.tmp-*` (как в `migrate-node.sh`) |
| `metrics-server`: `timeout to access kubelet` `https://10.10.200.12:10250/...`, `kubectl top nodes` — `<unknown>` для `nuc2`/`nuc3` | `IPv4Forwarding=no` на `eno1` блокирует пересылку трафика подов к `InternalIP` других нод; должно быть `IPv4Forwarding=yes` (исправлено change `fix-private-network-forwarding`) |
| `IPForward=no` не применяется в systemd 257 | параметр устарел; используйте `IPv4Forwarding=yes` (или `IPv6Forwarding=`) |
| `CiliumNode` с прежним `InternalIP` | cilium-agent записывает адрес только при старте: пересоздайте pod агента на ноде (`migrate-node.sh` делает это сам) |
| VIP переехал на другую ноду во время миграции | штатный failover kube-vip при перезапуске apiserver лидера (наблюдалось `nuc3` → `nuc1`); проверьте `lease plndr-cp-lock` и `ip -4 addr show` на Wi-Fi |
| `sysctl: команда не найдена` в ssh-сессии | `/sbin/sysctl` не в PATH неинтерактивной оболочки; читайте `/proc/sys/net/ipv4/conf/eno1/forwarding` или вызывайте `/sbin/sysctl` |
| `kube-apiserver`/`kubelet` не поднимаются после смены сети | проверьте ping `10.10.200.11–13`, SAN сертификатов и бэкап `/var/backups/private-net-<date>/` |

## Откат и удаление

Полный откат на живом кластере **не проверялся** (потребовал бы второй полной
миграции control-plane); порядок обратных шагов (по одной ноде, в обратном
порядке; лидер/не-лидер — по ситуации):

1. На ноде восстановить из `/var/backups/private-net-<date>/`: `etcd.yaml`,
   `kube-apiserver.yaml`, `pki/apiserver.{crt,key}`, `pki/etcd/{peer,server}.{crt,key}`,
   `kubelet.conf`, `/etc/default/kubelet` (пустой `KUBELET_EXTRA_ARGS`),
   `/etc/hosts`, `/etc/systemd/network/` (удалить `05-private-net.network`,
   вернуть `20-static.network`/DHCP-конфиг из бэкапа).
2. `sudo networkctl reload && sudo networkctl reconfigure eno1`,
   `sudo systemctl restart kubelet` — Node `InternalIP` вернётся на
   `192.168.88.<x>`.
3. До возврата манифеста etcd на LAN-IP: `etcdctl member update <id>
   --peer-urls=https://192.168.88.<x>:2380`; дождаться `member list` (3
   `started`).
4. Восстановить исходный `ClusterConfiguration` из бэкапа
   `/tmp/kubeadm-config-<date>.yaml` (или `kubectl -n kube-system get cm
   kubeadm-config` из сохранённого вывода) и удалить
   `kubectl delete -f k8s/cilium/bgp-node-config-overrides.yaml` (необязательно —
   override совместим и без приватной сети).
5. Пересоздать cilium-agent на ноде (`kubectl -n kube-system delete pod -l
   k8s-app=cilium --field-selector spec.nodeName=<node>`), чтобы `CiliumNode`
   получил LAN `InternalIP`; проверить `kubectl get nodes`, BGP, LB-IP и
   `Cluster health 3/3`.

Удаление на ноде (без возврата Kubernetes-адресов): удалить
`/etc/systemd/network/05-private-net.network`, `/usr/local/sbin/nuc-private-net`,
выполнить `sudo networkctl reload && sudo networkctl reconfigure eno1` и
`sudo systemctl restart kubelet`. `CiliumBGPNodeConfigOverride` и патч
`kubeadm-config` остаются в git/кластере до отдельного решения.

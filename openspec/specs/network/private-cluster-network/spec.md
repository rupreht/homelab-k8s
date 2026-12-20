# network/private-cluster-network Specification

## Purpose

Изолированная проводная сеть `10.10.200.0/24` на `eno1` для внутреннего трафика
кластера (etcd, kube-apiserver, kubelet, overlay Cilium) при сохранении LAN-контура
(VIP, BGP, LB-IP, L2-анонсы) на Wi-Fi.

## Requirements

### Requirement: Изолированная статическая сеть на eno1

Каждая нода SHALL иметь на `eno1` статический адрес из `10.10.200.0/24`
(`nuc1` — `.11`, `nuc2` — `.12`, `nuc3` — `.13`) без DHCP, шлюза и DNS;
`eno1` SHALL NOT быть default route; Wi-Fi SHALL оставаться единственным
uplink. `IPv4Forwarding=yes` на `eno1` SHALL сохраняться, чтобы поды достигали
`InternalIP` других нод (kubelet `:10250` и др.).

#### Scenario: Адрес eno1 статический и из приватной подсети

- **WHEN** на каждой ноде выполняют `ip -br addr show eno1`
- **THEN** вывод содержит `10.10.200.11/24` (`nuc1`), `10.10.200.12/24` (`nuc2`),
  `10.10.200.13/24` (`nuc3`) и не содержит адресов из `10.10.100.0/24`

#### Scenario: Wi-Fi — единственный uplink

- **WHEN** на ноде выполняют `ip route get 1.1.1.1` и `ip route show default`
- **THEN** маршрут по умолчанию один — `via 192.168.88.1 dev wlp0s20f3` (или
  `wlo1` на `nuc3`), записи `default ... dev eno1` нет

#### Scenario: eno1 изолирован от LAN на L3

- **WHEN** на ноде выполняют `ip route show default`, `ip -br addr show eno1` и
  `cat /etc/resolv.conf`
- **THEN** default route один (через Wi-Fi), на `eno1` нет адресов/маршрутов из
  `10.10.100.0/24`, а резолвер — MikroTik `192.168.88.1` (изоляция — без DHCP,
  шлюза и DNS на `eno1`; forwarding на `eno1` включён для трафика подов)

#### Scenario: Поды достигают InternalIP других нод через eno1

- **WHEN** на ноде выполняют `cat /proc/sys/net/ipv4/conf/eno1/forwarding` и
  из пода на `nuc1` — `nc -w 3 -z 10.10.200.12 10250` и
  `nc -w 3 -z 10.10.200.13 10250`
- **THEN** первый вывод содержит `1`, обе команды `nc` завершаются с кодом `0`,
  а `kubectl top nodes` показывает метрики всех трёх нод (без `<unknown>`)

### Requirement: Внутренние адреса кластера на приватной сети

Node `InternalIP`, etcd peer/client URL и `kube-apiserver --advertise-address`
SHALL использовать адреса `10.10.200.11–13`; EndpointSlice сервиса `kubernetes`
SHALL содержать только приватные адреса; `kubelet.conf` каждой ноды SHALL
указывать на приватный адрес своего API-сервера.

#### Scenario: Ноды и kubernetes-сервис используют приватные адреса

- **WHEN** выполняют `kubectl get nodes -o wide` и
  `kubectl get endpointslices -n default -l kubernetes.io/service-name=kubernetes -o wide`
- **THEN** в колонке `INTERNAL-IP` ноды имеют `10.10.200.11–13`, а `ENDPOINTS`
  содержит `10.10.200.11,10.10.200.12,10.10.200.13` без адресов `192.168.88.x`

#### Scenario: etcd работает на приватных адресах

- **WHEN** на ноде выполняют `etcdctl member list -w table` (через контейнер
  `etcd`) и `grep -E 'advertise|listen|initial-cluster' /etc/kubernetes/manifests/etcd.yaml`
- **THEN** `PEER ADDRS` всех участников — `https://10.10.200.11–13:2380`,
  а манифест содержит `--listen-peer-urls=https://10.10.200.<x>:2380` и
  `--advertise-client-urls=https://10.10.200.<x>:2379` без адресов `192.168.88.x`

#### Scenario: kubelet и apiserver используют приватные адреса

- **WHEN** на ноде выполняют `grep server /etc/kubernetes/kubelet.conf` и
  `sudo grep -E 'advertise-address|host:' /etc/kubernetes/manifests/kube-apiserver.yaml`
- **THEN** kubelet.conf содержит `server: https://10.10.200.<x>:6443`, а манифест —
  `--advertise-address=10.10.200.<x>` и `host: 10.10.200.<x>` в пробах

### Requirement: Сертификаты etcd и apiserver с приватными SAN

Serving-сертификат `kube-apiserver` SHALL содержать IP SAN `10.10.200.11–13`,
`192.168.88.11–13`, `192.168.88.2` и DNS SAN `kube.homelab.rupreht.ru`;
сертификаты etcd peer/server SHALL содержать IP SAN приватного адреса своей
ноды, а server — также `127.0.0.1`; прежние LAN-SAN SHALL сохраняться.

#### Scenario: Сертификат apiserver содержит старые и новые SAN

- **WHEN** на ноде выполняют `openssl s_client -connect 10.10.200.<x>:6443 </dev/null 2>/dev/null | openssl x509 -noout -ext subjectAltName`
- **THEN** в выводе есть IP `10.10.200.11`, `10.10.200.12`, `10.10.200.13`,
  `192.168.88.11`, `192.168.88.12`, `192.168.88.13`, `192.168.88.2` и DNS
  `kube.homelab.rupreht.ru`

#### Scenario: Сертификаты etcd содержат приватный SAN и loopback

- **WHEN** на ноде выполняют `openssl x509 -in /etc/kubernetes/pki/etcd/peer.crt -noout -ext subjectAltName`
  и `openssl x509 -in /etc/kubernetes/pki/etcd/server.crt -noout -ext subjectAltName`
- **THEN** оба содержат IP `10.10.200.<x>`, а `server.crt` также `127.0.0.1`

### Requirement: LAN-контур остаётся на Wi-Fi

VIP `192.168.88.2` (kube-vip), BGP-сессии Cilium с `192.168.88.1`, LB-IP пула
`192.168.88.200–240` и L2-анонсы SHALL оставаться на Wi-Fi-интерфейсах
(`wlp0s20f3`/`wlo1`); router-id и source address BGP-сессий SHALL быть LAN-адресами
`192.168.88.11–13`, а next-hop анонсируемых `/32` — LAN-адрес ноды.

#### Scenario: VIP и L2-анонсы не изменились

- **WHEN** на лидере выполняют `ip -br addr show wlp0s20f3` (или `wlo1`) и
  `kubectl get ciliuml2announcementpolicies lab-l2 -o jsonpath='{.spec.interfaces}'`
- **THEN** на Wi-Fi-интерфейсе есть `192.168.88.2/32`, а политика возвращает
  `["^wl"]` (анонсы только на Wi-Fi)

#### Scenario: BGP-сессии установлены и анонсируют LAN next-hop

- **WHEN** выполняют `kubectl get ciliumbgpnodeconfigs -o yaml | grep peeringState`
  и `cilium-dbg bgp routes advertised` на агенте
- **THEN** у всех трёх нод `peeringState: established`, а `NextHop` маршрутов
  `192.168.88.210/32`, `.211/32`, `.212/32`, `.220/32` равен `192.168.88.<x>`

#### Scenario: LAN-доступ к LB-IP сохранён

- **WHEN** из LAN выполняют `curl -s -o /dev/null -w '%{http_code}' http://192.168.88.210:5000/v2/_catalog`
  и `curl -sk -o /dev/null -w '%{http_code}' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration`
- **THEN** обе команды печатают `200`

### Requirement: Overlay и здоровье Cilium через приватную сеть

Cilium SHALL использовать приватные `InternalIP` нод для туннелей VXLAN и
health-проверок; после миграции всех нод `Cluster health` SHALL быть `3/3`, а
трафик между нодами и поды разных нод SHALL быть доступны через overlay.

#### Scenario: Cilium видит приватные адреса нод

- **WHEN** выполняют `kubectl get ciliumnodes -o custom-columns=NAME:.metadata.name,IP:.spec.addresses[0].ip`
  и `kubectl -n kube-system exec <cilium-под> -c cilium-agent -- cilium-dbg node list`
- **THEN** у всех нод `InternalIP` в CiliumNode — `10.10.200.11–13`, а
  `cilium-dbg node list` показывает их источником `local`/`custom-resource`

#### Scenario: Кластер здоров, межнодовый трафик подов работает

- **WHEN** выполняют `kubectl -n kube-system exec <cilium-под> -c cilium-agent -- cilium-dbg status | grep 'Cluster health'`
  и `kubectl get pods -A -o wide` → `kubectl exec` пода на `nuc1` до сервиса/пода на `nuc3`
- **THEN** первая команда печатает `3/3 reachable`, а HTTP-запрос между подами
  разных нод возвращает `200` (или успешный ответ приложения)

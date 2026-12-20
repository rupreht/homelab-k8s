# Proposal

## Why

Кластер целиком живёт на Wi-Fi (`wlp0s20f3`/`wlo1`): по нему ходят etcd, API-сервер,
kubelet и overlay Cilium. RTT между нодами 2.5–4.4 мс и джиттер, в логах etcd —
`dropped internal Raft message since sending buffer is full` и `apply request took
too long`. На всех трёх нодах есть проводной `eno1`, но сейчас он стихийно получает
DHCP-адрес из чужой сети `10.10.100.0/24`, второй default route и DNS `1.1.1.1` —
это ломает закрытый контур и конфликтует с Wi-Fi-маршрутом. Нужна отдельная
изолированная проводная сеть для внутреннего трафика кластера.

## What Changes

- Изолированная приватная подсеть `10.10.200.0/24` на `eno1` для трёх нод
  (`nuc1` `.11`, `nuc2` `.12`, `nuc3` `.13`): статическая адресация
  `systemd-networkd`, без DHCP, шлюза и DNS, `IPForward=no`; Wi-Fi остаётся
  единственным uplink.
- Внутренние адреса кластера переводятся на приватную сеть: etcd peer/client URL,
  `kube-apiserver --advertise-address`, kubelet `--node-ip` (InternalIP нод),
  EndpointSlice сервиса `kubernetes`.
- Сертификаты etcd и kube-apiserver перегенерируются с SAN приватной сети;
  прежние LAN-SAN сохраняются (требование `network/kube-api-public-ingress`), в
  `kube-system/kubeadm-config` фиксируются новые SAN и параметры etcd.
- Cilium BGP на каждой ноде явно закрепляется на LAN-адресе (router-id и
  source address пира) — VIP kube-vip `192.168.88.2`, BGP-сессии с MikroTik,
  LB-IP `192.168.88.200–240` и L2-анонсы остаются на Wi-Fi.
- Конфигурация и runbook миграции: новый компонент `k8s/private-network/`,
  обновление `images/onprem` (чтобы новые ноды получали приватную сеть),
  `docs/plan.md`, `docs/versions.md`, README Cilium и kube-vip.

## Capabilities

### New Capabilities

- `network/private-cluster-network`: изолированная проводная сеть для внутреннего
  трафика кластера при сохранении LAN-контура (VIP, BGP, LB-IP, L2-анонсы) на
  Wi-Fi.

### Modified Capabilities

<!-- нет: существующие требования network/kube-api-public-ingress и
     network/public-ingress сохраняются (SAN и VIP не меняются) -->

## Impact

- `k8s/private-network/` — новый компонент: скрипты настройки и миграции нод,
  `CiliumBGPNodeConfigOverride`-манифесты, README по шаблону `.clinerules/IaC.md`.
- `k8s/cilium/README.md`, `k8s/kube-vip/README.md` — уточнение, какой интерфейс
  за что отвечает (Wi-Fi — LAN/VIP/BGP, `eno1` — внутренняя сеть кластера).
- `images/onprem/` (`late-command.sh`, `build.sh`, `README.md`, новый скрипт) —
  конфигурация приватной сети в образе ноды.
- `docs/plan.md`, `docs/versions.md` — IP-план, текущее состояние, журнал.
- Живой кластер (по одной ноде, etcd-кворум 2/3): systemd-networkd на нодах,
  сертификаты и статические манифесты etcd/kube-apiserver, `kubelet.conf`,
  `/etc/default/kubelet`, `kube-system/kubeadm-config`.
- Внешние эффекты: новых DNS-записей, LB-IP и открытых портов нет; MikroTik,
  VIP `192.168.88.2`, BGP-пиры и пул `192.168.88.200–240` не меняются.
- Вне области: физическая изоляция L2 (общий сегмент с сетью `10.10.100.0/24`),
  перенос VIP/BGP/LB на провод, IPv6, замена Wi-Fi как uplink, апгрейд версий
  Kubernetes/Cilium/etcd и правки на MikroTik.

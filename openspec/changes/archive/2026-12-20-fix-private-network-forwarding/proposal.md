# Proposal

## Why

После перевода внутренних адресов кластера на приватную сеть `10.10.200.0/24`
(`eno1`) выставление `IPv4Forwarding=no` на `eno1` отключило пересылку трафика
подов к `InternalIP` других нод. Из-за этого metrics-server не может опросить
kubelet на `nuc2`/`nuc3` (`https://10.10.200.12:10250/metrics/resource` —
timeout), `kubectl top nodes` показывает `<unknown>` для `nuc2`/`nuc3`, и
ломаются любые pod→node сценарии через `eno1`.

## What Changes

- В `/etc/systemd/network/05-private-net.network` и
  `images/onprem/private-net-setup.sh` (`nuc-private-net`) вместо
  `IPv4Forwarding=no`/`IPv6Forwarding=no` задаётся `IPv4Forwarding=yes`.
- Изоляция приватной сети сохраняется за счёт статики без DHCP, шлюза и DNS и
  единственного default route через Wi-Fi; хостовый firewall между `eno1` и
  Wi-Fi не добавляется (вне области).
- Обновляются `k8s/private-network/README.md`, `docs/plan.md`,
  `docs/versions.md` и каноническая спека `network/private-cluster-network`.

## Capabilities

### New Capabilities

<!-- нет -->

### Modified Capabilities

- `network/private-cluster-network`: требование к изолированной сети на `eno1`
  уточняется — forwarding на `eno1` включён, чтобы поды достигали `InternalIP`
  других нод; проверка «forwarding=0» заменяется проверкой доступности
  kubelet/metrics-server через приватную сеть.

## Impact

- `images/onprem/private-net-setup.sh` и `k8s/private-network/README.md`.
- Живые ноды: `/etc/systemd/network/05-private-net.network` и применение
  `nuc-private-net` на `nuc1`–`nuc3` (networkd reconfigure, без рестарта
  Kubernetes-компонентов).
- `docs/plan.md`, `docs/versions.md`, `openspec/specs/network/private-cluster-network/spec.md`
  (через архив change).
- Внешние эффекты: нет (DNS/LB-IP/BGP/VIP/порты не меняются).
- Вне области: nftables/iptables-фильтрация forwarding между `eno1` и Wi-Fi,
  физическая изоляция L2, правки MikroTik и OIDC-конфигурации.

# Spec Delta

## Purpose

Исправление forwarding на `eno1` в приватной сети кластера: трафик подов к
`InternalIP` других нод должен проходить, изоляция сохраняется за счёт
отсутствия шлюза/DNS/DHCP и единственного default route через Wi-Fi.

## MODIFIED Requirements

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

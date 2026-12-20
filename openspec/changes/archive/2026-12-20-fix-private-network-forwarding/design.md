# Design: исправление forwarding на `eno1`

## Целевая среда

3× Intel NUC (`nuc1`–`nuc3`), Debian 13.8, Kubernetes v1.36.8, Cilium 1.20.5,
приватная сеть `10.10.200.0/24` на `eno1` (статика без шлюза/DNS/DHCP, default
route только через Wi-Fi `wlp0s20f3`/`wlo1`), metrics-server 0.9.0 в
`kube-system`, пины не меняются.

## Причина

`net.ipv4.conf.eno1.forwarding=0` (через `IPv4Forwarding=no`) отключает
пересылку пакетов, приходящих из pod-сетевых интерфейсов и уходящих через
`eno1` (маршрут `10.10.200.12 dev eno1`). Проверено на живом кластере:
- metrics-server (`10.42.0.13` на `nuc1`) получает `context deadline exceeded`
  при scrape `https://10.10.200.12:10250/metrics/resource` и
  `https://10.10.200.13:10250/metrics/resource`; `kubectl top nodes` —
  `<unknown>` для `nuc2`/`nuc3`;
- `nc -w 3 -z 10.10.200.12 10250` из пода на `nuc1` — отказ, из того же пода
  до `192.168.88.12:10250` — успех;
- временное `sysctl -w net.ipv4.conf.eno1.forwarding=1` на `nuc1` сразу
  восстановило доступность `10.10.200.12/13:10250` (rc=0).

## Решение

- В `05-private-net.network` заменить `IPv4Forwarding=no`/`IPv6Forwarding=no`
  на `IPv4Forwarding=yes`; изоляция остаётся логической: нет DHCP, шлюза, DNS
  и маршрута по умолчанию через `eno1`, Wi-Fi — единственный uplink.
- `nuc-private-net` проверяет `net.ipv4.conf.eno1.forwarding=1` и падает с
  ошибкой, если значение иное.
- Хостовый firewall (nftables/iptables) между `eno1` и Wi-Fi не добавляется:
  он может конфликтовать с Cilium/iptables и не требуется для работы кластера;
  физическая изоляция L2 — отдельная задача (вне области).

## Порядок применения

1. Обновить `images/onprem/private-net-setup.sh` и документацию; `bash -n`.
2. На каждой ноде обновить установщик и выполнить `sudo nuc-private-net`
   (идемпотентно перепишет `05-private-net.network`, выполнит
   `networkctl reload/reconfigure`, проверит адрес/маршруты/forwarding).
3. Проверить: `cat /proc/sys/net/ipv4/conf/eno1/forwarding` → `1` на всех
   нодах; адрес `10.10.200.N/24` и единственный default route через Wi-Fi
   сохранены; `kubectl top nodes` показывает метрики всех трёх нод;
   `metrics-server` не пишет новые `Failed to scrape node`; `nc` из пода на
   `nuc1` до `10.10.200.12:10250` и `10.10.200.13:10250` → rc=0; Cilium
   `Cluster health 3/3`, BGP `established`, LB-IP/VIP отвечают.

## Откат

Вернуть `IPv4Forwarding=no`/`IPv6Forwarding=no` в
`05-private-net.network` и выполнить `nuc-private-net` — но это вернёт
поломку pod→node трафика; откат не рекомендуется. Полный откат исходного
change описан в `k8s/private-network/README.md` (бэкапы в
`/var/backups/private-net-<date>/`).

## Риски

- **Логическая изоляция.** Forwarding включён: нода теоретически может
  пересылать пакеты между `eno1` и Wi-Fi; маршрутов в приватную сеть у LAN нет,
  DHCP/шлюз на `eno1` отсутствуют. Для физической изоляции нужен отдельный
  свитч/VLAN (вне области).
- **etcd 2/3 / nuc3 / TopoLVM** — изменение не затрагивает компоненты
  control-plane, тома и нагрузку; применяется на каждой ноде отдельно, без
  рестарта подов.
- **OIDC public issuer** — в логах kube-apiserver остаётся отдельная ошибка
  discovery `sso.homelab.rupreht.ru` (незавершённая раскатка change
  `enable-public-oidc-login`: нет split-horizon DNS на MikroTik); к
  forwarding отношения не имеет и в этом change не исправляется.

## Проверка принципов проекта

| Гейт | Статус | Как проверено |
| --- | --- | --- |
| Spec-First | соблюдён | change `fix-private-network-forwarding` с дельтой спеки до правок |
| Воспроизводимость и пины | соблюдён | новых версий/образов нет; пины `docs/versions.md` не меняются |
| Идемпотентность и обратимость | соблюдён | `nuc-private-net` идемпотентен, откат описан |
| Проверяемость | соблюдён | проверки: forwarding=1, `kubectl top nodes`, scrape-логи metrics-server, `nc` pod→node |
| Документация на русском, без секретов | соблюдён | README и docs обновляются, секретов/MAC нет |
| IP-план | соблюдён | подсеть/адреса не меняются |
| Топология (etcd 2/3) | соблюдён | Kubernetes-компоненты не перезапускаются |
| Закрытый контур | соблюдён | без новых пакетов/образов |
| TopoLVM без репликации | не затронут | тома и поды не трогаются |

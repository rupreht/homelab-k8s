# Design: алерт при деградации скорости линка (NetworkLinkSpeedLow)

## Целевая среда

Три ноды NUC8 (`nuc1`–`nuc3`), Debian 13.8, ядро 6.12.122+deb13-amd64,
Cilium 1.20.5, VictoriaMetrics v1.158.0 (оператор 0.76.0),
`kube-prometheus-stack` 96.8.1, node-exporter app v1.13.1 (подчарт
`prometheus-node-exporter` 6.0.1), VMAgent `scraper` ×2 (scrape 30s),
VMAlert `ruler` ×2, Alertmanager → Telegram (`alerts`).

Внешние проводные интерфейсы — `eno1` (Intel I219-V, `e1000e`, приватная
сеть `10.10.200.0/24`, линк 1 Гбит/с). Wi-Fi (`wlp0s20f3`/`wlo1`) — uplink
и LAN/VIP/BGP; в правило не входит.

## Источник метрики (сверено с кластером)

`node_exporter` collector `netclass` экспортирует
`node_network_speed_bytes{job="node-exporter",device,instance,...}` —
согласованную скорость линка в **байтах в секунду** (`speed_Mbps * 1e6 / 8`).
Живые значения на момент изменения (27.12.2026):

```
10.10.200.11:9100 eno1 125000000   # 1 Гбит/с
10.10.200.12:9100 eno1 125000000   # 1 Гбит/с
10.10.200.13:9100 eno1 125000000   # 1 Гбит/с
```

Для виртуальных интерфейсов (`cilium_host` `1250000000`, `cilium_vxlan`
`-125000`) метрика тоже есть — отрицательные/нулевые значения означают
«скорость неизвестна», поэтому селектор ограничен проводными физическими
интерфейсами и проверкой `> 0`.

Порог «сотка и ниже»:

| Скорость линка | `node_network_speed_bytes`, Б/с |
| --- | --- |
| 1 Гбит/с | 125 000 000 |
| 100 Мбит/с | 12 500 000 |
| 10 Мбит/с | 1 250 000 |

## Решение 1: порог по текущей скорости, без «истории гигабита»

Правило срабатывает на **текущую** согласованную скорость
`<= 12500000` Б/с (100 Мбит/с и ниже) в течение `for: 5m`.

Альтернатива «требовать, чтобы в последний час наблюдался 1 Гбит/с»
(`max_over_time(...[1h]) >= 125000000`) отклонена: нода, загрузившаяся сразу
на 100 Мбит/с (как `nuc2` после перезагрузки/рестарта свитча), никогда не
подняла бы алерт, а через час после деградации алерт бы сам погас, хотя линк
остаётся деградированным. `for: 5m` отсекает кратковременные пересогласования
при загрузке/рестарте линка.

## Решение 2: селектор и порог

```promql
(node_network_speed_bytes{job="node-exporter",device=~"eno1|enp.*|eth.*"} <= 12500000
 and node_network_speed_bytes{job="node-exporter",device=~"eno1|enp.*|eth.*"} > 0)
 * on(instance) group_left(nodename) node_uname_info
```

- `device=~"eno1|enp.*|eth.*"` — проводные физические интерфейсы (исключает
  `lo`, `cilium_*`, `lxc*`, `wl*`); regex покрывает именование systemd
  (`eno1`/`enp0s31f6`) и классическое `eth0`;
- `> 0` — отсекает «неизвестная скорость» (отрицательные значения виртуальных
  устройств);
- `for: 5m`, `severity: warning`, `component: network`, имя ноды через
  `node_uname_info` (как в остальных правилах `network-interface.rules`);
- алерт `NetworkLinkSpeedLow`.

## Проверка

1. PromQL на VMSelect возвращает пустой вектор в штатном состоянии (все
   `eno1` = 125 000 000 Б/с).
2. Проверка, что селектор/порог валиден: тот же запрос с порогом
   `<= 125000000` возвращает 3 серии (`eno1` на всех нодах).
3. После `kubectl apply` — `PrometheusRule`/`VMRule` обновились, правило
   присутствует в `/api/v1/rules` VMAlert с `health: ok`, в `firing` нет.
4. Штатный путь доставки в Telegram — существующий receiver `alerts` (новых
   маршрутов/секретов не добавляется).

## Откат

`git revert` коммита change + `kubectl apply -f k8s/monitoring/network-alerts.yaml`
(или `kubectl delete prometheusrule network-monitoring.rules` и повторный
apply предыдущей версии) — правило `NetworkLinkSpeedLow` исчезает из VMAlert;
остаётся только запись в `docs/plan.md`/`docs/versions.md`, которую убирает
тот же `git revert`. Никаких остаточных ресурсов/секретов/PV change не
создаёт.

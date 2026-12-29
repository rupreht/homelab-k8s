# observability/network-health-alerts Specification

## Purpose

Алерты и дашборд по состоянию сети нод NUC8: ошибки и потери на внешних
интерфейсах (`eno1`, `wlp0s20f3`/`wlo1`), счётчики NIC, затор очереди
передачи, softnet/backlog, conntrack, TCP-ретрансмиссии, деградация Wi-Fi и
дропы Cilium. Правила загружаются VMAlert (`PrometheusRule` → `VMRule`) и
попадают в Alertmanager (доставка внешних уведомлений отключена).

## Requirements

### Requirement: Ошибки и потери на внешних интерфейсах поднимают алерт

Правила `NetworkInterfaceReceiveErrors`, `NetworkInterfaceTransmitErrors`,
`NetworkInterfaceReceiveDrops`, `NetworkInterfaceTransmitDrops` SHALL
срабатывать при росте `node_network_{receive,transmit}_{errs,drop}_total` на
интерфейсах `device=~"eno1|wl.*"` (`increase(...[5m]) > 0`, `for: 10m`,
`severity: warning`); имя ноды подтягивается из `node_uname_info`.

#### Scenario: Правила ошибок/дропов загружены VMAlert

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule network-monitoring.rules -o jsonpath='{range .spec.groups[?(@.name=="network-interface.rules")].rules[*]}{.alert}{"\n"}{end}'`
  и `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080`
- **THEN** вывод содержит `NetworkInterfaceReceiveErrors`,
  `NetworkInterfaceTransmitErrors`, `NetworkInterfaceReceiveDrops`,
  `NetworkInterfaceTransmitDrops`, а
  `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] | select(.name=="network-interface.rules") | .rules[].health'`
  печатает только `ok`

### Requirement: Счётчики NIC и затор tx-очереди поднимают алерт

Правила `NetworkNicRxErrors` (рост суммы `node_netdev_rx_crc_errors_total`,
`node_netdev_rx_length_errors_total`, `node_netdev_rx_over_errors_total`,
`node_netdev_rx_missed_errors_total`), `NetworkNicTxErrors`
(`tx_aborted`/`tx_window`/`tx_heartbeat`) и `NetworkTxQueueStalled` (рост
`node_netdev_tx_queue_stall_total`) SHALL срабатывать при
`increase(...[5m]) > 0`, `for: 10m`, `severity: warning`.

#### Scenario: Правила NIC/очереди загружены

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule network-monitoring.rules -o jsonpath='{range .spec.groups[?(@.name=="network-interface.rules")].rules[?(@.alert=="NetworkTxQueueStalled")]}{.expr} {.for} {.labels.severity}{"\n"}{end}'`
- **THEN** вывод содержит `node_netdev_tx_queue_stall_total`, `10m` и
  `warning`

### Requirement: Проблемы сетевого стека видны в алертах

Правила по softnet, conntrack и TCP-ретрансмиссиям (пороги и `for` — в
сценарии) SHALL быть загружены VMAlert в группе `network-stack.rules`.

#### Scenario: Правила стека загружены

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule network-monitoring.rules -o jsonpath='{range .spec.groups[?(@.name=="network-stack.rules")].rules[*]}{.alert}{"\n"}{end}'`
- **THEN** вывод содержит `NetworkSoftnetDropped` (`increase(node_softnet_dropped_total[5m]) > 0`, `5m`),
  `NetworkSoftnetSqueezed` (`increase(node_softnet_times_squeezed_total[5m]) > 30`, `10m`),
  `NetworkSoftnetBacklogHigh` (`max by(instance)(node_softnet_backlog_len) > 100`, `5m`),
  `NetworkConntrackHigh` (`node_nf_conntrack_entries / node_nf_conntrack_entries_limit > 0.8`, `10m`),
  `NetworkTCPRetransmitRateHigh` (доля `Tcp_RetransSegs`/`Tcp_OutSegs` > 0.05, `15m`);
  все — `severity: warning` и `health: ok` в VMAlert

### Requirement: Деградация Wi-Fi поднимает алерт

Правила `WifiSignalWeak` (`min by(instance)(node_wifi_level_dbm{job="node-exporter"}) < -75`,
`10m`, warning), `WifiRetriesIncreasing`
(`increase(node_wifi_discards_retry_total[5m]) > 10`, `10m`, warning),
`WifiMissedBeaconsIncreasing`
(`increase(node_wifi_missed_beacons_total[5m]) > 5`, `10m`, warning) и
`WifiMetricsAbsent` (`absent(node_wifi_level_dbm{job="node-exporter"})`, `30m`,
warning) SHALL быть загружены VMAlert.

#### Scenario: Правила Wi-Fi загружены

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule network-monitoring.rules -o jsonpath='{range .spec.groups[?(@.name=="network-wifi.rules")].rules[?(@.alert=="WifiSignalWeak")]}{.expr} {.for} {.labels.severity}{"\n"}{end}'`
- **THEN** вывод содержит `node_wifi_level_dbm`, `-75`, `10m` и `warning`

### Requirement: Метрики cilium-agent скрейпятся и дропы Cilium видны

Скрейп `cilium-agent` (`:9962`, ServiceMonitor `kube-system/cilium-agent` с
меткой `release: monitoring`) SHALL быть включён; в VictoriaMetrics MUST
появляться метрика `cilium_drop_count_total` (метки `reason`, `direction`) и
правило `CiliumDropRateHigh`
(`sum(rate(cilium_drop_count_total{reason!~"Policy denied.*"}[5m])) > 1`,
`10m`, warning) SHALL быть загружено VMAlert.

#### Scenario: Метрики Cilium присутствуют

- **WHEN** выполняют
  `curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=count(up{job="cilium-agent"})'`
- **THEN** результат — `3` (по одному агенту на ноду), а
  `curl -s 'http://localhost:8481/select/0/prometheus/api/v1/series' --data-urlencode 'match[]=cilium_drop_count_total' --data-urlencode 'start=-15m'`
  возвращает непустой список серий

#### Scenario: Правило дропов Cilium загружено

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule network-monitoring.rules -o jsonpath='{range .spec.groups[?(@.name=="network-cilium.rules")].rules[?(@.alert=="CiliumDropRateHigh")]}{.expr}{"\n"}{end}'`
- **THEN** вывод содержит `cilium_drop_count_total`

### Requirement: Дашборд «Network Health (NUC8)» импортируется в Grafana

Дашборд `k8s/monitoring/network-dashboard.json` (uid `nuc8-network-health`) с
панелями «трафик и ошибки внешних интерфейсов», «Wi-Fi», «NIC и очередь
tx (BQL)», «softnet/conntrack/TCP», «дропы Cilium» SHALL импортироваться в
Grafana идемпотентным скриптом `k8s/monitoring/import-dashboard.sh`
(`POST /api/dashboards/db`, `overwrite: true`).

#### Scenario: Дашборд импортируется

- **WHEN** выполняют `k8s/monitoring/import-dashboard.sh`
- **THEN** скрипт печатает `OK: дашборд импортирован — uid: nuc8-network-health , version: <N>`,
  а повторный запуск завершается тем же `OK` (идемпотентность через `overwrite: true`)

### Requirement: Дашборд «Hardware Health (NUC8)» показывает питание (RAPL)

Дашборд `k8s/hw-monitoring/hw-dashboard.json` SHALL содержать панели
потребления энергии по нодам (сумма `node_rapl_package_joules_total` и
`node_rapl_psys_joules_total` через `rate(...[5m])`, ватты).

#### Scenario: Панель RAPL есть в дашборде

- **WHEN** выполняют
  `rg -c "node_rapl_" k8s/hw-monitoring/hw-dashboard.json`
- **THEN** вывод — число больше `0`

### Requirement: Деградация скорости проводного линка ниже 1 Гбит/с поднимает алерт

Правило `NetworkLinkSpeedLow` в группе `network-interface.rules`
`PrometheusRule` `monitoring/network-monitoring.rules` SHALL быть загружено
VMAlert и срабатывать при согласованной скорости проводного интерфейса
`device=~"eno1|enp.*|eth.*"` ниже 1 Гбит/с
(`node_network_speed_bytes < 125000000` и `> 0`) дольше `5m`, с
`severity: warning`, `component: network`; имя ноды подтягивается из
`node_uname_info`.

#### Scenario: Правило NetworkLinkSpeedLow загружено в VMAlert

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule network-monitoring.rules -o jsonpath='{range .spec.groups[?(@.name=="network-interface.rules")].rules[?(@.alert=="NetworkLinkSpeedLow")]}{.expr} {.for} {.labels.severity}{"\n"}{end}'`
  и `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080`,
  затем `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] | select(.name=="network-interface.rules") | .rules[] | select(.name=="NetworkLinkSpeedLow") | [.name,.health] | @tsv'`
- **THEN** вывод первого запроса содержит `node_network_speed_bytes`,
  `125000000`, `5m` и `warning`, а второй печатает `NetworkLinkSpeedLow	ok`

#### Scenario: В штатной сети (1 Гбит/с) правило не горит

- **WHEN** выполняют (порт-форвард `svc/vmselect-metrics 8481:8481`)
  `curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=(node_network_speed_bytes{job="node-exporter",device=~"eno1|enp.*|eth.*"} < 125000000 and node_network_speed_bytes{job="node-exporter",device=~"eno1|enp.*|eth.*"} > 0) * on(instance) group_left(nodename) node_uname_info'`
  и запрос с `ALERTS{alertname="NetworkLinkSpeedLow",alertstate="firing"}`
- **THEN** оба результата пустые (все проводные линки согласованы на
  1 Гбит/с), а запрос с порогом `<= 125000000` возвращает `3` серии `eno1`
  (`nuc1`/`nuc2`/`nuc3`) — метрика и селектор валидны

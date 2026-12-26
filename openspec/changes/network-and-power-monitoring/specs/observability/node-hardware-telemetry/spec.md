# observability/node-hardware-telemetry Specification

## Purpose

Дополнительная телеметрия нод NUC8, которой нет в стандартных коллекторах
`prometheus-node-exporter`: потребление энергии (RAPL: package/core/uncore/dram/
psys), качество и потери Wi-Fi внешнего интерфейса, дополнительные счётчики
внешних NIC (CRC/length/over/missed, aborted/window/heartbeat) и реальная
глубина очереди передачи (BQL `inflight`/`limit`/`stall_cnt`). Метрики
появляются в VictoriaMetrics без установки пакетов на ноды и без запуска
node-exporter от root.

## ADDED Requirements

### Requirement: Потребление энергии (RAPL) доступно по всем нодам

Метрики `node_rapl_<zone>_joules_total` (зоны `package`, `core`, `uncore`,
`dram`, `psys` — по наличию на ноде) SHALL собираться `node-exporter` на всех
трёх нодах и быть доступны в VictoriaMetrics с метками `index` и `path`;
`node-exporter` при этом MUST оставаться не-root (`runAsUser: 65534`).

#### Scenario: Метрики RAPL присутствуют на всех нодах

- **WHEN** выполняют
  `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481` и
  `curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=count by (__name__)({__name__=~"node_rapl_.*_joules_total"})'`
- **THEN** в ответе есть `node_rapl_package_joules_total` и
  `node_rapl_psys_joules_total` со значением `3` (по одной серии на каждую из
  трёх нод), а `node_rapl_core_joules_total` — `3`, `node_rapl_dram_joules_total`
  и `node_rapl_uncore_joules_total` — `2` (`nuc1`, `nuc2`; у `nuc3` доменов нет)

#### Scenario: Счётчик RAPL растёт

- **WHEN** выполняют
  `curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=sum by (instance)(rate(node_rapl_package_joules_total[5m]))'`
- **THEN** по каждому из трёх `instance` (`10.10.200.11..13:9100`) значение
  больше `0` (ватты > 0)

### Requirement: Дополнительные счётчики NIC внешних интерфейсов экспортируются

Для физических интерфейсов (`eno*`, `enp*`, `eth*`, `wl*`) SHALL
экспортироваться метрики `node_netdev_rx_crc_errors_total`,
`node_netdev_rx_length_errors_total`, `node_netdev_rx_over_errors_total`,
`node_netdev_rx_missed_errors_total`, `node_netdev_tx_aborted_errors_total`,
`node_netdev_tx_window_errors_total`, `node_netdev_tx_heartbeat_errors_total`
с меткой `device`; отсутствующие в sysfs счётчики MUST пропускаться без
ошибки.

#### Scenario: Счётчики NIC есть для eno1 на всех нодах

- **WHEN** выполняют
  `curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=node_netdev_rx_crc_errors_total{device="eno1"}'`
- **THEN** результат содержит 3 серии (`instance` = `10.10.200.11..13:9100`),
  значения — целые числа ≥ 0; серий с `device` вне физических интерфейсов
  (`lo`, `cilium_*`, `lxc*`) нет

### Requirement: Глубина очереди передачи (BQL) экспортируется

Для интерфейсов с `byte_queue_limits` SHALL экспортироваться
`node_netdev_tx_queue_inflight_bytes{device}`,
`node_netdev_tx_queue_limit_bytes{device}` и
`node_netdev_tx_queue_stall_total{device}` (gauge/gauge/counter).

#### Scenario: BQL-метрики eno1 присутствуют

- **WHEN** выполняют
  `curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=node_netdev_tx_queue_limit_bytes{device="eno1"}'`
- **THEN** результат содержит 3 серии со значением > 0, а
  `node_netdev_tx_queue_inflight_bytes{device="eno1"}` — 3 серии со значением ≥ 0

### Requirement: Метрики качества Wi-Fi экспортируются

Для беспроводных интерфейсов (`wlp0s20f3` на `nuc1`/`nuc2`, `wlo1` на `nuc3`)
SHALL экспортироваться `node_wifi_level_dbm{device}`,
`node_wifi_noise_dbm{device}` (только если значение известно, не `-256`),
`node_wifi_link_quality_ratio{device}`, `node_wifi_discards_retry_total{device}`,
`node_wifi_discards_misc_total{device}`, `node_wifi_missed_beacons_total{device}`.

#### Scenario: Wi-Fi метрики присутствуют на всех нодах

- **WHEN** выполняют
  `curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=node_wifi_level_dbm'`
- **THEN** результат содержит 3 серии с метками `device` `wlp0s20f3`
  (`10.10.200.11`, `10.10.200.12`) и `wlo1` (`10.10.200.13`), значения —
  отрицательные dBm (например `-44`)

#### Scenario: Метрики Wi-Fi обновляются не реже раза в минуту

- **WHEN** выполняют
  `curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=time() - timestamp(node_wifi_level_dbm)'`
- **THEN** возраст каждой серии меньше `60` секунд

### Requirement: Сбор дополнительной телеметрии не требует изменений на нодах

Дополнительные метрики MUST собираться внутри пода `node-exporter`
(sidecar-контейнер с образом `docker.io/library/busybox:1.38.0@sha256:850f8d5ddea5167d5818f023fbbf809d9dcffc9d3c844e597e26b27b401ab7d5`)
и передаваться в `node-exporter` через textfile-коллектор; на нодах MUST NOT
устанавливаться пакеты (`iw`, `ethtool`, `iproute2`, `conntrack-tools`).

#### Scenario: Sidecar и textfile-коллектор работают на всех нодах

- **WHEN** выполняют
  `kubectl -n monitoring get pods -l app.kubernetes.io/name=prometheus-node-exporter -o jsonpath='{range .items[*]}{.spec.nodeName}{" "}{range .spec.containers[*]}{.name}{","}{end}{"\n"}{end}'`
- **THEN** для каждой ноды (`nuc1`, `nuc2`, `nuc3`) в списке контейнеров есть
  `node-exporter` и `textfile-collector`, а
  `kubectl -n monitoring get ds monitoring-prometheus-node-exporter` показывает
  `DESIRED 3 READY 3`

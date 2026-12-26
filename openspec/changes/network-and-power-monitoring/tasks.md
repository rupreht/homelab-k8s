# Tasks: сеть, питание (RAPL), Wi-Fi/NIC-телеметрия и метрики Cilium

## Фаза 1 — Textfile-коллектор (Wi-Fi, NIC, BQL)

- [x] 1.1. Создать ConfigMap `k8s/monitoring/node-textfile-collector.yaml`
  (скрипт `collect.sh`: `/proc/net/wireless` → `node_wifi_*`,
  `/host/sys/class/net/*/statistics/*` → `node_netdev_*_total`,
  `byte_queue_limits/*` → `node_netdev_tx_queue_*`; фильтр устройств
  `eno*|enp*|eth*|wl*`; цикл 30s, атомарная запись `node_extra.prom`).
  Проверка: `kubectl apply -f k8s/monitoring/node-textfile-collector.yaml` →
  `kubectl -n monitoring get configmap node-exporter-textfile-scripts`.

## Фаза 2 — RAPL и sidecar в node-exporter (values чарта)

- [x] 2.1. В `k8s/monitoring/kube-prometheus-stack-values.yaml` в блок
  `prometheus-node-exporter` добавить: `permissionInitContainer.fixes.rapl:
  true` с образом `docker.io/library/busybox:1.38.0` (+ digest),
  `extraArgs: ["--collector.textfile.directory=/run/prometheus"]`,
  `sidecarVolumeMount` (`textfile` → `/run/prometheus`),
  `sidecarHostVolumeMounts` (`sys` → `/host/sys`, ro),
  `configmaps` (`node-exporter-textfile-scripts` → `/scripts`),
  `sidecars` (`textfile-collector`, busybox 1.38.0 + digest, root,
  `drop: ALL`, `readOnlyRootFilesystem: true`, `10m/16Mi`).
  Проверка: `helm template` рендерит init-контейнер `permission-fix` и
  контейнер `textfile-collector`.
- [x] 2.2. Применить:
  `helm upgrade --install monitoring prometheus-community/kube-prometheus-stack --version 96.8.1 -n monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml`.
  Проверка: `kubectl -n monitoring get ds monitoring-prometheus-node-exporter`
  → `DESIRED 3 READY 3`; в подах по 2 контейнера (`node-exporter`,
  `textfile-collector`).
- [x] 2.3. Проверить метрики RAPL в VictoriaMetrics:
  `count by (__name__)({__name__=~"node_rapl_.*_joules_total"})` →
  `package`/`psys` = 3, `core` = 3, `dram`/`uncore` = 2; `rate(...[5m])` > 0.
- [x] 2.4. Проверить метрики textfile: `node_wifi_level_dbm` (3 серии),
  `node_netdev_rx_crc_errors_total{device="eno1"}` (3 серии),
  `node_netdev_tx_queue_limit_bytes{device="eno1"}` (3 серии, > 0);
  возраст серий < 60s.

## Фаза 3 — Метрики cilium-agent (`:9962`)

- [x] 3.1. В `k8s/cilium/values.yaml` добавить блок `prometheus:`
  (`enabled: true`, `port: 9962`, `serviceMonitor.enabled: true`,
  `labels.release: monitoring`, `interval: 30s`).
  Проверка: `helm template cilium cilium/cilium --version 1.20.5 -n kube-system
  -f k8s/cilium/values.yaml` содержит ServiceMonitor `cilium-agent` и порт
  `prometheus` в DaemonSet.
- [x] 3.2. Применить:
  `helm upgrade --install cilium cilium/cilium --version 1.20.5 -n kube-system -f k8s/cilium/values.yaml`.
  Проверка: `kubectl -n kube-system get servicemonitor cilium-agent`,
  `kubectl -n kube-system get svc cilium-agent` (headless, порт `metrics`),
  `kubectl -n kube-system get ds cilium` → `READY 3`.
- [x] 3.3. Проверить метрики: `count(up{job="cilium-agent"})` → `3`,
  `cilium_drop_count_total` — непустой список серий.

## Фаза 4 — Правила алертов и дашборды

- [x] 4.1. Создать `k8s/monitoring/network-alerts.yaml` (`PrometheusRule`
  `network-monitoring.rules`, `release: monitoring`): группы
  `network-interface.rules` (ошибки/дропы внешних интерфейсов, NIC-счётчики,
  BQL stall), `network-stack.rules` (softnet dropped/squeezed/backlog,
  conntrack > 80%, TCP retrans > 5%), `network-wifi.rules` (сигнал < -75 dBm,
  ретраи, missed beacons, `WifiMetricsAbsent`), `network-cilium.rules`
  (`CiliumDropRateHigh`). Применить `kubectl apply -f` и проверить:
  `kubectl -n monitoring get vmrule network-monitoring.rules` → `operational`,
  все правила в VMAlert `health: ok`, ни одно не в `firing` в штате.
- [x] 4.2. Создать `k8s/monitoring/network-dashboard.json` (uid
  `nuc8-network-health`) и `k8s/monitoring/import-dashboard.sh`
  (идемпотентный импорт через `POST /api/dashboards/db`). Проверка:
  `k8s/monitoring/import-dashboard.sh` → `OK: дашборд импортирован — uid:
  nuc8-network-health`; повторный запуск увеличивает `version`.
- [x] 4.3. Дополнить `k8s/hw-monitoring/hw-dashboard.json` панелями питания
  RAPL (`node_rapl_package_joules_total`, `node_rapl_psys_joules_total`) и
  переимпортировать `k8s/hw-monitoring/import-dashboard.sh`. Проверка:
  `rg -c "node_rapl_" k8s/hw-monitoring/hw-dashboard.json` > 0, импорт `OK`.

## Фаза 5 — Документация и DoD

- [x] 5.1. Обновить `k8s/monitoring/README.md` (файлы, установка, проверка,
  диагностика, откат), `docs/plan.md` (строка «Наблюдаемость»),
  `docs/versions.md` (чарты/образы не меняются — отметить использование
  busybox 1.38.0 и включение RAPL/метрик Cilium), при необходимости
  `k8s/cilium/README.md`. Проверка: `rg -n "network-monitoring|node_rapl_|cilium-agent.*9962" k8s/monitoring/README.md docs/plan.md`.
- [x] 5.2. Закрыть чек-лист, `openspec validate network-and-power-monitoring`,
  закоммитить в ветку `feat/network-and-power-monitoring`.

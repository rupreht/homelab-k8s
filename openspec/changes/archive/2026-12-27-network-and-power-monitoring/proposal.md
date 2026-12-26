# Proposal: мониторинг сети (ошибки, потери, очереди, Wi-Fi), питание (RAPL) и метрики Cilium

## Why

После обновления BIOS ноды по-прежнему не отдают RPM вентиляторов
(`node_hwmon_fan*` отсутствует), но на кластере уже есть источники метрик,
которые не подключены:

- **сеть**: node-exporter собирает только базовый набор `node_network_*`
  (errs/drop/fifo/carrier), а по внешним интерфейсам (`wlp0s20f3`/`wlo1` —
  дефолт-роут и LAN/VIP, `eno1` — приватная сеть) нет ни алертов на рост
  ошибок/дропов, ни метрик качества Wi-Fi (уровень сигнала, потери/ретраи,
  пропущенные beacon), ни дополнительных счётчиков NIC (CRC/missed/aborted),
  ни реальной глубины очереди передачи (BQL `inflight`/`limit`/`stall_cnt`),
  ни видимости дропов Cilium (`cilium_*` не скрейпятся);
- **питание**: RAPL (`intel-rapl`: package-0, core, uncore, dram, psys) есть на
  всех трёх нодах, но `energy_uj` доступен только root — коллектор `rapl`
  в node-exporter молчит (`node_rapl_*` = 0 серий);
- из сетевых алертов сейчас только `NodeNetworkInterfaceFlapping`.

## What Changes

- Новый `PrometheusRule` `network-monitoring.rules` (`k8s/monitoring/network-alerts.yaml`):
  ошибки/дропы на внешних интерфейсах, счётчики NIC, затор tx-очереди (BQL),
  softnet (dropped/squeezed/backlog), conntrack > 80% лимита, доля
  TCP-ретрансмиссий, деградация Wi-Fi (слабый сигнал, рост ретраев/потерь
  beacon), дропы Cilium.
- Grafana-дашборд «Network Health (NUC8)» (`k8s/monitoring/network-dashboard.json`
  + идемпотентный `k8s/monitoring/import-dashboard.sh`).
- Дополнительные метрики через textfile-коллектор node-exporter: sidecar
  `textfile-collector` (busybox, уже в `images/common/images.list`) в поде
  node-exporter пишет `node_wifi_*`, `node_netdev_*` (CRC/missed/aborted, BQL
  очередь) из procfs/sysfs; скрипт — ConfigMap `node-exporter-textfile-scripts`.
- RAPL: включение штатного `permissionInitContainer.fixes.rapl` чарта
  node-exporter (init-контейнер делает `energy_uj` читаемым для gid 65534) →
  стандартные `node_rapl_*_joules_total` без запуска node-exporter от root.
- Скрейп метрик `cilium-agent` (`:9962`) через `prometheus.enabled` +
  `prometheus.serviceMonitor` в `k8s/cilium/values.yaml` (метка
  `release: monitoring`).
- Дашборд «Hardware Health (NUC8)» дополняется панелями питания (RAPL).

Не меняет: `smartctl-exporter`, `hubble-*`, маршруты Alertmanager, доступы
(ingress/ingress-gateway), состав узловых пакетов (на ноды ничего не
ставится).

## Capabilities

### New Capabilities
- `observability/node-hardware-telemetry`: метрики питания (RAPL) и
  дополнительной телеметрии внешних интерфейсов (Wi-Fi signal/discards, NIC
  CRC/missed, BQL-очередь) в VictoriaMetrics через node-exporter.
- `observability/network-health-alerts`: правила алертов и дашборд по сети
  (внешние интерфейсы, стек TCP/softnet/conntrack, Wi-Fi, дропы Cilium).

### Modified Capabilities
<!-- нет: существующие capability (hardware-health-alerts, hubble-alerts,
node-health-alerts) не меняют требований -->

## Impact

- Затрагиваемые пути: `k8s/monitoring/` (новые `network-alerts.yaml`,
  `network-dashboard.json`, `import-dashboard.sh`,
  `node-textfile-collector.yaml`; правки `kube-prometheus-stack-values.yaml`,
  `README.md`), `k8s/cilium/values.yaml` (+ переустановка релиза `cilium`),
  `k8s/hw-monitoring/hw-dashboard.json`, `docs/plan.md`, `docs/versions.md`.
- Внешние эффекты: нет. Новых портов наружу, DNS-записей и LB-IP нет;
  `cilium-agent` открывает `:9962` на нодах (hostPort, как `:9965`) — скрейп
  только изнутри кластера VMAgent'ом.
- Кластер: node-exporter получает sidecar (busybox, `requests 10m/16Mi`) и
  init-контейнер (busybox, root, chown/chmod `energy_uj`); узлы не меняются,
  новые образы не нужны (busybox 1.38.0 уже запечён), кворум etcd не
  затрагивается.

## Out of Scope

- RPM вентиляторов nuc1/nuc2 (драйвера ядра нет — см.
  `k8s/hw-monitoring/README.md`) и правка правила `NucFanStopped`.
- Установка `iw`/`ethtool`/`iproute2`/`conntrack-tools` на ноды и метрики
  `iw station dump` (tx retries/failed, bitrate) — отдельная задача; здесь
  Wi-Fi-метрики берутся из `/proc/net/wireless`.
- qdisc-статистика (`tc -s qdisc`: backlog/drops/requeues) — требует `tc` или
  netlink; здесь используется BQL (`byte_queue_limits`) и `node_softnet_*`.
- Мониторинг MikroTik/роутера, BGP-сессий (kube-vip в режиме `vip_arp`).
- Изменение существующих правил (`hubble-alerts`, `node-memory-alerts`,
  `argocd-alerts`, `hw-monitoring.rules`) и маршрутов Alertmanager.

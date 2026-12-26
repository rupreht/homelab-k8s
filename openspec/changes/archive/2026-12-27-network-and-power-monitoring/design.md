# Design: сеть, питание (RAPL), Wi-Fi/NIC-телеметрия и метрики Cilium

## Целевая среда

Три ноды (все control-plane + worker, `docs/plan.md`), Debian 13.8, ядро
6.12.122+deb13-amd64, Kubernetes v1.36.8, Cilium 1.20.5, VictoriaMetrics
v1.158.0 (оператор 0.76.0), `kube-prometheus-stack` 96.8.1 (`prometheus.enabled:
false`), node-exporter v1.13.1 (подчарт `prometheus-node-exporter` 6.0.1),
VMAgent `scraper` ×2 (scrape 30s, `release: monitoring`), VMAlert `ruler` ×2,
Alertmanager → Telegram (`alerts`).

Внешние интерфейсы (сверено на кластере 27.12.2026):

| Нода | Дефолт-роут / LAN | Приватная сеть 10.10.200.0/24 |
| --- | --- | --- |
| `nuc1` | `wlp0s20f3` (Wi-Fi, -44 dBm) | `eno1` (e1000e, 1 Гбит/с) |
| `nuc2` | `wlp0s20f3` (Wi-Fi, -48 dBm) | `eno1` |
| `nuc3` | `wlo1` (Wi-Fi, -43 dBm) | `eno1` |

## Что уже есть и чего не хватает (сверено запросами к VM)

| Источник | Метрики | Статус |
| --- | --- | --- |
| node-exporter `netdev`/`netclass` | `node_network_{receive,transmit}_{errs,drop,fifo,frame,carrier,colls,compressed,nohandler}_total`, `node_network_up/carrier/carrier_changes_total/speed_bytes` | есть (все внешние интерфейсы — нули) |
| node-exporter `netstat`/`softnet`/`conntrack` | `node_netstat_Tcp_RetransSegs`, `TcpExt_TCPSynRetrans`, `TCPTimeouts`, `ListenDrops`, `Udp_*bufErrors`, `node_softnet_{dropped,squeezed,backlog_len}`, `node_nf_conntrack_entries{,_limit}` | есть (`times_squeezed` 79 на `nuc1` cpu3; conntrack 1390/1587/680 при 262144/262144/65536) |
| node-exporter `rapl` | `node_rapl_*_joules_total` | **0 серий**: `energy_uj` — `0400 root`, node-exporter `runAsUser: 65534` |
| node-exporter `hwmon` | amdgpu на `nuc3`: `node_hwmon_pwm{pwm1}`, `node_hwmon_power_watt{power1}` (PPT), `temp1`; `nvme` temp | есть |
| Cilium `:9962` | `cilium_drop_count_total`, `cilium_*` | **не скрейпится**: `prometheus.enabled` в values не включён, ServiceMonitor нет |
| Hubble `:9965` | `hubble_drop_total`, `hubble_tcp_flags_total` | есть |
| sysfs/procfs (никем не собирается) | `/proc/net/wireless` (level/noise/quality/retry/misc/beacon), `/sys/class/net/eno1/statistics/{rx_crc_errors,rx_length_errors,rx_over_errors,rx_missed_errors,tx_aborted_errors,tx_window_errors,tx_heartbeat_errors}`, `/sys/class/net/eno1/queues/tx-0/byte_queue_limits/{inflight,limit,stall_cnt}` | **не экспортируется** |

`node_network_transmit_queue_length` = 1000 — это статический `tx_queue_len`,
а не длина очереди; реальная очередь передачи — BQL (`inflight`/`limit`), входа
— `node_softnet_backlog_len`.

## Пины и поставка (закрытый контур)

| Компонент | Пин | Источник пина | Способ поставки |
| --- | --- | --- | --- |
| `docker.io/library/busybox` | `1.38.0@sha256:850f8d5ddea5167d5818f023fbbf809d9dcffc9d3c844e597e26b27b401ab7d5` | уже в `images/common/images.list` (запечён в golden-образ нод) | новый образ не нужен: используется для sidecar `textfile-collector` и `permissionInitContainer` |
| `prometheus-node-exporter` (чарт) | `6.0.1` / app `v1.13.1` | `kube-prometheus-stack` 96.8.1 (уже развёрнут) | без смены чарта — только values (`k8s/monitoring/kube-prometheus-stack-values.yaml`) |
| `cilium` (чарт) | `1.20.5` | `k8s/cilium/values.yaml` (уже развёрнут) | `helm upgrade --install cilium cilium/cilium --version 1.20.5 -n kube-system -f k8s/cilium/values.yaml` |

## Решение 1: RAPL через штатный `permissionInitContainer.fixes.rapl`

Чарт `prometheus-node-exporter` 6.0.1 содержит init-контейнер
`permission-fix` (`permissionInitContainer.fixes.rapl: true`): он запускается
от root, монтирует `/host/sys` read-write и выполняет
`find /host/sys/devices/virtual/powercap -name energy_uj -exec chown root:<runAsGroup> {} + -exec chmod g+r -R {} +`
(`runAsGroup` = `fsGroup` = 65534 из `securityContext` пода).

Проверено на `nuc1`: `chown root:65534` и `chmod g+r` на sysfs-файле
`/sys/devices/virtual/powercap/intel-rapl/intel-rapl:0/energy_uj` проходят
(файл становится `-r--r----- root nogroup`), после чего его читает процесс с
gid 65534. Node-exporter остаётся не-root (`runAsUser: 65534`, `drop: ALL`).

Образ init-контейнера в чарте по умолчанию — `quay.io/prometheus/busybox:latest`
(плавающий тег, запрещён правилами и отсутствует в закрытом контуре), поэтому
он переопределяется на запечённый `docker.io/library/busybox:1.38.0` с digest
(`permissionInitContainer.image.{registry,repository,tag,sha}`).

Альтернатива «запустить node-exporter от root» отклонена: расширяет права
всех коллекторов ради одного, а chart уже предоставляет точечный фикс.

## Решение 2: Wi-Fi/NIC/BQL — sidecar `textfile-collector` в поде node-exporter

Чарт `prometheus-node-exporter` 6.0.1 поддерживает `sidecars`,
`sidecarVolumeMount`, `sidecarHostVolumeMounts`, `configmaps` и `extraArgs`.
Используем это, не добавляя отдельных DaemonSet'ов:

- `extraArgs: ["--collector.textfile.directory=/run/prometheus"]` — штатный
  textfile-коллектор node-exporter (включён по умолчанию, читает `*.prom`);
- `sidecarVolumeMount: [{name: textfile, mountPath: /run/prometheus, readOnly: false}]`
  — общий `emptyDir` (memory) для sidecar (rw) и node-exporter (ro);
- `sidecarHostVolumeMounts: [{name: sys, hostPath: /sys, mountPath: /host/sys, readOnly: true}]`
  — sidecar читает `class/net` и `class/powercap` хоста;
- `configmaps: [{name: node-exporter-textfile-scripts, mountPath: /scripts}]`
  — ConfigMap `k8s/monitoring/node-textfile-collector.yaml` со скриптом
  `collect.sh` (busybox `sh` + `awk`);
- `sidecars[0]`: `busybox:1.38.0@sha256:…`, `command: ["/bin/sh","/scripts/collect.sh"]`,
  `runAsUser: 0` (читает `energy_uj` как owner, capabilities `drop: ALL`),
  `readOnlyRootFilesystem: true`, `requests 10m/16Mi`, `limits 100m/32Mi`.

Под node-exporter работает с `hostNetwork: true`, поэтому `/proc/net/wireless`
в sidecar — это сетевой namespace хоста (Wi-Fi интерфейсы видны без
`hostNetwork` у отдельного пода). Никаких пакетов на ноды не ставится
(`iw`/`ethtool`/`tc`/`conntrack-tools` отсутствуют и не требуются).

Скрипт (цикл раз в 30s, атомарная запись `*.prom.tmp` → `mv node_extra.prom`):

| Метрика | Источник | Тип |
| --- | --- | --- |
| `node_wifi_level_dbm{device}` | `/proc/net/wireless` (колонка level; если `< -200` — пропуск) | gauge |
| `node_wifi_noise_dbm{device}` | `/proc/net/wireless` (noise; `-256` = нет данных → пропуск) | gauge |
| `node_wifi_link_quality_ratio{device}` | `/proc/net/wireless` (link, 0–100) | gauge |
| `node_wifi_discards_retry_total{device}` | `/proc/net/wireless` (retry) | counter |
| `node_wifi_discards_misc_total{device}` | `/proc/net/wireless` (misc) | counter |
| `node_wifi_missed_beacons_total{device}` | `/proc/net/wireless` (beacon) | counter |
| `node_netdev_{rx_crc_errors,rx_length_errors,rx_over_errors,rx_missed_errors,tx_aborted_errors,tx_window_errors,tx_heartbeat_errors}_total{device}` | `/host/sys/class/net/<dev>/statistics/*` | counter |
| `node_netdev_tx_queue_inflight_bytes{device}` | `.../queues/tx-0/byte_queue_limits/inflight` | gauge |
| `node_netdev_tx_queue_limit_bytes{device}` | `.../byte_queue_limits/limit` | gauge |
| `node_netdev_tx_queue_stall_total{device}` | `.../byte_queue_limits/stall_cnt` | counter |

Фильтр устройств: только физические `eno*`, `enp*`, `eth*`, `wl*` (без `lo`,
`cilium_*`, `lxc*` — иначе десятки лишних серий на ноду). Отсутствующий файл →
метрика пропускается (не ломает скрейп). Имена `node_netdev_*`/`node_wifi_*`
не конфликтуют с `node_network_*`/`node_softnet_*` node-exporter.

Ограничения (зафиксированы в Out of Scope): без `iw` нет `tx retries`/
`tx failed`/`bitrate`/`signal avg` из `iw station dump`; без `tc`/netlink нет
`tc -s qdisc` (backlog/drops/requeues) — вместо этого BQL и `node_softnet_*`.

## Решение 3: метрики cilium-agent (`:9962`)

В `k8s/cilium/values.yaml` добавляется:

```yaml
prometheus:
  enabled: true
  port: 9962
  serviceMonitor:
    enabled: true
    labels:
      release: monitoring
    interval: 30s
```

Чарт Cilium 1.20.5 при `prometheus.enabled` + `serviceMonitor.enabled`:
добавляет в `cilium-agent` порт `prometheus` (containerPort/hostPort 9962),
создаёт headless Service `kube-system/cilium-agent` (порт `metrics`) и
`ServiceMonitor` `kube-system/cilium-agent` (селектор
`app.kubernetes.io/name: cilium-agent`, порт `metrics`). VMAgent `scraper`
выбирает ServiceMonitor по метке `release: monitoring` в любом namespace
(`k8s/monitoring/victoriametrics.yaml`). Применяется `helm upgrade --install
cilium` (DaemonSet перекатывается по одному поду, кворум etcd не затрагивается).

## Решение 4: правила алертов (`k8s/monitoring/network-alerts.yaml`)

`PrometheusRule` `monitoring/network-monitoring.rules` (`release: monitoring`),
группы:

- `network-interface.rules` — `NetworkInterfaceReceiveErrors`,
  `NetworkInterfaceTransmitErrors`, `NetworkInterfaceReceiveDrops`,
  `NetworkInterfaceTransmitDrops` (`increase(node_network_*[5m]) > 0`, `10m`),
  `NetworkNicRxErrors`/`NetworkNicTxErrors`/`NetworkTxQueueStalled`
  (`increase(node_netdev_*[5m]) > 0`, `10m`) — все `warning`;
  фильтр `device=~"eno1|wl.*"` для `node_network_*`;
- `network-stack.rules` — `NetworkSoftnetDropped` (5m),
  `NetworkSoftnetSqueezed` (`rate(...) > 0`, 10m),
  `NetworkSoftnetBacklogHigh` (`max by(instance)(node_softnet_backlog_len) > 100`,
  5m), `NetworkConntrackHigh` (отношение > 0.8, 10m),
  `NetworkTCPRetransmitRateHigh` (доля ретрансмиссий > 5%, 15m) — `warning`;
- `network-wifi.rules` — `WifiSignalWeak` (< -75 dBm, 10m),
  `WifiRetriesIncreasing` (> 10 за 5m, 10m),
  `WifiMissedBeaconsIncreasing` (> 5 за 5m, 10m),
  `WifiMetricsAbsent` (`absent(node_wifi_level_dbm{job="node-exporter"})`, 30m) —
  `warning`;
- `network-cilium.rules` — `CiliumDropRateHigh`
  (`sum(rate(cilium_drop_count_total{reason!~"Policy denied.*"}[5m])) > 1`,
  10m, `warning`; `POLICY_DENIED` исключён, как в `hubble-alerts.yaml`).

Пороги стартовые для лаборатории (низкий трафик): любой рост счётчиков
ошибок/дропов — сигнал; `for` 5–15m отсекает одиночные всплески. Имя ноды —
`* on(instance) group_left(nodename) node_uname_info` (как в
`hw-alerts.yaml`).

## Решение 5: дашборды

- `k8s/monitoring/network-dashboard.json` (uid `nuc8-network-health`,
  datasource-переменная `${DS_PROMETHEUS}`): ряды «Интерфейсы» (трафик,
  ошибки/дропы, carrier changes), «Wi-Fi» (level/noise, quality, retries/misc,
  missed beacons), «NIC и очередь tx» (crc/missed, BQL inflight/limit, stalls),
  «Стек» (softnet backlog/dropped/squeezed, conntrack, TCP retrans),
  «Cilium» (дропы по reason, TCP flags).
- импорт — `k8s/monitoring/import-dashboard.sh` (по образцу
  `k8s/hw-monitoring/import-dashboard.sh`: `POST /api/dashboards/db` с
  `overwrite: true`, пароль из Secret `grafana-admin`).
- `k8s/hw-monitoring/hw-dashboard.json` дополняется панелями «Питание
  package (RAPL), Вт» и «Питание psys (платформа), Вт»:
  `sum by(instance)(rate(node_rapl_package_joules_total[5m]))` и
  `sum by(instance)(rate(node_rapl_psys_joules_total[5m]))`.

## Порядок применения и откат

1. `kubectl apply -f k8s/monitoring/node-textfile-collector.yaml` (ConfigMap
   со скриптом — должен существовать до `helm upgrade`, иначе sidecar не
   стартует).
2. `helm upgrade --install monitoring prometheus-community/kube-prometheus-stack
   --version 96.8.1 -n monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml`
   (DaemonSet node-exporter перекатывается; init-контейнер правит права
   `energy_uj`, sidecar пишет textfile).
3. `helm upgrade --install cilium cilium/cilium --version 1.20.5 -n kube-system
   -f k8s/cilium/values.yaml` (перекат cilium-agent по одному поду).
4. `kubectl apply -f k8s/monitoring/network-alerts.yaml`.
5. `k8s/monitoring/import-dashboard.sh` и
   `k8s/hw-monitoring/import-dashboard.sh`.

Откат: `kubectl delete -f k8s/monitoring/network-alerts.yaml`; убрать блоки
`prometheus-node-exporter.*` (sidecar/init/extraArgs) и `prometheus.*` из
values и повторить `helm upgrade` соответствующего релиза; удалить дашборд
`nuc8-network-health` через API Grafana. После отката остаются: метрики в
VictoriaMetrics (исчезнут по retention 15d), права `energy_uj` (root:65534
0440 — безвредно, сбрасываются при перезагрузке ноды), ConfigMap
`node-exporter-textfile-scripts`.

## Риски

- Init-контейнер монтирует `/host/sys` read-write (требование чарта для
  `chown`/`chmod` sysfs); меняет только права `energy_uj`. На `nuc3` (4 GiB
  RAM) дополнительная нагрузка минимальна (sidecar `10m/16Mi`, `emptyDir` в
  памяти на 2 файла).
- `WifiSignalWeak` на границе -75 dBm может шуметь при удалении ноды от точки
  доступа (сейчас -43…-48 dBm) — порог стартовый, калибруется по факту.
- Скрейп `cilium-agent` добавляет ~3 цели × 30s; кардинальность `cilium_*`
  умеренная (endpoint/identity метрики зависят от числа подов).

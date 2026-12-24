# Design: мониторинг аппаратных метрик нод NUC8

## Целевая среда

Три ноды (все control-plane + worker, [`docs/plan.md`](../../../docs/plan.md)):

| Нода | Модель | CPU | Диск | Источник данных |
| --- | --- | --- | --- | --- |
| `nuc1` | NUC8i5BEK (NUC8BEB), i5-8259U | 4c/8t, Iris Plus 655 | KINGSTON SM2280S3G2120G 128 GB SATA (`sda`) | `coretemp`, `sda` |
| `nuc2` | NUC8i5BEH (NUC8BEB), i5-8259U | 4c/8t, Iris Plus 655 | WALRAM 128 GB SATA (`sda`) | `coretemp`, `sda` |
| `nuc3` | NUC8i3CYS (NUC8CYB), i3-8121U | 2c/4t, UHD 620 | KINGSTON SNVS500G 500 GB NVMe (`nvme0n1`) | `coretemp`, `nvme0n1` |

Кластер: Debian 13.8, Kubernetes v1.36.8, VictoriaMetrics v1.158.0 (оператор
0.76.0), VMAgent `scraper` ×2 (scrape 30s, `release: monitoring`), VMAlert
`ruler` ×2, Alertmanager 2 реплики, доставка в Telegram через tg-relay
(receiver `alerts`). Мониторинговый стек — чарт `kube-prometheus-stack` 96.8.1
с `prometheus.enabled: false`.

## Пины и поставка (закрытый контур)

| Компонент | Пин | Источник пина | Способ поставки |
| --- | --- | --- | --- |
| `prometheuscommunity/smartctl-exporter` | `v0.15.0` | [GitHub Releases v0.15.0](https://github.com/prometheus-community/smartctl_exporter/releases/tag/v0.15.0) (2026-09-01, smartmontools ≥ 7.0 в образе) | образ запечатывается в приватный registry `192.168.88.210:5000` (`crane pull --platform linux/amd64` на сборщике, затем `import` в containerd нод — как в `images/common/images.list`); пин добавляется в `images/common/images.list` |
| `prom/node-exporter` (чарт) | `v1.13.1` (уже в кластере) | [`kube-prometheus-stack` 96.8.1](https://github.com/prometheus-community/kube-prometheus-stack) → подчарт `prometheus-node-exporter`; [Releases v1.13.1](https://github.com/prometheus/node_exporter/releases/tag/v1.13.1) (2026-11-19) | уже развёрнут DaemonSet'ом, изменений нет |
| `smartmontools` | ≥ 7.0 (в образе экспортера) | [smartmontools 7.x](https://www.smartmontools.org/) — exporter требует ≥ 7.0 для JSON-вывода | встроен в образ `prometheuscommunity/smartctl-exporter`, на хост не ставится |

Принцип «закрытого контура»: единственный новый образ (`smartctl-exporter`)
проходит через существующий офлайн-пайплайн (`images/common/images.list`,
`crane` на сборщике). Плавающих тегов нет.

## Что собирается и откуда

### 1. Температуры CPU / термозоны / частоты / вентилятор — `prometheus-node-exporter`

Уже отдаётся DaemonSet'ом (изменений не требует). Источники в sysfs (сверено
с живым кластером 24.12.2026):

| Метрика | Метрика Prometheus | sysfs-источник | Коллектор |
| --- | --- | --- | --- |
| Ядра CPU (`coretemp`) | `node_hwmon_temp_celsius{chip="platform_coretemp_0"}` (temp1..temp5) | `/sys/class/hwmon/hwmon*/temp*_input` | `hwmon` |
| Температура пакета CPU | `node_thermal_zone_temp{type="x86_pkg_temp"}` | `/sys/class/thermal/thermal_zone*/temp` | `thermal_zone` |
| Текущая частота CPU | `node_cpu_scaling_frequency_hertz` | `/sys/devices/system/cpu/cpu*/cpufreq/scaling_cur_freq` | `cpufreq` |
| Вентилятор (RPM) | `node_hwmon_fan1_rpm` — **ОТСУТСТВУЕТ на NUC8** | `/sys/class/hwmon/hwmon*/fan*_input` — нет драйвера | `hwmon` |

Имена метрик сверены по исходникам `collector/hwmon_linux.go`,
`collector/thermal_zone_linux.go`, `collector/cpufreq_common.go` (node_exporter
1.13.x) и по живым сериям в VictoriaMetrics.

**Ограничения NUC8 (проверено на кластере):**
- **Fan RPM отсутствует**: `node_hwmon_fan1_rpm` = 0 серий на всех трёх нодах —
  ядро Debian не экспортирует обороты кулера в `/sys/class/hwmon/fan*_input`
  (нет драйвера вентилятора NUC8). Правило `NucFanStopped` оставлено, но на
  текущих нодах не сработает (сигнал не появляется); альтернативный индикатор
  отказа охлаждения — рост температуры CPU.
- **`node_cpu_frequency_hertz` пуст** (0 серий); частота отдаётся как
  `node_cpu_scaling_frequency_hertz` (20 серий). В дашбордах/правилах используем
  `scaling_frequency_hertz`.
- **thermal_zone даёт мусор**: `acpitz zone0 = -263.2°C`, `iwlwifi_1` —
  температура Wi-Fi. В правилах берём только `x86_pkg_temp` (температура пакета
  CPU) и отсеиваем отрицательные/нулевые значения.
- **Метка `node` у node-exporter отсутствует**: только `instance` (= IP ноды,
  10.10.200.x) и `pod`. Имя ноды (`nodename`) подтягивается из `node_uname_info`
  по `instance` (`group_left(nodename)`).

### 2. S.M.A.R.T. накопителей — `smartctl_exporter` (DaemonSet)

Один под на ноду, `hostNetwork` не нужен (порт `9633` в pod-сети ноды,
скрейпится VMAgent по node-IP через `kubernetes`-role или static target).
Хост-пути: `/dev` (blkid/blkio-устройства), `/sys` (hwmon/thermal для
температурных атрибутов), `/run/udev` (udev-DataBase для предсказуемых имён).
Права: `privileged: true` (smartctl требует `CAP_SYS_RAWIO`; см. FAQ
smartctl_exporter — `smartctl -d sat` для SATA не работает без root).

Собираемые метрики (из `metrics.go` v0.15.0): `smartctl_device_smart_status`,
`smartctl_device_temperature`, `smartctl_device_available_spare`,
`smartctl_device_available_spare_threshold`, `smartctl_device_percentage_used`,
`smartctl_device_media_errors`, `smartctl_device_power_on_seconds`,
`smartctl_device_attribute` (SATA-атрибуты, `attribute_id`), `smartctl_device`.

### 3. Встроенная графика Intel Iris Plus 655 (опционально)

Отдельного экспортера нет. Варианты:
- `node_hwmon_temp_celsius` из `coretemp` уже покрывает тепловые датчики,
  связанные с iGPU (на NUC8 общий пакетный датчик `Package ID 0`);
- отдельная метрика загрузки GPU (`drm`/`i915`) — только если ядро отдаёт
  `/sys/class/drm/card*/gt*/` или `intel_gpu_top`; для NUC8 это не стабильно.

Решение: **iGPU отдельно не мониторим** — фиксируем в scope (proposal «Out of
Scope»). Тепловая нагрузка графики косвенно видна по `coretemp`/`thermal_zone`.

### 4. Grafana-дашборд «Hardware Health (NUC8)»

Дашборд хранится как **чистый JSON** (`k8s/hw-monitoring/hw-dashboard.json`) —
единственный источник истины. В кластер он доставляется через ConfigMap
`hw-monitoring-dashboard` (метка `grafana_dashboard: "1"`, namespace
`monitoring`), который sidecar `grafana-sc-dashboard` (kiwigrid/k8s-sidecar,
контейнер пода `grafana-0`) watch'ит во всех namespace, кладёт JSON в
`/tmp/dashboards` и дёргает `POST /api/admin/provisioning/dashboards/reload`.
Тот же механизм, что у штатных дашбордов kube-prometheus-stack и Hubble
(`k8s/cilium`).

Чтобы не дублировать ~600 строк JSON в YAML, ConfigMap **генерируется** из
JSON скриптом `k8s/hw-monitoring/build-dashboard.sh` (идемпотентный;
`--check` — проверка актуальности). Править нужно JSON, затем пересобрать
ConfigMap. Это честный способ доставки через sidecar (он читает только
ConfigMap с меткой), но без ручного дублирования.

Панели (datasource-переменная `${DS_PROMETHEUS}`, uid `prometheus` →
vmselect-metrics):

| Панель | Запрос |
| --- | --- |
| Макс. температура ядра CPU (coretemp) | `max by(instance)(node_hwmon_temp_celsius{job="node-exporter",chip="platform_coretemp_0"})` |
| Температура пакета CPU | `max by(instance)(node_thermal_zone_temp{job="node-exporter",type="x86_pkg_temp"})` |
| Макс. частота CPU (ГГц) | `max by(instance)(node_cpu_scaling_frequency_hertz{job="node-exporter"}) / 1e9` |
| Обороты вентилятора fan1 | `min by(instance)(node_hwmon_fan1_rpm{job="node-exporter"})` (на NUC8 пустая — нет драйвера) |
| Температура накопителей | `smartctl_device_temperature{temperature_type="current"}` |
| Available Spare / Percentage Used (NVMe) | `smartctl_device_available_spare` / `smartctl_device_percentage_used` |
| SMART-статус | `smartctl_device_smart_status` (1=OK, 0=FAILED) |
| Ошибки за час | `increase(smartctl_device_media_errors[1h])` / `increase(smartctl_read_total_uncorrected_errors[1h])` |
| Наработка | `smartctl_device_power_on_seconds` |

## Скрейп (ServiceMonitor → VMServiceScrape)

В этом кластере нет `prometheus.yml` в классическом виде: скрейп задаётся
через Prometheus-CRD `ServiceMonitor` (метка `release: monitoring`), который
оператор VictoriaMetrics конвертирует в `VMServiceScrape`, а VMAgent `scraper`
выбирает его по селектору `scrapeConfigSelector`/`serviceScrapeSelector`
(`release: monitoring`, см. `k8s/monitoring/victoriametrics.yaml`). Так же
устроены `otel-collectors.yaml`, `raspisatr/monitoring.yaml`.

Для `smartctl-exporter` добавляем `Service` + `ServiceMonitor` (в том же
манифесте `smartctl-exporter.yaml`), метка `release: monitoring`, порт
`http-metrics` (`9633`), `path: /metrics`, `interval: 30s`:

```yaml
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: smartctl-exporter
  namespace: monitoring
  labels:
    app.kubernetes.io/part-of: homelab
    release: monitoring
spec:
  namespaceSelector:
    matchNames: [monitoring]
  selector:
    matchLabels:
      app.kubernetes.io/name: smartctl-exporter
  endpoints:
    - port: http-metrics
      path: /metrics
      interval: 30s
```

Метка `node` для каждой серии проставляется relabel-ом VMAgent из
`__meta_kubernetes_pod_node_name` (или через `podTargetLabels`/`node`-label
самого DaemonSet'а — см. tasks).

## Правила алертов (PrometheusRule → VMRule)

Файл `k8s/hw-monitoring/hw-alerts.yaml`, CRD `PrometheusRule` с меткой
`release: monitoring` (как `node-memory-alerts.yaml`), группа `hw.rules`.
Правила оценивает VMAlert, доставка — через существующий Alertmanager
(receiver `alerts`).

Базовые правила (пороги согласованы с DoD NUC8):

| Алерт | Условие | severity | for | Обоснование |
| --- | --- | --- | --- | --- |
| `CpuTemperatureCritical` | `node_hwmon_temp_celsius{chip="platform_coretemp_0"} > 90` | critical | 2m | Tjmax i5-8259U ~100°C; 90°C — порог троттлинга |
| `CpuTemperatureWarning` | `node_hwmon_temp_celsius{chip="platform_coretemp_0"} > 80` | warning | 5m | устойчивый нагрев |
| `CpuPkgTemperatureCritical` | `node_thermal_zone_temp{type="x86_pkg_temp"} > 90` | critical | 2m | температура пакета CPU |
| `DiskTemperatureCritical` | `smartctl_device_temperature > 70` | critical | 2m | NVMe/SATA throttling ~70°C |
| `DiskTemperatureWarning` | `smartctl_device_temperature > 60` | warning | 5m | |
| `NucFanStopped` | `node_hwmon_fan1_rpm == 0` | critical | 1m | остановка вентилятора (на NUC8 RPM-метрики отсутствуют — правило молчит) |
| `SmartStatusFailed` | `smartctl_device_smart_status != 0` | critical | 1m | SMART health FAILED |
| `SmartAvailableSpareLow` | `smartctl_device_available_spare < 10` | critical | 2m | резерв NVMe исчерпан |
| `SmartPercentageUsedHigh` | `smartctl_device_percentage_used > 90` | warning | 5m | износ NVMe |
| `SmartMediaErrors` | `increase(smartctl_device_media_errors[1h]) > 0` | critical | 1m | новые unrecovered errors |
| `SmartUncorrectableErrors` | `increase(smartctl_read_total_uncorrected_errors[1h]) > 0` | critical | 1m | SATA read errors |
| `SmartctlExporterDown` | `up{job="smartctl-exporter"} == 0` | warning | 5m | сам экспортер недоступен |

Метка `node`/`nodename` подтягивается: у node-exporter — из `node_uname_info`
(`nodename`) по `instance`; у smartctl-exporter — из relabel ServiceMonitor
(`__meta_kubernetes_pod_node_name` → `node`). Пороги вынесены в комментарии и
легко правятся; в spec они не дублируются.

## Сетевые требования

- `smartctl-exporter` слушает `:9633` в pod-сети; скрейп — из VMAgent
  (те же ноды), ingress не нужен.
- Хост-пути (`/dev`, `/sys`, `/run/udev`) монтируются read-only, кроме
  `/dev` (нужен доступ на запись ioctl).
- `hostNetwork: false` (pod-IP достаточно); метка `node` проставляется
  relabel-ом.

## Порядок применения и откат

Порядок важен:
1. Запечь образ `smartctl-exporter:v0.15.0` в приватный registry (офлайн).
2. Применить `k8s/hw-monitoring/smartctl-exporter.yaml` (DaemonSet + Service +
   ServiceMonitor).
3. Применить `k8s/hw-monitoring/hw-alerts.yaml` (PrometheusRule).
4. Применить `k8s/hw-monitoring/hw-dashboard.yaml` (ConfigMap дашборда Grafana).

Откат:
- `kubectl delete -f k8s/hw-monitoring/smartctl-exporter.yaml -f k8s/hw-monitoring/hw-alerts.yaml -f k8s/hw-monitoring/hw-dashboard.yaml`;
- остаётся: образ в registry (не мешает), метрики в VictoriaMetrics (retention 15d,
  исчезнут сами). PVC/Secret не создаются.

## Риски

- **Кворум etcd 2/3**: DaemonSet не затрагивает control-plane; рестарт подов
  экспортера на ноду не трогает etcd/API-server. Риск минимальный.
- **Ёмкость nuc3** (4 CPU / ~3.9 GiB): один под экспортера ~50m/64Mi — в
  пределах; `priorityClassName` не задаётся (DaemonSet мониторинга уже
  `high-priority`, экспортер S.M.A.R.T. — обычный pod, при вытеснении
  переживает).
- **TopoLVM без репликации**: не затрагивается (экспортер stateless).
- **Вентилятор NUC8**: RPM-метрики могут отсутствовать (см. выше) — правило
  `NucFanStopped` написано defensively; фактическое наличие проверяется на нодах.
- **Закрытый контур**: образ требует запекания в registry; без этого DaemonSet
  не стартует (`IfNotPresent`).

## Проверка принципов проекта

| Гейт (.clinerules/SDD.md) | Статус | Пояснение |
| --- | --- | --- |
| Закрытый контур | ✅ | образ через `images/common/images.list` + приватный registry |
| Идемпотентность | ✅ | `kubectl apply` DaemonSet/Service/PrometheusRule безопасны при повторе |
| Пины версий | ✅ | `smartctl-exporter:v0.15.0`, `node-exporter v1.13.1` — источник в таблице пинов |
| Секретов в git нет | ✅ | секретов нет; скрейп без auth |
| Критерий успеха — команда | ✅ | проверки в tasks.md/README (`curl`, `kubectl`, `vmalert /api/v1/rules`) |
| Порядок/откат | ✅ | раздел выше |
| Кворум etcd / TopoLVM / ёмкость | ✅ | риски описаны, не затрагиваются |
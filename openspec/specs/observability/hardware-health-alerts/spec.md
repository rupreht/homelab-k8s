# observability/hardware-health-alerts Specification

## Purpose

Алерты о физическом здоровье нод NUC8: перегрев CPU и накопителей, деградация
S.M.A.R.T. Правила загружаются VMAlert через `PrometheusRule` → `VMRule` и
попадают в Alertmanager (доставка внешних уведомлений отключена). Метрики
дают `prometheus-node-exporter` (температуры CPU, термозоны, частоты) и
`smartctl-exporter` (S.M.A.R.T. накопителей).

Обороты вентилятора (fan RPM) на текущих нодах NUC8 не экспортируются ядром
(`node_hwmon_fan1_rpm` отсутствует), поэтому правило остановки вентилятора
оставлено как defensive-задел, но не является гарантированным индикатором.

## Requirements

### Requirement: CPU-лимит smartctl-exporter исключает постоянный throttling

Контейнер `smartctl-exporter` в DaemonSet `monitoring/smartctl-exporter`
SHALL иметь `limits.cpu: 1000m` (при `requests.cpu: 50m`), чтобы однопоточный
всплеск `smartctl` при опросе диска раз в 60 с укладывался в CFS-квоту и
правило `CPUThrottlingHigh` по подам экспортёра не находилось в состоянии
`firing`.

#### Scenario: Лимит CPU поднят в манифесте и в кластере

- **WHEN** выполняют
  `kubectl -n monitoring get daemonset smartctl-exporter -o jsonpath='{.spec.template.spec.containers[0].resources.requests.cpu} {.spec.template.spec.containers[0].resources.limits.cpu}'`
- **THEN** вывод — `50m 1`, а
  `rg -n 'cpu: 1000m' k8s/hw-monitoring/smartctl-exporter.yaml` печатает
  строку с `limits`-квотой экспортёра

#### Scenario: Throttling экспортёра ниже порога алерта

- **WHEN** через 10–15 минут после `kubectl apply -f k8s/hw-monitoring/smartctl-exporter.yaml`
  выполняют (порт-форвард `svc/vmselect-metrics 8481:8481`)
  `curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=100 * sum(rate(container_cpu_cfs_throttled_periods_total{namespace="monitoring",container="smartctl-exporter"}[5m])) by (pod) / sum(rate(container_cpu_cfs_periods_total{namespace="monitoring",container="smartctl-exporter"}[5m])) by (pod)'`
- **THEN** для всех трёх подов (`nuc1`/`nuc2`/`nuc3`) значение меньше `25`, а
  запрос с выражением
  `ALERTS{alertname="CPUThrottlingHigh",namespace="monitoring",container="smartctl-exporter",alertstate="firing"}`
  возвращает пустой результат

### Requirement: Перегрев CPU поднимает critical до троттлинга

Правило `CpuTemperatureCritical` SHALL срабатывать при
`node_hwmon_temp_celsius{chip="platform_coretemp_0"} > 90` дольше `2m` с
`severity: critical`; `CpuTemperatureWarning` SHALL срабатывать при `> 80`
дольше `5m` с `severity: warning`; `CpuPkgTemperatureCritical` SHALL срабатывать
при `node_thermal_zone_temp{type="x86_pkg_temp"} > 90` дольше `2m` с
`severity: critical`. Имя ноды подтягивается из `node_uname_info` (nodename)
по `instance`.

#### Scenario: Правила перегрева CPU загружены VMAlert

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule hw-monitoring.rules -o jsonpath='{range .spec.groups[?(@.name=="hw-cpu.rules")].rules[?(@.alert=="CpuTemperatureCritical")]}{.alert} {.for} {.labels.severity}{"\n"}{end}'`
  и `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080`
- **THEN** вывод — `CpuTemperatureCritical 2m critical`, а
  `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] | select(.name=="hw-cpu.rules") | .rules[] | select(.name=="CpuTemperatureCritical") | .health'` печатает `ok`

### Requirement: Перегрев накопителей определяется по S.M.A.R.T.-температуре

Правило `DiskTemperatureCritical` SHALL срабатывать при
`smartctl_device_temperature > 70` дольше `2m` с `severity: critical`;
`DiskTemperatureWarning` SHALL срабатывать при `> 60` дольше `5m` с
`severity: warning`.

#### Scenario: Правила перегрева дисков загружены

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule hw-monitoring.rules -o jsonpath='{range .spec.groups[?(@.name=="hw-smart.rules")].rules[?(@.alert=="DiskTemperatureCritical")]}{.expr}{"\n"}{end}'`
- **THEN** вывод содержит `smartctl_device_temperature` и `70`

### Requirement: Остановка вентилятора — defensive-правило (на NUC8 RPM нет)

Правило `NucFanStopped` SHALL срабатывать при
`node_hwmon_fan1_rpm == 0` дольше `1m` с `severity: critical`. На текущих нодах
NUC8 ядро не экспортирует обороты вентилятора (`node_hwmon_fan1_rpm` отсутствует),
поэтому правило молчит и не является гарантированным индикатором; его наличие
зафиксировано как задел на случай появления RPM-метрики.

#### Scenario: Правило остановки вентилятора загружено

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule hw-monitoring.rules -o jsonpath='{range .spec.groups[?(@.name=="hw-fan.rules")].rules[?(@.alert=="NucFanStopped")]}{.expr} {.for} {.labels.severity}{"\n"}{end}'`
- **THEN** вывод содержит `node_hwmon_fan1_rpm`, `== 0` и `1m critical`

### Requirement: Деградация S.M.A.R.T. накопителей поднимает алерты

Правила `SmartStatusFailed` (`smartctl_device_smart_status != 0`, `1m`,
critical), `SmartAvailableSpareLow` (`smartctl_device_available_spare < 10`,
`2m`, critical), `SmartPercentageUsedHigh`
(`smartctl_device_percentage_used > 90`, `5m`, warning),
`SmartMediaErrors` (`increase(smartctl_device_media_errors[1h]) > 0`, `1m`,
critical) и `SmartUncorrectableErrors`
(`increase(smartctl_read_total_uncorrected_errors[1h]) > 0`, `1m`, critical)
SHALL быть загружены VMAlert.

#### Scenario: Правила деградации S.M.A.R.T. загружены

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule hw-monitoring.rules -o jsonpath='{range .spec.groups[?(@.name=="hw-smart.rules")].rules[?(@.alert=="SmartAvailableSpareLow")]}{.expr}{"\n"}{end}'`
- **THEN** вывод содержит `smartctl_device_available_spare` и `< 10`, а
  `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] | select(.name=="hw-smart.rules") | .rules[].health'` печатает только `ok`

### Requirement: Потеря доступности smartctl-exporter видна

Правило `SmartctlExporterDown` SHALL срабатывать при
`up{job="smartctl-exporter"} == 0` дольше `5m` с `severity: warning`, чтобы
пропадание метрик S.M.A.R.T. было видно, а не молчало.

#### Scenario: Правило доступности экспортера загружено

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule hw-monitoring.rules -o jsonpath='{range .spec.groups[?(@.name=="hw-smart.rules")].rules[?(@.alert=="SmartctlExporterDown")]}{.expr} {.for}{"\n"}{end}'`
- **THEN** вывод содержит `up{job="smartctl-exporter"}`, `== 0` и `5m`

### Requirement: smartctl-exporter развёрнут DaemonSet'ом с доступом к устройствам

DaemonSet `smartctl-exporter` SHALL запускать по одному поду на ноду с
`privileged: true`, хост-путями `/dev`, `/sys`, `/run/udev` (read-only, кроме
`/dev`) и образом `prometheuscommunity/smartctl-exporter:v0.15.0`; Service
`smartctl-exporter` и `ServiceMonitor` (метка `release: monitoring`) SHALL
обеспечивать скрейп VMAgent'ом по порту `9633` с простановкой метки `node`.

#### Scenario: DaemonSet и ServiceMonitor применены

- **WHEN** выполняют
  `kubectl -n monitoring get daemonset smartctl-exporter -o jsonpath='{.spec.template.spec.containers[0].image}'`
  и `kubectl -n monitoring get servicemonitor smartctl-exporter -o jsonpath='{.spec.endpoints[0].port}'`
- **THEN** первый печатает `prometheuscommunity/smartctl-exporter:v0.15.0`,
  второй — `http-metrics`, а
  `kubectl -n monitoring get pods -l app.kubernetes.io/name=smartctl-exporter -o wide` показывает по `1/1 Running` поду на каждой ноде

### Requirement: Правила hw-monitoring.rules доставляются контуром алертов

`PrometheusRule` `monitoring/hw-monitoring.rules` SHALL иметь метку
`release: monitoring`, чтобы оператор VictoriaMetrics конвертировал его в
`VMRule` и VMAlert оценивал правила с доставкой через существующий receiver
`alerts`.

#### Scenario: PrometheusRule помечен release=monitoring

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule hw-monitoring.rules -o jsonpath='{.metadata.labels.release}'`
- **THEN** вывод — `monitoring`, а `kubectl -n monitoring get vmrule hw-monitoring.rules -o jsonpath='{.status.condition}'` содержит `operational`

### Requirement: Дашборд «Hardware Health (NUC8)» хранится как чистый JSON

Grafana-дашборд SHALL храниться как чистый JSON
`k8s/hw-monitoring/hw-dashboard.json` (единственный источник истины) с панелями
температур CPU (coretemp/x86_pkg_temp), частоты CPU, RPM вентилятора,
температуры накопителей, available spare, percentage used, SMART-статуса,
ошибок и наработки.

#### Scenario: JSON дашборда валиден

- **WHEN** выполняют `python3 -c "import json; json.load(open('k8s/hw-monitoring/hw-dashboard.json'))"`
- **THEN** команда завершается без ошибки (JSON валиден), а
  `python3 -c "import json; d=json.load(open('k8s/hw-monitoring/hw-dashboard.json')); print(d['title'], d['uid'])"`
  печатает `Hardware Health (NUC8) nuc8-hardware-health`

### Requirement: Дашборд импортируется в Grafana через HTTP API

Дашборд SHALL импортироваться в Grafana через `POST /api/dashboards/db`
(скрипт `k8s/hw-monitoring/import-dashboard.sh`, идемпотентный с
`overwrite: true`); ConfigMap и sidecar-провижининг не используются.

#### Scenario: Дашборд виден в Grafana после импорта

- **WHEN** выполняют `k8s/hw-monitoring/import-dashboard.sh`
  и `kubectl -n monitoring port-forward svc/grafana 3000:80` с авторизацией
  admin, затем `curl -s -u admin:$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d) 'http://localhost:3000/api/search?type=dash-db'`
- **THEN** первый печатает `OK: дашборд импортирован — uid: nuc8-hardware-health`,
  а третий содержит дашборд с title `Hardware Health (NUC8)` и uid
  `nuc8-hardware-health`

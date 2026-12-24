# Tasks: мониторинг аппаратных метрик нод NUC8

## Фаза 1 — Подготовка

- [x] 1.1. Запечь образ `prometheuscommunity/smartctl-exporter:v0.15.0` в
  приватный registry (офлайн-пайплайн, как в `docs/versions.md`):
  `crane copy --insecure prometheuscommunity/smartctl-exporter:v0.15.0
  192.168.88.210:5000/prometheuscommunity/smartctl-exporter:v0.15.0`.
  Проверка: `crane digest --insecure 192.168.88.210:5000/prometheuscommunity/smartctl-exporter:v0.15.0`
  → непустой `sha256:…`. Точный путь к образцу пайплайна — `docs/versions.md`
  (строка `crane copy --insecure`).
- [x] 1.2. Добавить пин образа в `images/common/images.list` (секция
  «Центральная наблюдаемость»): `prometheuscommunity/smartctl-exporter:v0.15.0`
  с digest'ом из п.1.1. Проверка: `rg smartctl images/common/images.list`.
- [x] 1.3. Уточнить на нодах наличие RPM-метрики вентилятора (для полноты
  design): на каждой ноде `ls /sys/class/hwmon/hwmon*/fan*_input` — ожидаемо
  пусто (драйвера нет); зафиксировать вывод в design.md/README. Проверка:
  вывод `ls` пустой на всех трёх нодах.

## Фаза 2 — Основа (DaemonSet + Service + ServiceMonitor)

- [x] 2.1. Применить `k8s/hw-monitoring/smartctl-exporter.yaml`:
  `kubectl apply -f k8s/hw-monitoring/smartctl-exporter.yaml`. Проверка:
  `kubectl -n monitoring get daemonset smartctl-exporter` → `DESIRED 3 READY 3`;
  `kubectl -n monitoring get pods -l app.kubernetes.io/name=smartctl-exporter
  -o wide` → по `1/1 Running` поду на nuc1/nuc2/nuc3.
- [x] 2.2. Проверить, что метрики S.M.A.R.T. появляются в VictoriaMetrics:
  `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481` и
  `curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query'
  --data-urlencode 'query=smartctl_device_temperature'` → непустой результат
  с меткой `device` и `node` (nuc1/nuc2 — `sda`, nuc3 — `nvme0n1`).
  Проверка: `count > 0`.
- [x] 2.3. Проверить, что ServiceMonitor подхвачен VMAgent:
  `kubectl -n monitoring get vmlocalscrape smartctl-exporter` или в UI VMAgent —
  цель `job=smartctl-exporter` в `up`. Проверка: `up{job="smartctl-exporter"} == 1`
  на каждой ноде.

## Фаза 3 — Сценарии (правила алертов)

- [x] 3.1. Применить `k8s/hw-monitoring/hw-alerts.yaml`:
  `kubectl apply -f k8s/hw-monitoring/hw-alerts.yaml`. Проверка:
  `kubectl -n monitoring get prometheusrule hw-monitoring.rules` существует;
  `kubectl -n monitoring get vmrule hw-monitoring.rules` → статус `operational`.
- [x] 3.2. Проверить загрузку правил в VMAlert:
  `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080` и
  `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] |
  select(.name | startswith("hw-")) | .rules[] | [.name,.health] | @tsv'` →
  все правила `health: ok` (перечень: `CpuTemperatureCritical`,
  `CpuTemperatureWarning`, `CpuPkgTemperatureCritical`, `NucFanStopped`,
  `DiskTemperatureCritical`, `DiskTemperatureWarning`, `SmartStatusFailed`,
  `SmartAvailableSpareLow`, `SmartPercentageUsedHigh`, `SmartMediaErrors`,
  `SmartUncorrectableErrors`, `SmartctlExporterDown`).
- [x] 3.3. Проверить, что правила перегрева CPU реально срабатывают на текущих
  температурах (coretemp ~64–71°C, x86_pkg_temp ~76–77°C): порог 80°C не должен
  срабатывать в штате. Проверка: в `curl localhost:8080/api/v1/rules` у
  `CpuTemperatureWarning` `health: ok`, алерт не в `firing`.
- [x] 3.4. Проверить доставку в Alertmanager: тестовый `PrometheusRule` или
  реальный срабатывающий алерт доходит до receiver `alerts` (Telegram).
  Проверка: `kubectl -n monitoring get alertmanager --all-namespaces` → алерт
  в `active`; сообщение в Telegram (или в логах релея `tg-relay`).

## Фаза 3b — Дашборд Grafana

- [x] 3b.1. Создать `k8s/hw-monitoring/hw-dashboard.json` (чистый JSON
  дашборда «Hardware Health (NUC8)») и генератор `build-dashboard.sh`, который
  собирает ConfigMap `hw-monitoring-dashboard` (метка `grafana_dashboard: "1"`)
  из JSON; применить:
  `k8s/hw-monitoring/build-dashboard.sh && kubectl apply -f k8s/hw-monitoring/hw-dashboard.yaml`.
  Проверка: `k8s/hw-monitoring/build-dashboard.sh --check` → `OK: … актуален`;
  `kubectl -n monitoring get configmap hw-monitoring-dashboard -o jsonpath='{.metadata.labels.grafana_dashboard}'`
  → `1`; в логах sidecar `grafana-sc-dashboard` — `Writing /tmp/dashboards/hw-dashboard.json` и
  `reload: 200 OK`.
- [x] 3b.2. Проверить, что дашборд виден в Grafana и панели отдают данные:
  `curl -s -u admin:$PASS 'http://localhost:3000/api/search?type=dash-db'`
  содержит `Hardware Health (NUC8)`; запрос панелей через
  `datasources/proxy/uid/prometheus` возвращает непустые серии
  (`node_hwmon_temp_celsius`, `smartctl_device_temperature`).

## Фаза 4 — Доводка

- [x] 4.1. Обновить `docs/plan.md` (строка «Наблюдаемость»): добавить
  `smartctl-exporter` DaemonSet, правила `hw-monitoring.rules` и Grafana-дашборд
  «Hardware Health (NUC8)».
- [x] 4.2. Обновить `docs/versions.md`: пин `smartctl-exporter:v0.15.0` и
  digest, строка в таблице образов.
- [x] 4.3. Создать `k8s/hw-monitoring/README.md` по шаблону `.clinerules/IaC.md`
  (Файлы, Предварительные требования, Установка, Проверка с «Ожидаемо: …»,
  Удаление).
- [x] 4.4. Идемпотентность: повторный `kubectl apply -f k8s/hw-monitoring/` —
  без изменений/ошибок. Откат: `kubectl delete -f k8s/hw-monitoring/` —
  ресурсы чистые, метрики исчезают по retention.
- [x] 4.5. Заархивировать change (`openspec archive monitor-nuc-hardware-metrics`),
  спека `observability/hardware-health-alerts` скопирована в
  `openspec/specs/`.
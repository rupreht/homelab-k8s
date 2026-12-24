# SmartctlExporter + правила аппаратных алертов — S.M.A.R.T. и температуры нод NUC8

Мониторинг физического здоровья нод NUC8 ([`docs/hardware.md`](../../docs/hardware.md)):
S.M.A.R.T. накопителей (температура, available spare, percentage used, media
errors) через `smartctl-exporter` (DaemonSet) и правила алертов по
перегреву CPU/дисков и деградации S.M.A.R.T. через `PrometheusRule`
(`hw-monitoring.rules`). Температуры CPU/термозоны/частоты уже отдаёт
`prometheus-node-exporter` (DaemonSet чарта `kube-prometheus-stack`).

## Файлы

| Файл | Назначение |
| --- | --- |
| `smartctl-exporter.yaml` | ServiceAccount + DaemonSet + Service + ServiceMonitor `smartctl-exporter` (образ `prometheuscommunity/smartctl-exporter:v0.15.0`, privileged + `runAsUser: 0`, хост-пути `/dev`, `/sys`, `/run/udev`, толерация на taint `dedicated=blocked`) |
| `hw-alerts.yaml` | `PrometheusRule` `hw-monitoring.rules` (группы `hw-cpu.rules`, `hw-fan.rules`, `hw-smart.rules`) — перегрев CPU/дисков, остановка вентилятора, деградация S.M.A.R.T., доступность экспортера |
| `hw-dashboard.json` | Grafana-дашборд «Hardware Health (NUC8)» — чистый JSON, единственный источник истины |
| `build-dashboard.sh` | Генератор ConfigMap из JSON (идемпотентный; `--check` — проверка актуальности) |
| `hw-dashboard.yaml` | ConfigMap `hw-monitoring-dashboard` (метка `grafana_dashboard: "1"`) — **генерируется** из `hw-dashboard.json`, вручную не править |

## Предварительные требования

1. Образ `prometheuscommunity/smartctl-exporter:v0.15.0` запечён в приватный
   registry `192.168.88.210:5000` (офлайн-пайплайн, как в
   [`images/common/images.list`](../../images/common/images.list)):
   ```bash
   crane copy --insecure prometheuscommunity/smartctl-exporter:v0.15.0 \
     192.168.88.210:5000/prometheuscommunity/smartctl-exporter:v0.15.0
   ```
   Проверка: `crane digest --insecure 192.168.88.210:5000/prometheuscommunity/smartctl-exporter:v0.15.0`
   → непустой `sha256:…`.
2. Namespace `monitoring` (существует, метка `release=monitoring`).
3. Оператор VictoriaMetrics и VMAlert `ruler` (уже развёрнуты,
   `k8s/monitoring/victoriametrics.yaml`).

## Установка

Порядок важен: сначала DaemonSet + Service + ServiceMonitor, потом правила.

```bash
kubectl apply -f k8s/hw-monitoring/smartctl-exporter.yaml
kubectl apply -f k8s/hw-monitoring/hw-alerts.yaml
# ConfigMap дашборда генерируется из JSON (не править вручную):
k8s/hw-monitoring/build-dashboard.sh
kubectl apply -f k8s/hw-monitoring/hw-dashboard.yaml
```

Все `kubectl apply` идемпотентны (повторный запуск безопасен). При правке
`hw-dashboard.json` пересобери ConfigMap: `k8s/hw-monitoring/build-dashboard.sh`
(проверка актуальности — `build-dashboard.sh --check`).

## Проверка

### DaemonSet и поды

```bash
kubectl -n monitoring get daemonset smartctl-exporter
kubectl -n monitoring get pods -l app.kubernetes.io/name=smartctl-exporter -o wide
```

**Ожидаемо:** `DESIRED 3 READY 3`; по `1/1 Running` поду на каждой ноде
(`nuc1`, `nuc2`, `nuc3`). На `nuc3` под调度нется только благодаря толерации
`operator: Exists` (nuc3 имеет taint `dedicated=blocked:NoSchedule`).

### Метки S.M.A.R.T. в VictoriaMetrics

```bash
kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' \
  --data-urlencode 'query=smartctl_device_temperature'
```

**Ожидаемо:** непустой результат с метками `device` (`sda` на nuc1/nuc2,
`nvme0` на nuc3), `node` и `temperature_type="current"`. Пример:
`sda nuc1 52`, `nvme0 nuc3 30`.

### Правила загружены VMAlert

```bash
kubectl -n monitoring get prometheusrule hw-monitoring.rules
kubectl -n monitoring get vmrule hw-monitoring.rules
kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080
curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] |
  select(.name | startswith("hw-")) | .rules[] | [.name,.health] | @tsv'
```

**Ожидаемо:** `vmrule hw-monitoring.rules` → `STATUS operational`; все 12
правил (`CpuTemperatureCritical`, `CpuTemperatureWarning`,
`CpuPkgTemperatureCritical`, `NucFanStopped`, `DiskTemperatureCritical`,
`DiskTemperatureWarning`, `SmartStatusFailed`, `SmartAvailableSpareLow`,
`SmartPercentageUsedHigh`, `SmartMediaErrors`, `SmartUncorrectableErrors`,
`SmartctlExporterDown`) → `health: ok`.

### Доступность экспортера (scrape)

```bash
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' \
  --data-urlencode 'query=up{job="smartctl-exporter"}'
```

**Ожидаемо:** 3 серии (`nuc1`, `nuc2`, `nuc3`) со значением `1`.

### Дашборд Grafana

```bash
kubectl -n monitoring get configmap hw-monitoring-dashboard -o jsonpath='{.metadata.labels.grafana_dashboard}'
```

**Ожидаемо:** `1` (метка, по которой sidecar `grafana-sc-dashboard` подхватывает
ConfigMap). В UI Grafana (`https://grafana.homelab.lan`) дашборд
«Hardware Health (NUC8)» появляется автоматически после reload sidecar'а
(~30 с). Проверка через API:

```bash
PASS=$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)
kubectl -n monitoring port-forward svc/grafana 3000:80 &
curl -s -u "admin:$PASS" 'http://localhost:3000/api/search?type=dash-db' | grep -o 'Hardware Health (NUC8)'
```

**Ожидаемо:** `Hardware Health (NUC8)`.

## Полезные параметры

| Параметр | Значение | Где |
| --- | --- | --- |
| Порт экспортера | `9633` | `smartctl-exporter.yaml` (containerPort, Service, ServiceMonitor) |
| Интервал опроса smartctl | `60s` (`--smartctl.interval`) | `smartctl-exporter.yaml` (args) |
| Порог CPU critical / warning | `90°C` / `80°C` | `hw-alerts.yaml` (`hw-cpu.rules`) |
| Порог диска critical / warning | `70°C` / `60°C` | `hw-alerts.yaml` (`hw-smart.rules`) |
| `smartctl_device_smart_status` | `1 = PASSED/OK`, `0 = FAILED` | проверено на живых дисках |

## Диагностика

- **`Permission denied` на `/dev/sda` / `/dev/nvme0`**: образ
  `smartctl-exporter` задан `USER nobody` (Dockerfile), а устройства
  `root:disk 660`. Решение — `runAsUser: 0` в `securityContext` (уже в
  манифесте). Без этого smartctl не может открыть блок-устройство.
- **Под не调度нулся на `nuc3`**: taint `dedicated=blocked:NoSchedule`.
  Решение — толерация `operator: Exists` (уже в манифесте, как у
  `monitoring-prometheus-node-exporter`).
- **Нет метрик fan RPM**: на NUC8 ядро не экспортирует обороты вентилятора в
  `/sys/class/hwmon/fan*_input` (`node_hwmon_fan1_rpm` = 0 серий). Правило
  `NucFanStopped` молчит; индикатор отказа охлаждения — рост температуры CPU.
- **`smartctl_device_temperature` с несколькими `temperature_type`**: у NVMe
  есть `current`, `critical_limit_max`, `op_limit_max`; в алертах фильтруем
  `temperature_type="current"`.

## Удаление

```bash
kubectl delete -f k8s/hw-monitoring/hw-alerts.yaml
kubectl delete -f k8s/hw-monitoring/hw-dashboard.yaml
kubectl delete -f k8s/hw-monitoring/smartctl-exporter.yaml
```

**Ожидаемо:** PVC/Secret не создаются; остаётся только образ в приватном
registry (не мешает) и метрики в VictoriaMetrics (исчезают по retention 15d).
ConfigMap `hw-monitoring-dashboard` удаляется вместе с дашбордом из Grafana
(sidecar уберёт файл из `/tmp/dashboards`).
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
| `smartctl-exporter.yaml` | ServiceAccount + DaemonSet + Service + ServiceMonitor `smartctl-exporter` (образ `prometheuscommunity/smartctl-exporter:v0.15.0`, privileged + `runAsUser: 0`, хост-пути `/dev`, `/sys`, `/run/udev`, толерация на taint `dedicated=blocked`, CPU `requests 50m` / `limits 1000m` — чтобы всплеск `smartctl` не троттлился, change `fix-smartctl-exporter-throttling`) |
| `hw-alerts.yaml` | `PrometheusRule` `hw-monitoring.rules` (группы `hw-cpu.rules`, `hw-fan.rules`, `hw-smart.rules`) — перегрев CPU/дисков, остановка вентилятора, деградация S.M.A.R.T., доступность экспортера |
| (дашборд) | Grafana-дашборд «Hardware Health (NUC8)» (uid `nuc8-hardware-health`) — `GrafanaDashboard` CR `nuc8-hardware-health` с инлайн JSON в [`../monitoring/grafana-dashboards/custom.yaml`](../monitoring/grafana-dashboards/custom.yaml) (change `grafana-operator`; локальные `hw-dashboard.json` и `import-dashboard.sh` удалены — доставлялся импортом через HTTP API под admin-паролем) |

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
# Дашборд Grafana — GrafanaDashboard CR (change grafana-operator; оператор
# Grafana в кластере обязателен, см. k8s/monitoring/README.md)
kubectl apply -f k8s/monitoring/grafana-dashboards/custom.yaml
```

`kubectl apply` идемпотентны; дашборд применяется тем же CR-файлом (оператор
Grafana периодически сверяет его с экземпляром, `resyncPeriod: 10m`).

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

### Отсутствие CPU-throttling экспортёра

```bash
kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481
# 1) доля throttled-периодов CFS по подам экспортёра (должна быть < 25%)
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' \
  --data-urlencode 'query=100 * sum(rate(container_cpu_cfs_throttled_periods_total{namespace="monitoring",container="smartctl-exporter"}[5m])) by (pod) / sum(rate(container_cpu_cfs_periods_total{namespace="monitoring",container="smartctl-exporter"}[5m])) by (pod)'
# 2) алерт CPUThrottlingHigh по экспортёру не в состоянии firing
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' \
  --data-urlencode 'query=ALERTS{alertname="CPUThrottlingHigh",namespace="monitoring",container="smartctl-exporter",alertstate="firing"}'
```

**Ожидаемо:** по всем трём подам (`nuc1`/`nuc2`/`nuc3`) значение < 25
(после снятия throttling — единицы процентов или 0; до правки лимита было
61.0/64.3/73.8% при `limits.cpu: 200m`), второй запрос возвращает пустой
результат (`"result":[]`). После `kubectl apply` поды перекатываются по
одному (`maxUnavailable: 1`), замер имеет смысл через 10–15 минут.

### Доступность экспортера (scrape)

```bash
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' \
  --data-urlencode 'query=up{job="smartctl-exporter"}'
```

**Ожидаемо:** 3 серии (`nuc1`, `nuc2`, `nuc3`) со значением `1`.

### Дашборд Grafana

```bash
kubectl -n monitoring get grafanadashboard nuc8-hardware-health \
  -o jsonpath='{.status.conditions[?(@.type=="DashboardSynchronized")].status}{"\n"}'   # True
kubectl -n monitoring get grafanadashboard nuc8-hardware-health \
  -o jsonpath='{.spec.folder}{"\n"}'                                                   # General
# в Grafana (port-forward svc/grafana-service 3000:3000, admin:<пароль>):
curl -s -u admin:<пароль> 'http://localhost:3000/api/search?type=dash-db&limit=200' \
  | jq -r '.[] | select(.uid=="nuc8-hardware-health") | .title'   # Hardware Health (NUC8)
```

**Ожидаемо:** `DashboardSynchronized=True`, папка `General`, в списке дашбордов
Grafana есть «Hardware Health (NUC8)» (uid `nuc8-hardware-health`); сам JSON
лежит в `spec.json` CR (`kubectl -n monitoring get grafanadashboard
nuc8-hardware-health -o jsonpath='{.spec.json}' | jq .title`).

## Полезные параметры

| Параметр | Значение | Где |
| --- | --- | --- |
| Порт экспортера | `9633` | `smartctl-exporter.yaml` (containerPort, Service, ServiceMonitor) |
| Интервал опроса smartctl | `60s` (`--smartctl.interval`) | `smartctl-exporter.yaml` (args) |
| Ресурсы экспортёра | `requests 50m` / `limits 1000m` CPU, `64Mi` / `128Mi` memory | `smartctl-exporter.yaml` (`resources`) |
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
- **`CPUThrottlingHigh` по `smartctl-exporter` (все ноды, 60–74% периодов)**:
  при `limits.cpu: 200m` однопоточный всплеск `smartctl` (опрос диска раз в
  60с, ~0.2–0.3 CPU·с) растягивался CFS-квотой. Решение — `limits.cpu: 1000m`
  (`requests.cpu` остаётся `50m`), change `fix-smartctl-exporter-throttling`;
  проверка — PromQL из раздела «Отсутствие CPU-throttling экспортёра».
- **`smartctl_device_temperature` с несколькими `temperature_type`**: у NVMe
  есть `current`, `critical_limit_max`, `op_limit_max`; в алертах фильтруем
  `temperature_type="current"`.

## Удаление

```bash
kubectl delete -f k8s/hw-monitoring/hw-alerts.yaml
kubectl delete -f k8s/hw-monitoring/smartctl-exporter.yaml
# Дашборд — GrafanaDashboard CR (удаляется вместе с остальными кастомными:
# kubectl delete grafanadashboard nuc8-hardware-health -n monitoring; оператор
# удалит дашборд из Grafana по ownerReference/resync)
kubectl delete grafanadashboard nuc8-hardware-health -n monitoring --ignore-not-found
```

**Ожидаемо:** PVC/Secret не создаются; остаётся только образ в приватном
registry (не мешает) и метрики в VictoriaMetrics (исчезают по retention 15d).
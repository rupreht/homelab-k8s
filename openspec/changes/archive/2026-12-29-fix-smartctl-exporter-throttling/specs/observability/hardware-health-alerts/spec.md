## ADDED Requirements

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

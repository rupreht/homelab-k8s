## ADDED Requirements

### Requirement: CPU-лимит vmstorage исключает постоянный throttling

VMStorage SHALL иметь CPU-лимит, достаточный для всплесков слияний и скрейпов,
чтобы алерт `CPUThrottlingHigh` по контейнеру `vmstorage` не находился в
состоянии firing при штатной нагрузке.

#### Scenario: Throttling vmstorage ниже порога алерта

- **WHEN** после переката подов `vmstorage` выполняют
  `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481` и запрос
  `curl -s 'localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=100 * sum by (pod) (rate(container_cpu_cfs_throttled_periods_total{namespace="monitoring",container="vmstorage"}[5m])) / sum by (pod) (rate(container_cpu_cfs_periods_total{namespace="monitoring",container="vmstorage"}[5m]))'`
- **THEN** для каждого пода `vmstorage-metrics-*` значение меньше `25`, а
  `ALERTS{alertname="CPUThrottlingHigh",namespace="monitoring",container="vmstorage",alertstate="firing"}`
  пуст

#### Scenario: vmstorage работает с новым лимитом

- **WHEN** выполняют
  `kubectl -n monitoring get pod vmstorage-metrics-0 vmstorage-metrics-1 -o jsonpath='{range .items[*]}{.metadata.name}={.spec.containers[0].resources.limits.cpu}{"\n"}{end}'`
- **THEN** оба пода в статусе `Running` и их лимит CPU — `1500m`

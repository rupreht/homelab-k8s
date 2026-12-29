## ADDED Requirements

### Requirement: CPU-лимиты vmselect и vmalert исключают очередь запросов при интервалах 30s

`vmselect` SHALL иметь CPU `requests 200m`/`limits 2000m` (2 CPU →
`GOMAXPROCS=2`, дефолтный `-search.maxConcurrentRequests=4`), а `vmalert` —
CPU `requests 100m`/`limits 1000m`, чтобы при штатных интервалах сбора и
оценки 30s в логах `vmalert` не было ошибок `429` от `vmselect`.

#### Scenario: Ресурсы vmselect и vmalert применены

- **WHEN** выполняют
  `kubectl -n monitoring get pod -l app.kubernetes.io/name=vmselect -o jsonpath='{range .items[*]}{.metadata.name}={.spec.containers[0].resources.requests.cpu}/{.spec.containers[0].resources.limits.cpu}{"\n"}{end}'`
  и то же для `app.kubernetes.io/name=vmalert`
- **THEN** для обоих подов `vmselect-metrics-*` выводится `=200m/2`, для
  обоих подов `vmalert-ruler-*` — `=100m/1`, все поды `Running`

#### Scenario: Конкурентность vmselect выросла

- **WHEN** выполняют порт-форвард `svc/vmselect-metrics 8481:8481` и
  запрос `curl -s localhost:8481/metrics | rg 'vm_concurrent_select_capacity|process_cpu_cores_available'`
- **THEN** вывод содержит `vm_concurrent_select_capacity 4` и
  `process_cpu_cores_available 2` (до change — 2 и 1)

#### Scenario: В логах vmalert нет 429 от vmselect

- **WHEN** через 10–15 минут после применения выполняют
  `kubectl -n monitoring logs -l app.kubernetes.io/name=vmalert --since=15m | rg -c 'unexpected response code 429'`
- **THEN** вывод `0` (или пустой, если `rg` не нашёл совпадений; код возврата
  не является ошибкой проверки)

#### Scenario: Интервалы остаются штатными 30 секундами

- **WHEN** выполняют
  `kubectl -n monitoring get vmagent scraper -o jsonpath='{.spec.scrapeInterval}'`,
  `kubectl -n monitoring get vmalert ruler -o jsonpath='{.spec.evaluationInterval}'`
  и `kubectl -n monitoring get vmcluster metrics -o jsonpath='{.spec.vmstorage.extraArgs.dedup\.minScrapeInterval} {.spec.vmselect.extraArgs.dedup\.minScrapeInterval}'`
- **THEN** выводы — `30s`, `30s` и `30s 30s`

### Requirement: CPU-лимит textfile-collector исключает постоянный throttling при цикле 30s

Сайдкар `textfile-collector` пода node-exporter SHALL иметь
`limits.cpu: 1000m` (при `requests.cpu: 10m` и цикле обновления 30 с), чтобы
однопоточный всплеск busybox-скрипта укладывался в CFS-квоту и алерт
`CPUThrottlingHigh` по контейнеру `textfile-collector` не находился в
состоянии firing.

#### Scenario: Throttling textfile-collector ниже порога алерта

- **WHEN** через 10–15 минут после `helm upgrade` выполняют (порт-форвард
  `svc/vmselect-metrics 8481:8481`)
  `curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=100 * sum by (pod) (rate(container_cpu_cfs_throttled_periods_total{namespace="monitoring",container="textfile-collector"}[5m])) / sum by (pod) (rate(container_cpu_cfs_periods_total{namespace="monitoring",container="textfile-collector"}[5m]))'`
- **THEN** для всех трёх подов node-exporter значение меньше `25`, а запрос с
  выражением
  `ALERTS{alertname="CPUThrottlingHigh",namespace="monitoring",container="textfile-collector",alertstate="firing"}`
  возвращает пустой результат

#### Scenario: Лимит CPU textfile-collector и интервал в кластере

- **WHEN** выполняют
  `kubectl -n monitoring get pod -l app.kubernetes.io/name=prometheus-node-exporter -o jsonpath='{range .items[*]}{.metadata.name}={.spec.containers[?(@.name=="textfile-collector")].resources.limits.cpu}{"\n"}{end}'`
  и
  `kubectl -n monitoring get cm node-exporter-textfile-scripts -o jsonpath='{.data.collect\.sh}' | rg -o 'INTERVAL="\$\{INTERVAL:-30\}"'`
- **THEN** вывод содержит три строки (`nuc1`/`nuc2`/`nuc3`) со значением `1`
  в лимите CPU и строку `INTERVAL="${INTERVAL:-30}"`

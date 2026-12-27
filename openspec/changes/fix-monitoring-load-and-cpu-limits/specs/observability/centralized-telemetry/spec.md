## ADDED Requirements

### Requirement: Интервалы сбора и оценки метрик снижены до 60 секунд

VMAgent SHALL собирать метрики с `scrapeInterval: 60s`, VMAlert SHALL оценивать
правила с `evaluationInterval: 60s`, окно `dedup.minScrapeInterval` у
`vmstorage`/`vmselect` SHALL быть `60s`, Grafana datasource Prometheus SHALL
использовать `defaultDatasourceScrapeInterval: 60s`, а скрипт
`textfile-collector` SHALL обновлять метрики раз в 60 секунд.

#### Scenario: Интервалы VictoriaMetrics в манифесте и кластере

- **WHEN** выполняют
  `kubectl -n monitoring get vmagent scraper -o jsonpath='{.spec.scrapeInterval}'`
  и
  `kubectl -n monitoring get vmalert ruler -o jsonpath='{.spec.evaluationInterval}'`
- **THEN** каждый вывод — `60s`, а
  `kubectl -n monitoring get vmcluster metrics -o jsonpath='{.spec.vmstorage.extraArgs.dedup\.minScrapeInterval}{"\n"}{.spec.vmselect.extraArgs.dedup\.minScrapeInterval}{"\n"}'`
  печатает две строки `60s` (для `vmstorage` и `vmselect`)

#### Scenario: Интервалы Grafana и textfile-коллектора

- **WHEN** выполняют
  `rg -n 'defaultDatasourceScrapeInterval: 60s' k8s/monitoring/kube-prometheus-stack-values.yaml`
  и
  `kubectl -n monitoring get cm node-exporter-textfile-scripts -o jsonpath='{.data.collect\.sh}' | rg -o 'INTERVAL="\$\{INTERVAL:-60\}"'`
- **THEN** вывод содержит найденную строку `defaultDatasourceScrapeInterval: 60s`
  и `INTERVAL="${INTERVAL:-60}"`, а
  `kubectl -n monitoring get cm monitoring-kube-prometheus-grafana-datasource -o jsonpath='{.data.datasource\.yaml}' | rg -c 'timeInterval: 60s'`
  печатает `1` (в datasource Prometheus нет `timeInterval: 30s`)

### Requirement: CPU-лимиты vmselect и vmalert исключают очередь запросов и деградацию правил

`vmselect` SHALL иметь CPU `requests 200m`/`limits 2000m` (2 CPU →
`GOMAXPROCS=2`, дефолтный `-search.maxConcurrentRequests=4`), а `vmalert` —
CPU `requests 100m`/`limits 1000m`, чтобы после снижения частоты опросов в
логах `vmalert` не было ошибок `429` от `vmselect` при штатной оценке правил.

#### Scenario: Ресурсы vmselect и vmalert применены

- **WHEN** выполняют
  `kubectl -n monitoring get pod -l app.kubernetes.io/name=vmselect -o jsonpath='{range .items[*]}{.metadata.name}={.spec.containers[0].resources.requests.cpu}/{.spec.containers[0].resources.limits.cpu}{"\n"}{end}'`
  и то же для `app.kubernetes.io/name=vmalert`
- **THEN** для обоих подов `vmselect-metrics-*` выводится `=200m/2`, для
  обоих подов `vmalert-ruler-*` — `=100m/1`, все поды `Running`

#### Scenario: В логах vmalert нет 429 от vmselect

- **WHEN** через 15 минут после применения выполняют
  `kubectl -n monitoring logs -l app.kubernetes.io/name=vmalert --since=15m | rg -c 'unexpected response code 429'`
- **THEN** вывод `0` (или пустой, если `rg` не нашёл совпадений; код возврата
  не является ошибкой проверки)

### Requirement: CPU-лимит textfile-collector исключает постоянный throttling

Сайдкар `textfile-collector` пода node-exporter SHALL иметь
`limits.cpu: 1000m` (при `requests.cpu: 10m`), чтобы однопоточный всплеск
busybox-скрипта раз в 60 с укладывался в CFS-квоту и алерт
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

#### Scenario: Лимит CPU textfile-collector в кластере

- **WHEN** выполняют
  `kubectl -n monitoring get pod -l app.kubernetes.io/name=prometheus-node-exporter -o jsonpath='{range .items[*]}{.metadata.name}={.spec.containers[?(@.name=="textfile-collector")].resources.limits.cpu}{"\n"}{end}'`
- **THEN** вывод содержит три строки (`nuc1`/`nuc2`/`nuc3`) со значением `1`
  в лимите CPU

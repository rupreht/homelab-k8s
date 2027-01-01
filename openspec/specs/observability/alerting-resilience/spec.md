# observability/alerting-resilience Specification

## Purpose

Отказоустойчивость контура алертов: сбор и хранение метрик, оценка правил и
доступность алертов в Alertmanager сохраняются при потере любой одной ноды
кластера.

## Requirements

### Requirement: Хранилище метрик переживает потерю одной ноды

VMCluster SHALL иметь два экземпляра `vmstorage` на `nuc1` и `nuc2` (без
размещения на `nuc3`) с `replicationFactor: 2`, а также не менее двух реплик
`vminsert` и `vmselect` на разных нодах, чтобы потеря любой одной ноды не
приводила к потере данных и остановке приёма или чтения метрик.

#### Scenario: Компоненты VMCluster распределены по нодам

- **WHEN** выполняют `kubectl -n monitoring get pods -l app.kubernetes.io/name=vmstorage -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`, `kubectl -n monitoring get pods -l app.kubernetes.io/name=vminsert -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase` и `kubectl -n monitoring get pods -l app.kubernetes.io/name=vmselect -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
- **THEN** два пода `vmstorage` в статусе `Running` на `nuc1` и `nuc2`, по два пода `vminsert` и `vmselect` в статусе `Running` на разных нодах

#### Scenario: Репликация метрик настроена

- **WHEN** выполняют `kubectl -n monitoring get vmcluster metrics -o jsonpath='{.spec.replicationFactor}'`
- **THEN** вывод `2`, а в аргументах `vminsert`/`vmstorage`/`vmselect` присутствует `-replicationFactor=2` (`kubectl -n monitoring get pod -l app.kubernetes.io/name=vmstorage -o jsonpath='{.items[0].spec.containers[0].args}' | rg -o -- '-replicationFactor=2'`)

#### Scenario: Метрики доступны при недоступности одной ноды

- **WHEN** одна нода выведена из строя (остальные в строю), выполняют `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481` и `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.status'`
- **THEN** ответ `success`, а `.data.result` непустой

### Requirement: Сбор метрик переживает потерю одной ноды

VMAgent SHALL иметь не менее двух реплик на разных нодах и собирать метрики
кластера и приложений по `ServiceMonitor`/`PodMonitor` (через конвертацию в
`VMServiceScrape`/`VMPodScrape`) с записью в VMCluster, чтобы при недоступности
любой одной ноды сбор метрик продолжался.

#### Scenario: Реплики VMAgent работают на разных нодах

- **WHEN** выполняют `kubectl -n monitoring get pods -l app.kubernetes.io/name=vmagent -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
- **THEN** вывод содержит не менее двух подов в статусе `Running`, и их значения `NODE` различаются

#### Scenario: ServiceMonitor и PodMonitor конвертируются и собираются

- **WHEN** выполняют `kubectl get prometheusrules,servicemonitors -A --no-headers | wc -l` и `kubectl get vmrules,vmservicescrapes -A --no-headers | wc -l`, затем `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481` и `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.data.result[].metric.job' | sort -u`
- **THEN** количество сконвертированных объектов не меньше исходных, а в списке `job` есть `node-exporter`, `kube-state-metrics` и `otel-gateway`

#### Scenario: Сбор продолжается при недоступности одной ноды

- **WHEN** одна нода выведена из строя (остальные в строю) и повторно запрашивают `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.status'`
- **THEN** под VMAgent на оставшейся ноде в статусе `Running`, запрос возвращает `success`, а метрики `up` для целей на живых нодах остаются в `.data.result`

### Requirement: Все реплики Alertmanager получают все алерты

VMAlert SHALL доставлять каждый алерт в каждую реплику Alertmanager (список
notifier'ов перечисляет все реплики по стабильным DNS-именам подов, а не
ClusterIP Service), чтобы набор активных алертов в `/api/v2/alerts` на всех
репликах совпадал.

#### Scenario: Реплики Alertmanager видят одинаковый набор алертов

- **WHEN** выполняют `kubectl -n monitoring port-forward
  pod/alertmanager-monitoring-kube-prometheus-alertmanager-0 9093:9093` и то же
  для pod `...-1` (на разных локальных портах), затем запрашивают
  `curl -s localhost:<port>/api/v2/alerts | jq -r '.[] | [.labels.alertname, (.labels.namespace // "")] | @tsv' | sort`
  на каждой реплике
- **THEN** оба вывода совпадают, а `alertmanager_alerts{state="active"}` на
  каждой реплике больше `0` при наличии firing-алертов

#### Scenario: VMAlert перечисляет все реплики Alertmanager в notifier'ах

- **WHEN** выполняют
  `kubectl -n monitoring get pod -l app.kubernetes.io/name=vmalert -o jsonpath='{.items[*].spec.containers[0].args}' | tr ' ' '\n' | rg -c -- '-notifier.url=.*alertmanager-monitoring-kube-prometheus-alertmanager-[01]\\.alertmanager-operated:9093'`
  и `kubectl -n monitoring get vmalert ruler -o jsonpath='{.spec.notifiers[*].url}'`
- **THEN** в аргументах подов vmalert присутствуют оба per-pod URL (2 на
  каждый под) и нет `-notifier.url=http://monitoring-kube-prometheus-alertmanager.monitoring.svc:9093`
  (ClusterIP), а `spec.notifiers` содержит два URL реплик

#### Scenario: Тестовый алерт виден на обеих репликах и доставлен однократно

- **WHEN** применяют тестовое правило из README (алерт с `expr: vector(1)`),
  ждут появления алерта в `/api/v2/alerts` обеих реплик Alertmanager и на
  каждой реплике выполняют
  `curl -s localhost:<port>/api/v2/alerts | jq '[.[] | select(.labels.alertname=="<имя теста>")] | length'`
- **THEN** алерт присутствует и на pod-0, и на pod-1, а результат `1` на каждой
  реплике (без дублей записей)

### Requirement: Оценка правил и алерты переживают потерю одной ноды

VMAlert SHALL иметь не менее двух реплик на разных нодах и оценивать правила из
`PrometheusRule` (через конвертацию в `VMRule`), Alertmanager — не менее двух
реплик на разных нодах с независимыми томами и gossip-кластером; при потере
любой одной ноды алерты продолжают поступать в Alertmanager и отображаться в
его UI/API, а дубли от реплик VMAlert MUST NOT создавать повторяющихся
записей в `/api/v2/alerts`.

#### Scenario: Реплики VMAlert и Alertmanager на разных нодах

- **WHEN** выполняют `kubectl -n monitoring get pods -l app.kubernetes.io/name=vmalert -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`, то же для `-l app.kubernetes.io/name=alertmanager`, и `kubectl -n monitoring get pvc --no-headers | rg alertmanager | rg -c ' Bound '`
- **THEN** не менее двух подов `vmalert` и двух подов `alertmanager` в статусе `Running` на разных значениях `NODE`, и не менее двух PVC Alertmanager в статусе `Bound`

#### Scenario: Экземпляры Alertmanager объединены в кластер

- **WHEN** выполняют `kubectl -n monitoring port-forward pod/<под alertmanager> 9093:9093` и `curl -s localhost:9093/api/v2/status | jq -r '.cluster.status, (.cluster.peers | length)'`
- **THEN** первая строка `settled`, вторая — не менее `1`

#### Scenario: Правила загружены VMAlert и оцениваются при недоступности одной ноды

- **WHEN** одна нода выведена из строя (остальные в строю), выполняют `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080` и `curl -s localhost:8080/api/v1/rules | jq -r '.status, (.data.groups | length)'`
- **THEN** ответ `success`, число групп больше `0`, а под VMAlert на живой ноде в статусе `Running`

#### Scenario: Алерт виден в Alertmanager при недоступности одной ноды

- **WHEN** одна нода с экземпляром Alertmanager выведена из строя (остальные в строю), применяют тестовое правило из README и выполняют `kubectl -n monitoring port-forward pod/<под alertmanager на живой ноде> 9093:9093` и `curl -s localhost:9093/api/v2/alerts | jq -r '.[].labels.alertname'`
- **THEN** в выводе есть `alertname` тестового правила (алерт дошёл до живого экземпляра Alertmanager), а метрика `alertmanager_alerts{state="active"}` на этом поде больше `0`

#### Scenario: Дубль от двух реплик VMAlert виден в Alertmanager один раз

- **WHEN** применяют тестовое правило с `expr: vector(1)` (алерт видят обе реплики VMAlert), ждут его появления и на каждой реплике Alertmanager выполняют `curl -s localhost:<port>/api/v2/alerts | jq '[.[] | select(.labels.alertname=="<имя теста>")] | length'`
- **THEN** на обеих репликах результат `1` (одна запись алерта, без дублей от реплик VMAlert)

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

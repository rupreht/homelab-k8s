# Spec Delta

## MODIFIED Requirements

### Requirement: Централизованный сбор метрик в VictoriaMetrics

Метрики кластера и приложений SHALL храниться в VictoriaMetrics (`VMCluster`) в
namespace `monitoring` с ограниченным retention (не менее 15 дней): метрики
Kubernetes и компонентов собираются `VMAgent` по `ServiceMonitor`/`PodMonitor`
(конвертируются в `VMServiceScrape`/`VMPodScrape`), а метрики приложений
принимаются по OTLP через OpenTelemetry Collector и записываются в `vminsert`
через `remote_write`.

#### Scenario: Метрики кластера собраны

- **WHEN** выполняют `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481`, затем `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.status'` и `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.data.result[].metric.job' | sort -u`, а также `kubectl -n monitoring get pods -l app.kubernetes.io/name=vmstorage -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
- **THEN** ответ `status: success`, в списке задач есть `node-exporter`, `kube-state-metrics` и `otel-gateway`, а два пода `vmstorage` в статусе `Running` на `nuc1` и `nuc2` (без `nuc3`)

#### Scenario: OTLP-метрика приложения доходит до VictoriaMetrics

- **WHEN** приложение или тестовый job из README отправляет метрику на OTLP-эндпоинт Collector'а `otel-gateway.monitoring.svc:4318` и выполняют `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=<имя_метрики>'`
- **THEN** запрос возвращает непустой результат `status: success` в течение 60 с

#### Scenario: Метрики переживают перезапуск пода

- **WHEN** удаляют под хранилища (`kubectl -n monitoring delete pod vmstorage-metrics-0`) и дожидаются готовности нового (`kubectl -n monitoring wait --for=condition=Ready pod/vmstorage-metrics-0 --timeout=120s`)
- **THEN** ранее записанная метрика по-прежнему доступна через `vmselect`, а PVC `vmstorage` остаётся в статусе `Bound`

#### Scenario: Prometheus выведен из эксплуатации

- **WHEN** выполняют `kubectl -n monitoring get pods -l app.kubernetes.io/name=prometheus --no-headers | wc -l` и `kubectl get crd prometheusrules.monitoring.coreos.com`
- **THEN** подов Prometheus `0`, а CRD `prometheusrules.monitoring.coreos.com` и `servicemonitors.monitoring.coreos.com` сохранены

### Requirement: Tempo 3.x из стабильного чарта grafana-community

Релиз `tempo` в namespace `monitoring` SHALL быть установлен из стабильного
чарта `grafana-community/tempo` 3.2.2 (app 3.1.2) с образом
`grafana/tempo:3.1.2` по дайджесту, локальным PVC 10Gi на `nuc2` и retention
168h (в `backend_worker` и `backend_scheduler`); удалённые в Tempo 3.0
параметры (`memBallastSizeMbs`, `compactor`, `ingester`) MUST NOT
использоваться.

#### Scenario: Релиз Tempo обновлён до Tempo 3.1.2

- **WHEN** выполняют `helm -n monitoring list | rg tempo` и `kubectl -n monitoring get sts tempo -o jsonpath='{.spec.template.spec.containers[0].image}'`
- **THEN** в выводе `helm list` чарт `tempo-3.2.2` со статусом `deployed` и app версией `3.1.2`, а образ контейнера — `docker.io/grafana/tempo:3.1.2`

#### Scenario: Tempo готов и читает штатные эндпоинты

- **WHEN** выполняют `kubectl -n monitoring get pod tempo-0 -o jsonpath='{.status.phase}'`, затем `kubectl -n monitoring port-forward svc/tempo 3200:3200` и `curl -s localhost:3200/ready`
- **THEN** под в статусе `Running` (`1/1`), `/ready` возвращает `ready`, а Service `tempo` — `ClusterIP` с портами `3200` и `4317`

#### Scenario: Tempo размещён на nuc2

- **WHEN** выполняют `kubectl -n monitoring get pod tempo-0 -o jsonpath='{.spec.nodeName}{"\n"}'` и `kubectl -n monitoring get pvc storage-tempo-0 -o jsonpath='{.status.phase}'`
- **THEN** вывод содержит `nuc2`, а PVC `storage-tempo-0` — `Bound`

#### Scenario: Retention 168h применяется и воркером, и планировщиком

- **WHEN** выполняют `kubectl -n monitoring get cm tempo -o jsonpath='{.data.tempo\.yaml}' | rg -n 'block_retention'` и `helm -n monitoring get values tempo | rg -n 'memBallastSizeMbs'`
- **THEN** в конфигурации две строки `block_retention: 168h` (в `backend_worker` и `backend_scheduler`), а `memBallastSizeMbs` в values релиза отсутствует

#### Scenario: История трейсов сохраняется после обновления

- **WHEN** до обновления фиксируют существующий `trace_id` (или проверяют блоки в `/var/tempo/traces/single-tenant`) и после обновления выполняют `kubectl -n monitoring exec tempo-0 -- ls /var/tempo/traces/single-tenant` и запрос `curl -s -o /dev/null -w '%{http_code}' localhost:3200/api/traces/<trace_id>`
- **THEN** PVC `storage-tempo-0` остаётся `Bound` и смонтирован в под, каталог блоков на месте, а API возвращает `200` (или для старых блоков — успешный поиск по TraceQL/тегам), новые трейсы через `otel-gateway` (OTLP :4317) доходят до Tempo

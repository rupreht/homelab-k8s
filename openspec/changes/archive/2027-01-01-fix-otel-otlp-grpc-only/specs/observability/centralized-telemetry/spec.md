# Spec Delta

## ADDED Requirements

### Requirement: Единый OTLP-эндпоинт приёма — только gRPC

OpenTelemetry Collector `otel-gateway` в namespace `monitoring` SHALL принимать
OTLP (метрики, логи, трейсы) только по gRPC на порту `4317`; протокол OTLP
HTTP (`4318`) MUST NOT быть включён в `receivers.otlp.protocols` и MUST NOT
публиковаться в Service `otel-gateway`.

#### Scenario: Приёмник OTLP настроен только на gRPC

- **WHEN** выполняют
  `kubectl -n monitoring get opentelemetrycollector otel-gateway -o jsonpath='{.spec.config.receivers.otlp.protocols}'`
- **THEN** в выводе есть только `grpc` (`0.0.0.0:4317`), ключа `http` нет

#### Scenario: Service публикует только gRPC и метрики

- **WHEN** выполняют
  `kubectl -n monitoring get svc otel-gateway -o jsonpath='{range .spec.ports[*]}{.name}:{.port} {end}'`
- **THEN** вывод — `otlp-grpc:4317 metrics:8888` (порта `4318` нет), тип
  Service — `ClusterIP`

## MODIFIED Requirements

### Requirement: Централизованный приём трейсов

Сервисы SHALL иметь возможность отправлять OTLP-трейсы на внутренний эндпоинт
OpenTelemetry Collector (`otel-gateway.monitoring.svc:4317`, OTLP gRPC);
трейсы сохраняются в Tempo не менее 7 дней и доступны для просмотра в Grafana.

#### Scenario: Тестовый трейс найден в Tempo
- **WHEN** тестовый job из README отправляет трейс через OTLP gRPC-эндпоинт
  Collector'а (`otel-gateway.monitoring.svc:4317`) и известен его `trace_id`
- **THEN** `curl -s -o /dev/null -w '%{http_code}' localhost:3200/api/traces/<trace_id>` возвращает `200`, а API Tempo отдаёт спаны этого трейса

#### Scenario: OTLP-эндпоинт доступен только внутри кластера
- **WHEN** проверяют тип Service приёмника OTLP в namespace `monitoring` (`kubectl -n monitoring get svc otel-gateway`)
- **THEN** тип `ClusterIP`, порт `4317` опубликован только внутри кластера, а
  порта `4318` (OTLP HTTP) в Service нет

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

- **WHEN** приложение или тестовый job из README отправляет метрику по OTLP
  gRPC на эндпоинт Collector'а `otel-gateway.monitoring.svc:4317` и выполняют
  `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=<имя_метрики>'`
- **THEN** запрос возвращает непустой результат `status: success` в течение 60 с

#### Scenario: Метрики переживают перезапуск пода

- **WHEN** удаляют под хранилища (`kubectl -n monitoring delete pod vmstorage-metrics-0`) и дожидаются готовности нового (`kubectl -n monitoring wait --for=condition=Ready pod/vmstorage-metrics-0 --timeout=120s`)
- **THEN** ранее записанная метрика по-прежнему доступна через `vmselect`, а PVC `vmstorage` остаётся в статусе `Bound`

#### Scenario: Prometheus выведен из эксплуатации

- **WHEN** выполняют `kubectl -n monitoring get pods -l app.kubernetes.io/name=prometheus --no-headers | wc -l` и `kubectl get crd prometheusrules.monitoring.coreos.com`
- **THEN** подов Prometheus `0`, а CRD `prometheusrules.monitoring.coreos.com` и `servicemonitors.monitoring.coreos.com` сохранены
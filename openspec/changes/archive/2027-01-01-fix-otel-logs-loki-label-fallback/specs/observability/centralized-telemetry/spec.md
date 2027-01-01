# Spec Delta

## ADDED Requirements

### Requirement: OTLP-логи приложений доставляются в Loki с меткой потока

Логи, присланные приложением по OTLP gRPC напрямую в `otel-gateway` без
resource-атрибутов `namespace`/`pod`/`container`/`node`, SHALL сохраняться в
Loki в потоке с меткой `namespace="otlp-direct"`, а не отбрасываться. Логи
`otel-agent` SHALL сохранять реальные метки `namespace`, `pod`, `container`,
`node` без подмены на `otlp-direct`.

#### Scenario: Лог приложения без меток namespace/pod/container/node принят Loki

- **WHEN** отправитель через gRPC `otel-gateway.monitoring.svc:4317`
  (`opentelemetry/proto/collector/logs/v1/logs_service.proto`, `Export`) шлёт
  запись лога с resource-атрибутом `service.name="bot-max"` и без
  `namespace`/`pod`/`container`/`node`, затем в течение 60 с выполняют
  `curl -sG 'http://localhost:3100/loki/api/v1/query_range' --data-urlencode
  'query={namespace="otlp-direct"}' --data-urlencode 'limit=5'`
  (порт-форвард `svc/loki 3100:3100`)
- **THEN** ответ `status: success` содержит записи лога, а
  `kubectl -n monitoring logs deploy/otel-gateway-collector --since=10m` не
  содержит `at least one label pair is required per stream` и
  `dropped_items` от `otlp_http/loki`

#### Scenario: Логи подов от otel-agent сохраняют реальные метки

- **WHEN** выполняют
  `curl -sG 'http://localhost:3100/loki/api/v1/query_range' --data-urlencode
  'query={namespace="monitoring",container="vmstorage"}' --data-urlencode
  'limit=1'` (порт-форвард `svc/loki 3100:3100`)
- **THEN** ответ `status: success` содержит записи с метками `namespace`,
  `pod`, `container`, `node`, а `curl -s
  'http://localhost:3100/loki/api/v1/series' --data-urlencode
  'match[]={namespace="otlp-direct"}' --data-urlencode
  'start=1'` не содержит серий от `monitoring`-подов (значение метки — только
  `otlp-direct` при отсутствии `namespace` у отправителя)
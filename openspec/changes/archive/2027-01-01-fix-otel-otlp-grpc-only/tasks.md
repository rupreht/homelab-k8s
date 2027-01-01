# Tasks

## 1. Планирование

- [x] 1.1 Создать артефакты change (`proposal.md`, `design.md`,
  `specs/observability/centralized-telemetry/spec.md`, `tasks.md`); проверка:
  `openspec validate fix-otel-otlp-grpc-only --strict` → valid.
  **Выполнено**: `Change 'fix-otel-otlp-grpc-only' is valid`.

## 2. OTLP-приёмник только gRPC

- [x] 2.1 В `k8s/monitoring/otel-collectors.yaml` у `otel-gateway` в
  `spec.config.receivers.otlp.protocols` оставить только `grpc`
  (`0.0.0.0:4317`), блок `http` удалить; обновить комментарии (контракт — OTLP
  gRPC `4317`). Проверка: `rg -n '4318' k8s/monitoring/otel-collectors.yaml`
  → пусто. **Выполнено**: блок `http` удалён, `4318` остался только в
  комментарии о причине изменения. [US1]
- [x] 2.2 Из Service `otel-gateway` удалить порт `otlp-http` (`4318`); остаются
  `otlp-grpc:4317` и `metrics:8888`. Проверка:
  `kubectl -n monitoring get svc otel-gateway -o jsonpath='{range .spec.ports[*]}{.name}:{.port} {end}'`
  → `otlp-grpc:4317 metrics:8888` после применения. **Выполнено**: вывод —
  `otlp-grpc:4317 metrics:8888`. [US1]
- [x] 2.3 Применить: `kubectl apply -f k8s/monitoring/otel-collectors.yaml`;
  дождаться готовности: `kubectl -n monitoring rollout status
  deploy/otel-gateway-collector --timeout=120s`; проверить, что живой CR не
  содержит `http`:
  `kubectl -n monitoring get opentelemetrycollector otel-gateway -o jsonpath='{.spec.config.receivers.otlp.protocols}'`
  → только `grpc`, порт `4318` в Service отсутствует, поды `otel-agent-collector`
  `3/3 Running`. **Выполнено** (01.01.2027): `otel-gateway configured`,
  rollout успешен, живой CR `{"grpc":{"endpoint":"0.0.0.0:4317"}}`, порты
  Service `4317,8888`, все `otel-agent-collector` `Running`. [US1]

## 3. Проверка трёх пайплайнов через gRPC

- [x] 3.1 Метрики → VictoriaMetrics: поднять порт-форварды
  `svc/otel-gateway 4317:4317` и `svc/vmselect-metrics 8481:8481`, отправить
  `ExportMetricsServiceRequest` через `grpcurl -plaintext -import-path
  /tmp/opentelemetry-proto ...` (или тестовый клиент) с метрикой
  `otel_smoke_metric`; проверка:
  `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=otel_smoke_metric'`
  → `status: success`, непустой `result` ≤60 с. **Выполнено**: `grpcurl` на
  `localhost:4317` (`opentelemetry/proto/collector/metrics/v1/metrics_service.proto`)
  → `{"partialSuccess": {}}`; в VM серия `otel_smoke_metric{job="otel-smoke"}` =
  `1.5`; `otelcol_exporter_sent_metric_points{exporter="prometheus_remote_write"}`
  = 1, `otelcol_receiver_accepted_metric_points{receiver="otlp",transport="grpc"}`
  = 1. [US2]
- [x] 3.2 Трейсы → Tempo: отправить тестовый трейс через gRPC `:4317` с
  фиксированным `trace_id`; проверка:
  `curl -s -o /dev/null -w '%{http_code}' localhost:3200/api/traces/<trace_id>`
  (порт-форвард `svc/tempo 3200:3200`) → `200`. **Выполнено**: `TraceService/Export`
  на `:4317` с `traceId` `ASNFZ4mrze8BI0VniavN7w==` (hex `0123…cdef`) →
  `{"partialSuccess": {}}`, Tempo вернул `200`,
  `otelcol_exporter_sent_spans{exporter="otlp_grpc/tempo"}` = 1. [US2]
- [x] 3.3 Логи → Loki (без изменений приложения, через `otel-agent` → gRPC
  `:4317` → Loki `/otlp/v1/logs`): порт-форвард `svc/loki 3100:3100`, запрос
  `curl -sG 'http://localhost:3100/loki/api/v1/query_range' --data-urlencode
  'query={namespace="monitoring"}' --data-urlencode 'limit=1'` → `status: success`
  с записями за последние минуты; в логах gateway ошибок нет.
  **Выполнено**: `sum(count_over_time({namespace="monitoring"}[2m]))` — ненулевой
  вектор (73 записи), `otelcol_receiver_accepted_log_records{receiver="otlp",transport="grpc"}`
  = 122, `otelcol_exporter_sent_log_records{exporter="otlp_http/loki"}` = 122;
  в `kubectl -n monitoring logs deploy/otel-gateway-collector --since=10m`
  ошибок/предупреждений нет. [US1]
- [x] 3.4 OTLP HTTP не обслуживается: `kubectl -n monitoring get svc
  otel-gateway -o jsonpath='{range .spec.ports[*]}{.port}{" "}{end}'` → без
  `4318`; `kubectl -n monitoring port-forward svc/otel-gateway 4318:4318` не
  подключается (порта нет в Service). **Выполнено**:
  `error: Service otel-gateway does not have a service port 4318`; порты
  контейнера `otc-container` — `8888 4317`; Service `otel-gateway` — `4317,8888`,
  операторский `otel-gateway-collector` — `4317`. [US1]

## 4. Документация и доводка

- [x] 4.1 Обновить `k8s/monitoring/README.md`: схема и таблица эндпоинтов
  (OTLP — только gRPC `:4317`, строку `OTLP HTTP 4318` убрать), переменные
  приложения (`OTEL_EXPORTER_OTLP_PROTOCOL=grpc`), список портов Service
  (`4317/TCP,8888/TCP`), smoke-проверки перевести на `grpcurl` `:4317` (метрика
  и трейс), зафиксировать результат проверки. **Выполнено**: `4318` в README
  остался только в пометках «удалён/не публикуется» и в факте проверки; схема,
  таблица, env и smoke-команды — на gRPC `4317` (`grpcurl` +
  `opentelemetry-proto` v1.5.0, `traceId`/`spanId` в base64).
- [x] 4.2 Обновить `docs/plan.md` (упоминания `OTLP 4317/4318` → `OTLP gRPC
  4317`); `docs/versions.md` не менять (версии/пины и исторический журнал
  проверок 19.12.2026 остаются как есть). **Выполнено**: `docs/plan.md`
  строки 286 и 311.
- [x] 4.3 `openspec validate --all --strict` чистый; коммит в ветке
  `fix/otel-otlp-grpc-only`.
- [x] 4.4 Архивировать change после подтверждения оператора/мержа PR
  (обновляет канон `openspec/specs/observability/centralized-telemetry/spec.md`).
  **Выполнено**: оператор подтвердил архивирование 01.01.2027 (PR #80); канон
  обновлён, change перемещён в
  `openspec/changes/archive/2027-01-01-fix-otel-otlp-grpc-only/`.
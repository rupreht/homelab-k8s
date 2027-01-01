# Tasks

## 1. Планирование

- [x] 1.1 Создать артефакты change (`proposal.md`, `design.md`,
  `specs/observability/centralized-telemetry/spec.md`, `tasks.md`); проверка:
  `openspec validate fix-otel-logs-loki-label-fallback --strict` → `valid`.
  **Выполнено**: `Change 'fix-otel-logs-loki-label-fallback' is valid`.

## 2. Основа: fallback-метка в пайплайне logs шлюза

- [x] 2.1 В `k8s/monitoring/otel-collectors.yaml` у `otel-gateway` добавить
  процессор `transform/loki_labels` (`error_mode: ignore`, `context: resource`,
  `set(attributes["namespace"], "otlp-direct") where attributes["namespace"] ==
  nil or attributes["namespace"] == ""`) и включить его в
  `service.pipelines.logs.processors` после `resource` и до `batch`; обновить
  комментарий о контракте меток. Проверка:
  `rg -c 'transform/loki_labels' k8s/monitoring/otel-collectors.yaml` → `2`
  (определение и ссылка в пайплайне), `rg -n 'otlp-direct'
  k8s/monitoring/otel-collectors.yaml` → непусто. [US1]
  **Выполнено**: `2`; `otlp-direct` — в комментарии и statement. [US1]
- [x] 2.2 Применить: `kubectl apply -f k8s/monitoring/otel-collectors.yaml`;
  дождаться `kubectl -n monitoring rollout status
  deploy/otel-gateway-collector --timeout=120s`. Проверка:
  `kubectl -n monitoring get opentelemetrycollector otel-gateway -o
  jsonpath='{.spec.config.service.pipelines.logs.processors}'` → содержит
  `transform/loki_labels` между `resource` и `batch`; под
  `otel-gateway-collector` — `1/1 Running`, `otel-agent-collector` — `3/3
  Running`. [US1]
  **Выполнено** (01.01.2027): `otel-gateway configured`, rollout успешен,
  живой CR — `["memory_limiter","resource","transform/loki_labels","batch"]`,
  `otel-gateway-collector` `1/1 Running`, `otel-agent-collector` `3/3
  Running`. [US1]

## 3. Сценарии

- [x] 3.1 (P1) [US1] Прямой OTLP-лог без `namespace` доходит до Loki:
  порт-форвард `svc/otel-gateway 4317:4317`, отправить
  `LogsService/Export` (`grpcurl -plaintext -import-path /tmp/opentelemetry-proto
  -proto opentelemetry/proto/collector/logs/v1/logs_service.proto`, resource
  `service.name="bot-max"`, без `namespace`/`pod`/`container`/`node`);
  порт-форвард `svc/loki 3100:3100`, запрос
  `curl -sG 'http://localhost:3100/loki/api/v1/query_range' --data-urlencode
  'query={namespace="otlp-direct"}' --data-urlencode 'limit=5'`. Ожидаемо:
  `grpcurl` → `{"partialSuccess": {}}`, Loki → `status: success` с записями
  тестового лога. [US1]
  **Выполнено**: `LogsService/Export` с `service.name=
  otel-logs-loki-fallback-smoke` → `{"partialSuccess": {}}`; Loki — `status:
  success`, stream `namespace="otlp-direct"`, `service_name=
  otel-logs-loki-fallback-smoke`, строка найдена. [US1]
- [x] 3.2 (P2) [US1] Поток прямых логов приложений больше не дропается:
  `kubectl -n monitoring logs deploy/otel-gateway-collector --since=10m | rg
  'at least one label pair is required per stream'` → пусто, а
  `curl -sG 'http://localhost:3100/loki/api/v1/query_range' --data-urlencode
  'query=sum(count_over_time({namespace="otlp-direct"}[10m]))'` →
  `status: success` и ненулевое значение (логи `bot-max`/`bot-telegram`/
  `mail-relay`). [US1]
  **Выполнено**: `rg` — 0 совпадений (и `dropped_items` — 0 за 15 минут);
  `sum(count_over_time({namespace="otlp-direct"}[10m]))` = `24` (логи
  `service_name="api"` из `dev-raspisatr`). [US1]
- [x] 3.3 (P3) [US2] Логи `otel-agent` сохраняют реальные метки: порт-форвард
  `svc/loki 3100:3100`, запрос
  `curl -sG 'http://localhost:3100/loki/api/v1/query_range' --data-urlencode
  'query={namespace="monitoring",container="vmstorage"}' --data-urlencode
  'limit=1'` → `status: success` с метками `namespace`, `pod`, `container`,
  `node`; `curl -sG 'http://localhost:3100/loki/api/v1/series' --data-urlencode
  'match[]={namespace="otlp-direct"}' --data-urlencode 'start=1'` не содержит
  серий с меткой `container` (fallback не подменяет метки подов). [US2]
  **Выполнено**: `{namespace="monitoring"}` — `status: success`, stream
  содержит `namespace=loki`/`pod=loki-0`/`container=loki`/`node=nuc2`
  (`vmstorage` в этот момент не пишет — 0 строк, метки проверены на
  `loki-0`), за 10 минут 3728 записей; `series {namespace="otlp-direct"}` —
  ровно 1 серия `{'namespace': 'otlp-direct'}` без `container`/`pod`. [US2]

## 4. Доводка

- [x] 4.1 Обновить `k8s/monitoring/README.md`: в описании меток логов
  зафиксировать `namespace="otlp-direct"` для OTLP-логов, присланных
  приложениями напрямую в gateway (без `namespace`/`pod`/`container`/`node`),
  и добавить проверку из 3.1/3.3 с фактическим выводом. Проверка:
  `rg -n 'otlp-direct' k8s/monitoring/README.md` → непусто.
  **Выполнено**: абзац про прямой OTLP + пример `{namespace="otlp-direct"} |
  service_name="api"`, smoke-блок для `LogsService/Export` и вывод 01.01.2027,
  строка таблицы «OTLP-маппинг логов».
- [x] 4.2 Обновить `docs/plan.md` (раздел наблюдаемости: логи приложений через
  OTLP gateway попадают в Loki с меткой `namespace="otlp-direct"`); проверить,
  что `docs/versions.md` не требует изменений (версии/пины не менялись).
  Проверка: `git diff --stat docs/` → только `docs/plan.md`; `docs/versions.md`
  без изменений.
  **Выполнено**: `docs/plan.md` — строка «Наблюдаемость (Observability)»;
  `docs/versions.md` не изменялся.
- [x] 4.3 Идемпотентность: повторно `kubectl apply -f
  k8s/monitoring/otel-collectors.yaml`. Ожидаемо: `opentelemetrycollector
  otel-gateway configured`/без изменений, перекат не дольше 120 с, под
  `1/1 Running`, ошибок `otlp_http/loki` в логах gateway нет.
  **Выполнено**: повторный `kubectl apply` — все объекты `unchanged`
  (включая `otel-gateway`), под не перезапускался (`1/1 Running`), ошибок
  `otlp_http/loki` нет.
- [x] 4.4 Откат по design.md: применить прежний конфиг gateway перекатом
  (или `git revert` + `kubectl apply -f k8s/monitoring/otel-collectors.yaml`),
  убедиться, что OTLP gRPC `:4317` и пайплайны метрик/трейсов живы, затем
  вернуть изменённый конфиг; зафиксировать результат отката в tasks.md (или
  явно отметить «не проверен» с причиной).
  **Выполнено**: применён прежний манифест (`git show HEAD:...` →
  `/tmp/otel-collectors-old.yaml`) — rollout успешен, живой CR
  `["memory_limiter","resource","batch"]`, Service `otel-gateway` —
  `otlp-grpc:4317 metrics:8888`; затем применён новый манифест — rollout
  успешен, `transform/loki_labels` на месте, прямой OTLP-лог снова в
  `{namespace="otlp-direct"}`, ошибок/dropped нет. Записи
  `namespace="otlp-direct"` в Loki сохраняют ретенцию 168h (проверено).
- [x] 4.5 `openspec validate --all --strict` → чистый; коммит в ветке
  `fix/otel-logs-loki-label-fallback`. **Выполнено**: 23 passed, 0 failed;
  коммит — см. `git log` ветки.
- [x] 4.6 После подтверждения оператора/мержа PR — архивировать change
  (`openspec archive fix-otel-logs-loki-label-fallback`), канон
  `openspec/specs/observability/centralized-telemetry/spec.md` обновлён,
  change перемещён в `openspec/changes/archive/`.
  **Выполнено** (01.01.2027): оператор подтвердил архивирование; канон
  обновлён (+1 требование), change в
  `openspec/changes/archive/2027-01-01-fix-otel-logs-loki-label-fallback/`.

## Workflow follow-up

- Открыть PR из ветки `fix/otel-logs-loki-label-fallback` в `main` для ревью.
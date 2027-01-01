# Proposal

## Why

У приёмника OTLP `otel-gateway` (`k8s/monitoring/otel-collectors.yaml`) включены
оба протокола: gRPC `4317` и HTTP `4318`. HTTP-приём в лаборатории не
используется (ни одно приложение и ни один тестовый job в кластере на `4318` не
отправляют), но требует второго порта в `receivers.otlp.protocols`, в Service
`otel-gateway` и в контракте (spec/README), расширяя поверхность приёма и
документацию. Контракт приёма нужно свести к одному протоколу — OTLP gRPC.

Экспортёры при этом менять не нужно: `otel-gateway` уже пишет метрики в
VictoriaMetrics (`prometheus_remote_write` → `vminsert-metrics:8480`), логи в
Loki (`otlp_http/loki` → `loki:3100/otlp`) и трейсы в Tempo
(`otlp_grpc/tempo` → `tempo:4317`), а `otel-agent` собирает логи подов через
`file_log` и отправляет их в gateway по gRPC `:4317`.

## What Changes

- `k8s/monitoring/otel-collectors.yaml`: у `otel-gateway` в
  `receivers.otlp.protocols` оставить только `grpc` (`0.0.0.0:4317`), блок
  `http` (`0.0.0.0:4318`) удалить; из Service `otel-gateway` удалить порт
  `otlp-http` (`4318`); обновить комментарии (контракт — только gRPC).
- Документация `k8s/monitoring/README.md`: схема, таблица эндпоинтов,
  переменные окружения приложения (`OTEL_EXPORTER_OTLP_PROTOCOL=grpc`,
  endpoint `:4317`), smoke-проверки через `grpcurl` на `:4317`, список портов
  Service (`4317/TCP,8888/TCP`).
- `docs/plan.md`: в описании наблюдаемости `OTLP 4317/4318` → `OTLP gRPC 4317`.
- Спецификация `observability/centralized-telemetry`: требование к единому
  OTLP gRPC-эндпоинту; сценарии метрик и трейсов переведены с `:4318` на
  `:4317` (delta spec в change, канон обновляется при архивировании).

## Capabilities

### New Capabilities

<!-- нет -->

### Modified Capabilities

- `observability/centralized-telemetry`: приём OTLP — только gRPC `4317`,
  порт `4318` не публикуется; сценарии отправки метрик/трейсов используют gRPC.

## Impact

- затрагиваемые пути репозитория: `k8s/monitoring/otel-collectors.yaml`,
  `k8s/monitoring/README.md`, `docs/plan.md`, delta spec в
  `openspec/changes/fix-otel-otlp-grpc-only/`.
- внешние эффекты: `kubectl apply -f k8s/monitoring/otel-collectors.yaml`
  перекатывает Deployment `otel-gateway-collector` (1 реплика, короткий разрыв
  приёма OTLP ~10–20 с; `otel-agent` буферизует и повторяет отправку по gRPC,
  логи не теряются) и обновляет Service `otel-gateway`; новые образы/чарты/пины
  не нужны.
- доступ: закрывается OTLP HTTP-приём `otel-gateway.monitoring.svc:4318`
  (порт удаляется из Service и из конфига коллектора). Потребителей `4318` в
  кластере нет (проверено по env/ConfigMap подов); OTLP gRPC `:4317` и метрики
  коллектора `:8888` остаются без изменений; наружу порты не публиковались.

## Вне области

- Экспортёры `otel-gateway` (Loki/Tempo/VictoriaMetrics) и пайплайны — уже
  настроены и не меняются; `otlp_http/loki` — это экспортёр в Loki, а не
  приёмник, ограничение «только gRPC» относится к `receivers.otlp`.
- `otel-agent` (`file_log` → `otlp_grpc/gateway`) — без изменений.
- Публикация OTLP наружу кластера, TLS/mTLS для OTLP.
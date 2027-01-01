# Tasks

## 1. Планирование

- [x] 1.1 Создать артефакты change (`proposal.md`, `design.md`,
  `specs/observability/centralized-telemetry/spec.md`, `tasks.md`); проверка:
  `openspec validate otel-gateway-ingress-policy --strict` → valid.
  **Выполнено**: `Change 'otel-gateway-ingress-policy' is valid`.

## 2. CiliumNetworkPolicy для otel-gateway

- [x] 2.1 Создать `k8s/monitoring/otel-gateway-network-policy.yaml`:
  `CiliumNetworkPolicy` `monitoring/otel-gateway-ingress`, selector
  `app.kubernetes.io/instance: monitoring.otel-gateway`; ingress `4317/TCP` от
  `fromEndpoints: [{}]` и отдельным правилом от `fromEntities: [cluster, host]`;
  ingress `8888/TCP` из namespace `monitoring` и отдельным правилом от `host`;
  egress не ограничивается. Проверка: `kubectl apply --dry-run=server -f
  k8s/monitoring/otel-gateway-network-policy.yaml` → `created (server dry run)`.
  **Выполнено**: первая редакция объединяла `fromEndpoints` и `fromEntities` в
  одном правиле — CNP получил `Valid=False` («combining FromEntities and
  FromEndpoints is not supported yet»); правила разделены (4 ingress-правила).
  [US1]
- [x] 2.2 Применить: `kubectl apply -f k8s/monitoring/otel-gateway-network-policy.yaml`;
  проверка: `Valid`=`True`, поды не перезапускались. **Выполнено**:
  `Valid=True Policy validation succeeded`, под
  `otel-gateway-collector-5bdb64b85b-9jx6n` `1/1 Running`, `RESTARTS=0`. [US1]

## 3. Проверки доступа

- [x] 3.1 Из временного пода в `default` (`busybox:1.38.0`) проверить TCP:
  `:4317` — reachable; `:8888` — blocked/refused. **Выполнено** (01.01.2027):
  из `default` `port 4317: reachable`, `port 8888: blocked/refused`; из
  временного пода в `monitoring` — оба порта reachable. [US1]
- [x] 3.2 OTLP gRPC через port-forward с ноды: `grpcurl` `MetricsService/Export`
  (метрика `otel_smoke_metric`, значение `2.5`) → `{"partialSuccess": {}}`; в VM
  метрика `otel_smoke_metric{job="otel-smoke"}` = `2.5` (query_range),
  `up{job="otel-gateway"}` = `1`; `curl` `/metrics` через port-forward `:8888` →
  `200`. **Выполнено**. [US1]
- [x] 3.3 Логи: `sum(count_over_time({namespace="monitoring"}[5m]))` через Loki
  → `success` (174 записи); `otelcol_receiver_accepted_log_records{receiver="otlp",transport="grpc"}`
  = `otelcol_exporter_sent_log_records{exporter="otlp_http/loki"}` = 8464; в
  логах `deploy/otel-gateway-collector` `error|warn` — 0. **Выполнено**. [US1]

## 4. Документация и доводка

- [x] 4.1 Обновить `k8s/monitoring/README.md` (таблица файлов —
  `otel-gateway-network-policy.yaml`; новый раздел «Сетевая политика
  OTLP-приёмника» с правилами и командами проверки) и `docs/plan.md` (CNP в
  описании observability). **Выполнено**:
  `rg -n 'otel-gateway-ingress' k8s/monitoring/README.md docs/plan.md` находит
  строку таблицы, раздел и запись в `docs/plan.md`.
- [x] 4.2 `openspec validate --all --strict` чистый; коммит в ветке.
- [x] 4.3 Архивировать change после подтверждения оператора/мержа PR.
  **Выполнено**: оператор подтвердил архивирование 01.01.2027 (PR #80);
  delta-спека синхронизирована в
  `openspec/specs/observability/centralized-telemetry/spec.md`, change
  перемещён в `openspec/changes/archive/2027-01-01-otel-gateway-ingress-policy/`.
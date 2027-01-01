# Proposal

## Why

Логи приложений, которые отправляют OTLP напрямую на `otel-gateway`
(`otel-gateway.monitoring.svc:4317`), отклоняются Loki с ответом
`HTTP 400: error at least one label pair is required per stream` и теряются:
`otel-gateway` (`otlp_http/loki`) помечает их как `not retryable` и дропает
(`dropped_items` от 1 до 64 в логах `otel-gateway-collector`). Причина: Loki
индексирует как метки потока только `namespace`/`pod`/`container`/`node`
(`otlp_config.resource_attributes`, `ignore_defaults: true`), а эти атрибуты
проставляет лишь `otel-agent` для логов подов; прямые OTLP-отправители
(`dev-raspisatr`: `bot-max`, `bot-telegram`, `mail-relay`) несут только
`service.name`/`deployment.environment`, поэтому поток получается без меток и
Loki не может его принять.

## What Changes

- `otel-gateway` (пайплайн `logs`): перед отправкой в Loki потоки без метки
  `namespace` получают fallback-метку `namespace="otlp-direct"`, чтобы поток
  был валиден для Loki; логи `otel-agent` (с реальными
  `namespace`/`pod`/`container`/`node`) не затрагиваются.
- Loki, `otel-agent`, экспортёры и приложения **не меняются**: набор индексных
  меток Loki (`namespace`, `pod`, `container`, `node`) остаётся прежним.
- Спецификация `observability/centralized-telemetry`: новое требование о
  доставке в Loki OTLP-логов, отправленных приложениями напрямую в gateway.
- Документация `k8s/monitoring/README.md`: как искать такие логи
  (`{namespace="otlp-direct"}`), контракт fallback-метки.

## Capabilities

### New Capabilities

<!-- нет -->

### Modified Capabilities

- `observability/centralized-telemetry`: добавлено требование о доставке в Loki
  логов, отправленных приложениями по OTLP напрямую в `otel-gateway` (поток
  получает fallback-метку `namespace="otlp-direct"`, ошибок доставки в gateway
  нет).

## Impact

- затрагиваемые пути репозитория: `k8s/monitoring/otel-collectors.yaml`,
  `k8s/monitoring/README.md`, delta spec в
  `openspec/changes/fix-otel-logs-loki-label-fallback/`.
- внешние эффекты: `kubectl apply -f k8s/monitoring/otel-collectors.yaml`
  перекатывает Deployment `otel-gateway-collector` (1 реплика, короткий разрыв
  приёма OTLP ~10–20 с; `otel-agent` буферизует и повторяет отправку по gRPC);
  новые образы/чарты/пины не нужны, порты и Service не меняются.
- данные в Loki: логи прямых OTLP-отправителей начинают сохраняться в потоке с
  меткой `namespace="otlp-direct"` (ранее отбрасывались); ретенция 168h без
  изменений; уже записанные данные не мигрируются.
- доступ и сеть: не затрагиваются (ingress-порты gateway, NetworkPolicy и
  Loki не меняются).

## Вне области

- Изменение набора индексных меток Loki (`loki-values.yaml`,
  `limits_config.otlp_config`) — Loki не трогаем.
- Изменение приложений `dev-raspisatr` (передача `namespace`/`pod` в
  `OTEL_RESOURCE_ATTRIBUTES`) — отдельный репозиторий и отдельная задача.
- Обогащение логов приложений реальным `namespace`/`pod`/`node` через
  `k8sattributes`/`k8s.pod.*` в gateway — требует RBAC и меняет семантику
  меток; в этом change не рассматривается.
- `otel-agent`, экспортёры метрик/трейсов и Tempo — без изменений.
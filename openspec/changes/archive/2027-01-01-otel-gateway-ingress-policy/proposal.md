# Proposal

## Why

Приёмник OTLP `otel-gateway` в `monitoring` не описан сетевой политикой: в
namespace нет ни одного `NetworkPolicy`/`CiliumNetworkPolicy`, поэтому ingress в
gateway технически открыт всем и нигде не зафиксирован. Нужен декларативный
контракт: любой под кластера (в любом namespace) может отправлять OTLP-сигналы
на `otel-gateway.monitoring.svc:4317` (gRPC), а доступ к метрикам коллектора
`:8888` остаётся только для скрейпа `VMAgent`/диагностики; остальные
ingress-порты закрыты.

## What Changes

- Новый файл `k8s/monitoring/otel-gateway-network-policy.yaml`:
  `CiliumNetworkPolicy` `monitoring/otel-gateway-ingress`, выбирающая поды
  `otel-gateway` (`app.kubernetes.io/instance: monitoring.otel-gateway`):
  - ingress `4317/TCP` (OTLP gRPC) — от любого пода кластера
    (`fromEndpoints: [{}]`, отдельным правилом `fromEntities: [cluster, host]`
    — kubelet/port-forward; Cilium не сочетает `fromEndpoints` и `fromEntities`
    в одном правиле);
  - ingress `8888/TCP` (метрики Collector'а) — только из namespace `monitoring`
    (`VMAgent`, ServiceMonitor `otel-gateway`) и `host`;
  - egress не ограничивается.
- `k8s/monitoring/README.md`: строка в таблице файлов и раздел о сетевой
  политике/проверке (доступность `4317` из произвольного namespace, скрейп
  `8888`, закрытость `8888` снаружи `monitoring`).
- Delta spec `observability/centralized-telemetry`: новое требование о сетевом
  доступе к OTLP-приёмнику (канон обновляется при архивировании change).

## Capabilities

### New Capabilities

<!-- нет -->

### Modified Capabilities

- `observability/centralized-telemetry`: требование «Сетевой доступ к
  OTLP-приёмнику с любого пода» — CNP `otel-gateway-ingress`, OTLP gRPC `4317`
  для любого пода, метрики `8888` только из `monitoring`/host.

## Impact

- затрагиваемые пути репозитория: новый
  `k8s/monitoring/otel-gateway-network-policy.yaml`, `k8s/monitoring/README.md`,
  delta spec в `openspec/changes/otel-gateway-ingress-policy/`.
- внешние эффекты: `kubectl apply -f k8s/monitoring/otel-gateway-network-policy.yaml`
  не перезапускает поды; Cilium перестраивает policy map для подов
  `otel-gateway`. Новые образы/чарты/пины не нужны.
- доступ: ingress к `otel-gateway` становится default-deny с явными
  разрешениями. Сохраняется: OTLP gRPC `4317` от любых подов и с ноды
  (`kubectl port-forward`), скрейп метрик `8888` из `monitoring` (VMAgent) и с
  ноды. Закрывается: `8888` из подов вне `monitoring` (сейчас никто, кроме
  VMAgent, не скрейпит; ранее было открыто в силу отсутствия политик) и любые
  прочие ingress-порты gateway. Доступ оператора к Grafana/Alertmanager не
  затрагивается.

## Вне области

- Egress-политики для `otel-gateway` (экспортёры в Loki/Tempo/VictoriaMetrics) —
  не ограничиваются.
- Политики для `otel-agent` (сбор логов с `/var/log/pods` через hostPath) и
  других компонентов `monitoring` — отдельные задачи.
- OTLP HTTP `4318` уже удалён (change `fix-otel-otlp-grpc-only`).
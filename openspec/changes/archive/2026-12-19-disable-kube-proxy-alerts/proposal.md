# Proposal

## Why

В кластере Cilium 1.20.5 с `kubeProxyReplacement=true` — `kube-proxy` не
развёрнут, но kube-prometheus-stack по умолчанию создаёт ServiceMonitor,
правила и дашборд kube-proxy. Правило `KubeProxyDown` всегда находится в
состоянии `firing` и после подключения доставки в Telegram шумит в чат дежурного
ложным алертом, не отражающим реальное состояние сети.

## What Changes

- В values kube-prometheus-stack отключается компонент kube-proxy
  (`kubeProxy.enabled: false`): перестают создаваться PrometheusRule с
  `KubeProxyDown`/`KubeProxyInstanceUnreachable`, ServiceMonitor, Service и
  дашборд kube-proxy; остальные правила, ServiceMonitor'ы и дашборды не
  меняются.
- Обновляются документация компонента и журнал проверок (`docs/versions.md`).

## Capabilities

### New Capabilities

<!-- нет: уточняется существующее поведение наблюдаемости -->

### Modified Capabilities

- `observability/centralized-telemetry`: добавляется требование, что при Cilium
  с kube-proxy replacement мониторинг и правила kube-proxy (включая
  `KubeProxyDown`) отключены.

## Вне области

- Разбор и исправление остальных активных алертов (`etcdInsufficientMembers`,
  `etcdMembersDown`, `KubeSchedulerInstanceUnreachable`,
  `KubeControllerManagerInstanceUnreachable`, `TargetDown`) — отдельная задача.
- Изменение конфигурации Cilium (kube-proxy replacement) и замена правил
  kube-proxy собственными правилами.
- Изменения доставки алертов (Telegram-релей) — не затрагиваются.

## Impact

- `k8s/monitoring/kube-prometheus-stack-values.yaml` — секция `kubeProxy`.
- `k8s/monitoring/README.md`, `docs/versions.md` — документация и журнал.
- В кластере: удаляются PrometheusRule
  `monitoring-kube-prometheus-kubernetes-system-kube-proxy`, ServiceMonitor
  `monitoring-kube-prometheus-kube-proxy` и ConfigMap
  `monitoring-kube-prometheus-proxy`; Prometheus перечитывает правила,
  Alertmanager перестаёт получать `KubeProxyDown`. Сеть, MikroTik, LB-IP, ноды,
  PVC и секреты не затрагиваются.

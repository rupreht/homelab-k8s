# Design

## Context

См. `proposal.md`. Факты на 01.01.2027:

- в `monitoring` нет `NetworkPolicy`/`CiliumNetworkPolicy`; в кластере
  CNP есть только в `dev-raspisatr`, `registry`, `tg-egress` (все ingress-only,
  egress не ограничивают), плюс CCNP `dns-visibility` (`enableDefaultDeny:
  false`) и `keycloak-admin-private-only`;
- поды `otel-gateway-collector-*` имеют метки
  `app.kubernetes.io/instance=monitoring.otel-gateway`,
  `app.kubernetes.io/name=otel-gateway-collector`,
  `app.kubernetes.io/component=opentelemetry-collector`,
  `app.kubernetes.io/managed-by=opentelemetry-operator`; контейнер
  `otc-container` слушает `8888` и `4317`, probes у Deployment нет;
- фактический ingress в gateway: OTLP gRPC `4317` от `otel-agent` (DaemonSet на
  всех нодах, `otel-gateway.monitoring.svc:4317`) и приложений; скрейп `8888`
  `VMAgent` из `monitoring` (`ServiceMonitor otel-gateway`, `job=otel-gateway`,
  `up=1`); port-forward с ноды для smoke/диагностики;
- baseline-проверка из временного пода в `default` (busybox 1.38.0): до
  политики `4317` и `8888` доступны (`port reachable`, `/metrics` отдаётся).

## Goals / Non-Goals

**Goals:**
- Явно разрешить OTLP gRPC `4317` в `otel-gateway` с любого пода кластера.
- Не сломать скрейп метрик `VMAgent`, работу `otel-agent`, port-forward.

**Non-Goals:**
- Ограничение egress и политики для остальных подов `monitoring`.
- Публикация/изменение портов `otel-gateway` (уже `4317` + `8888`).

## Decisions

### 1. CiliumNetworkPolicy `monitoring/otel-gateway-ingress`

`k8s/monitoring/otel-gateway-network-policy.yaml`:

- `endpointSelector.matchLabels: app.kubernetes.io/instance:
  monitoring.otel-gateway` — только поды gateway (не `otel-agent`);
- ingress `4317/TCP`: отдельное правило `fromEndpoints: [{}]` (все
  Cilium-endpoints, т.е. любой под любого namespace) и отдельное правило
  `fromEntities: [cluster, host]` (`cluster` — все endpoints кластера, `host` —
  kubelet/port-forward с ноды); Cilium не поддерживает сочетание
  `fromEndpoints` и `fromEntities` в одном правиле — при первой попытке CNP
  получил `Valid=False` «combining FromEntities and FromEndpoints is not
  supported yet», поэтому правила разделены;
- ingress `8888/TCP`: отдельные правила `fromEndpoints` namespace `monitoring`
  (VMAgent) и `fromEntities: [host]`;
- egress не описан → не ограничивается.

Почему CNP, а не стандартная `NetworkPolicy`: в репозитории уже принят CNP
(`k8s/raspisatr/network-policy.yaml`), а стандартная netpol не умеет
`fromEntities: host/cluster` без перечисления IP-подсетей и node-CIDR; при этом
`host` обязателен, чтобы не сломать `kubectl port-forward` (smoke-проверки
README) и kubelet. Cilium 1.20.5 (BGP Control Plane) поддерживает CNP нативно.

### 2. Осознанное сужение: `8888` вне `monitoring` закрывается

Cilium после применения политики переводит выбранные поды в default-deny
ingress: любой порт/источник, не попавший в правила, закрывается. Известные
потребители перечислены выше и сохраняются; `8888` из подов вне `monitoring`
закрывается (потребителей нет: скрейп делает только `VMAgent`). Операторский
доступ к UI (Grafana/Alertmanager) идёт через Gateway к другим Service и не
затрагивается. Проверка до применения (busybox в `default`) зафиксирована в
`design.md`; после применения ожидается: `4317` reachable из `default`,
`8888` из `default` — timeout/refused, из `monitoring` — reachable, `up{job="otel-gateway"}=1`.

### 3. Применение и откат

Применение: `kubectl apply -f k8s/monitoring/otel-gateway-network-policy.yaml`
(идемпотентно; поды не перезапускаются — Cilium обновляет policy map).
Проверка: `kubectl -n monitoring get cnp otel-gateway-ingress -o
jsonpath='{.status.conditions[?(@.type=="Valid")].status}'` → `True` (поле
называется `Valid`, у CNP статус валиден); `up{job="otel-gateway"}` = 1;
OTLP-метрика/трейс через `grpcurl` на `:4317` (port-forward с ноды) проходят;
логи `otel-agent` продолжают поступать в Loki.

Откат: `kubectl delete -f k8s/monitoring/otel-gateway-network-policy.yaml`
(или `git revert` + apply) — ingress к gateway снова без ограничений; данные и
PVC не затрагиваются.
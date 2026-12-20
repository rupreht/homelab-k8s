# Proposal

## Why

CLI `argocd` не может войти в Argo CD через штатный LAN-вход
`https://argocd.homelab.lan`: `argocd login argocd.homelab.lan --grpc-web`
получает `404 page not found` (gRPC-web-запрос `POST
/session.SessionService/Create`). Причина — встроенный в Cilium Gateway
(`cilium-envoy`) фильтр `envoy.filters.http.grpc_web`: он транслирует
gRPC-web в gRPC (`content-type: application/grpc`), но до `argocd-server`
запрос идёт по HTTP/1.1 (TLS-листенер Cilium не согласует ALPN `h2`, кластер
Envoy строится по `useDownstreamProtocolConfig`), и `argocd-server` отвечает
`404 page not found` на gRPC по HTTP/1.1. В итоге CLI работает только через
обходной `kubectl port-forward`, хотя сам API Argo CD умеет принимать
gRPC-web по HTTP/1.1 сам (проверено напрямую).

## What Changes

- Отключение трансляции gRPC-web → gRPC в `cilium-envoy` на уровне
  `GatewayClass cilium` через `CiliumGatewayClassConfig`
  (`httpOptions.grpcWebTranslation.enabled: false`): gRPC-web-запросы от CLI
  доходят до `argocd-server` без изменений и обрабатываются его собственным
  gRPC-web-обработчиком по HTTP/1.1.
- Привязка `CiliumGatewayClassConfig` к `GatewayClass cilium` (`parametersRef`)
  — манифест в репозитории + идемпотентная команда применения.
- Документация: рабочий вход CLI через LAN-gateway
  (`argocd login argocd.homelab.lan --grpc-web --skip-test-tls`), пояснение
  про `--skip-test-tls` и отключённую трансляцию; запись проверки в журнал.

## Capabilities

### New Capabilities

<!-- нет: меняется существующая спека cluster/gitops-delivery -->

### Modified Capabilities

- `cluster/gitops-delivery`: добавляется требование CLI-доступа к Argo CD
  через LAN-gateway по gRPC-web (`argocd login argocd.homelab.lan --grpc-web`)
  и сценарии проверки GatewayClass-конфигурации и регрессии остальных
  LAN-входов.

## Impact

- затрагиваемые пути репозитория: `k8s/cilium/cilium-gateway-class-config.yaml`
  (новый манифест), `k8s/cilium/README.md`, `k8s/gateway-api/README.md`,
  `k8s/argocd/README.md`, `docs/plan.md`, `docs/versions.md`.
- внешние эффекты: новых LB-IP, DNS-записей, портов и образов нет; меняется
  поведение `cilium-envoy` на всех Gateway класса `cilium` (мониторинг,
  Keycloak, публичный вход, Argo CD) — gRPC-web-запросы больше не
  транслируются Envoy'ем, а проксируются как есть; остальные LAN-входы
  (HTTP/1.1 UI/REST) не затрагиваются; закрытый контур не меняется (версии
  Cilium 1.20.5, чарта `argo-cd` 10.20.12 и CRD Gateway API v1.6.3 прежние).

## Вне области

- Включение ALPN `h2` на TLS-листенерах Cilium Gateway и нативный gRPC
  (без gRPC-web) через gateway — в Cilium 1.20.5 нет опции в
  `CiliumGatewayClassConfig`; CLI по-прежнему использует `--grpc-web` и
  `--skip-test-tls`.
- Изменения самого чарта `cilium-1.20.5` (поддержки `parametersRef` у него
  нет) и обновление Cilium.
- Изменения Argo CD (OIDC, RBAC, REST `/api/v1/*`, `server.insecure`),
  Gateway/HTTPRoute `argocd-gateway`, DNS и TLS-сертификата.
- Настройка `grpcWebTranslation` для отдельных Gateway/маршрутов (опция
  `CiliumGatewayClassConfig` действует на весь `GatewayClass`).
- Правки Helm-values Argo CD и переустановка релиза.

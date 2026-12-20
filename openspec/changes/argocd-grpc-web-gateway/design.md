# Design

## Context

См. proposal.md — Why. Текущее состояние (проверено в кластере 20–21.12.2026):

- Cilium `1.20.5` (`quay.io/cilium/cilium:v1.20.5@sha256:aa72499f…`), Gateway
  API v1.6.3, контроллер — `cilium-operator`, L7 — `cilium-envoy`
  (`gatewayAPI.enabled=true`; `GatewayClass cilium` создаётся чартом
  `cilium-1.20.5`). Gateway-класс используют `argocd-gateway`,
  `monitoring-gateway`, `keycloak-gateway`, `public-gateway`.
- Для каждого Gateway Cilium генерирует `CiliumEnvoyConfig
  cilium-gateway-<gateway>` с HCM-фильтрами
  `envoy.filters.http.grpc_web`, `envoy.filters.http.grpc_stats`,
  `envoy.filters.http.router`; кластеры бэкендов —
  `typedExtensionProtocolOptions…useDownstreamProtocolConfig` (протокол
  upstream = протокол downstream), TLS-листенер —
  `DownstreamTlsContext` без `alpnProtocols`.
- `argocd-server` работает с `server.insecure=true` (TLS терминирует
  Gateway), `argocd-gateway` — LB-IP `192.168.88.213`, HTTPRoute `argocd` →
  Service `argocd-server:80` (targetPort 8080).
- Наблюдаемые факты (20.12.2026):
  - `POST https://argocd.homelab.lan/session.SessionService/Create`
    (`Content-Type: application/grpc-web+proto`) → `404`, `grpc-status: 12`,
    `grpc-message: 404 page not found`;
  - тот же запрос напрямую в `argocd-server:8080` (port-forward, HTTP/1.1) →
    `200`, `grpc-status: 13` (`cardinality violation`) — сервер сам умеет
    gRPC-web по HTTP/1.1;
  - напрямую по HTTP/1.1 с `Content-Type: application/grpc` → `404 page not
    found`; по HTTP/2 h2c с `application/grpc` → `200`, `grpc-status: 16`
    (`no credentials supplied`);
  - патч Service `argocd-server` `appProtocol: kubernetes.io/h2c` не изменил
    конфиг Envoy (кластер остался `useDownstreamProtocolConfig`) — не помогает;
  - `argocd login argocd.homelab.lan --grpc-web` печатает
    `WARNING: server is not configured with TLS. Proceed (y/n)?` (TLS-проба
    CLI `util/grpc.TestTLS` не проходит), при `y` уходит в `http://` и
    получает `404`; с `--skip-test-tls` идёт по `https://`, но до фикса тоже
    `404`; `--skip-test-tls` + `kubectl port-forward` — работает.

## Goals / Non-Goals

**Goals:**

- `argocd login argocd.homelab.lan --grpc-web --skip-test-tls` и последующие
  команды CLI работают через LAN-gateway без `kubectl port-forward`;
- изменение воспроизводимо из репозитория и идемпотентно;
- остальные LAN-входы (Grafana, Alertmanager, Keycloak/SSO, UI Argo CD,
  REST `/api/v1/*`) не затронуты;
- откат — обратимая команда.

**Non-Goals:**

- ALPN `h2` на TLS-листенерах Cilium и нативный gRPC через gateway;
- правка чарта `cilium-1.20.5` / обновление Cilium;
- переустановка или переконфигурация Argo CD (OIDC, RBAC, values).

## Decisions

### D1. Отключить трансляцию gRPC-web в Envoy через `CiliumGatewayClassConfig`

Причина 404 — не `argocd-server`, а фильтр `envoy.filters.http.grpc_web`:
он переписывает gRPC-web-запрос в gRPC (`content-type: application/grpc`) и
отправляет его в upstream по HTTP/1.1 (downstream HTTP/1.1, а Envoy-кластер
построен по `useDownstreamProtocolConfig`), где `argocd-server` отвечает
`404 page not found`. Если трансляцию отключить, gRPC-web-запрос уходит в
`argocd-server` без изменений и обрабатывается его собственным
gRPC-web-обработчиком (проверено: напрямую по HTTP/1.1 он отвечает `200`).

Cilium 1.20.5 предоставляет для этого `CiliumGatewayClassConfig` (CRD
`ciliumgatewayclassconfigs.cilium.io`, `v2alpha1`, namespace-ресурс) с полем
`spec.httpOptions.grpcWebTranslation.enabled` (описание в CRD: «controls
Envoy's gRPC-web to gRPC request translation», дефолт `true`). Применение:
создать `CiliumGatewayClassConfig` в `kube-system` и сослаться на него из
`GatewayClass cilium` через `spec.parametersRef` (group `cilium.io`, kind
`CiliumGatewayClassConfig`, name `cilium-homelab`, namespace `kube-system`).
После применения Cilium сам обновляет Envoy-конфиги: из `httpFilters` уходит
`envoy.filters.http.grpc_web` (проверено, ~секунды).

Рассмотренные альтернативы:

- (а) `appProtocol: kubernetes.io/h2c` на порту Service `argocd-server` —
  Cilium 1.20.5 это игнорирует (проверено: кластер остаётся
  `useDownstreamProtocolConfig`, `404` сохраняется);
- (б) `GRPCRoute` вместо/вместе с `HTTPRoute` — не подходит: клиент CLI
  использует gRPC-web по HTTP/1.1, а TLS-листенер Cilium не анонсирует ALPN
  `h2`, поэтому нативный gRPC/gRPC-over-TLS через gateway не согласуется;
- (в) оставить `kubectl port-forward` — отход от штатного LAN-входа, CLI
  требует kubectl-доступа;
- (г) отключение фильтра на отдельном Gateway — в Cilium 1.20.5 опция есть
  только у `CiliumGatewayClassConfig` (на весь `GatewayClass`), per-Gateway
  настроек нет.

### D2. Манифест и привязка к `GatewayClass`

Чарт `cilium-1.20.5` (проверено по `/opt/offline/charts/cilium-1.20.5.tgz` с
ноды) не поддерживает `CiliumGatewayClassConfig`/`parametersRef`, поэтому
ресурс и привязка живут отдельным манифестом и командой:

- `k8s/cilium/cilium-gateway-class-config.yaml` — `CiliumGatewayClassConfig`
  `cilium-homelab` в namespace `kube-system` с
  `spec.httpOptions.grpcWebTranslation.enabled: false`;
- привязка: `kubectl patch gatewayclass cilium --type merge -p
  '{"spec":{"parametersRef":{"group":"cilium.io","kind":"CiliumGatewayClassConfig","name":"cilium-homelab","namespace":"kube-system"}}}'`
  (идемпотентно; `GatewayClass` остаётся `Accepted=True`, метка
  `gateway.cilium.io/config-checksum` обновляется Cilium автоматически).

Почему отдельный файл, а не правка `GatewayClass` в чарте: обновление чарта
Cilium не перезапишет `parametersRef` (Helm 3-way merge не трогает поля вне
манифеста чарта), но при пересоздании `GatewayClass` (переустановка релиза)
шаг `patch` нужно повторить — он есть в README `k8s/cilium/README.md`
(«Установка» и «Диагностика»). После отката (`remove /spec/parametersRef` и
удаления `CiliumGatewayClassConfig`) в кластере не остаётся следов, кроме
сброшенного Envoy-конфига (возвращается к дефолту с фильтром).

### D3. CLI: `--grpc-web --skip-test-tls`

`argocd login argocd.homelab.lan --grpc-web --skip-test-tls` — рабочий вход
через gateway (после D1). `--skip-test-tls` обязателен: CLI перед логином
делает TLS-пробу (`github.com/argoproj/argo-cd/v3/util/grpc.TestTLS`, gRPC-
подключение), она не проходит, потому что Cilium-листенер не выставляет
ALPN `h2` (`tls.Config` клиента не согласует протокол); CLI печатает
`WARNING: server is not configured with TLS. Proceed (y/n)?` и при `y`
переключается на `http://` (через gateway это `404`). `--plaintext` не
использовать: gateway слушает HTTPS на `:443`. Безопасность не меняется:
TLS-сертификат `argocd-tls` от `homelab-ca` проверяется как обычно
(`--insecure` не нужен), `--skip-test-tls` лишь пропускает предварительную
пробу. `argocd-server` при этом по-прежнему `server.insecure=true`.

### D4. Риски и влияние на другие Gateway

Отключение трансляции gRPC-web действует на весь `GatewayClass cilium` —
все Gateway лаборатории (мониторинг, Keycloak/SSO, публичный вход, Argo CD).
Риск низкий: перечисленные входы отдают только HTTP/1.1 UI/REST и не
используют `content-type: application/grpc-web*`; после применения проверены
`grafana.homelab.lan` (302), `alertmanager.homelab.lan` (200),
`sso.homelab.lan` (302), `argocd.homelab.lan` UI (200), REST `/api/v1/session`
(401 `Invalid username or password`), OIDC-редирект `/auth/login` на
Keycloak. Если в будущем появится сервис, которому нужна именно трансляция
Envoy'ем (gRPC-web-клиент → HTTP/2 gRPC-бэкенд), придётся либо включать
трансляцию обратно, либо переходить на нативный gRPC/GRPCRoute (после
появления ALPN `h2` в Cilium).

Версии не меняются: Cilium `1.20.5`, чарт `argo-cd` `10.20.12`, CRD Gateway
API `v1.6.3`, CRD `ciliumgatewayclassconfigs.cilium.io` уже есть в кластере
(входит в чарт Cilium). Закрытый контур не затрагивается: новых образов,
чартов и файлов в `/opt/offline` не требуется.

## Порядок применения

1. `kubectl apply -f k8s/cilium/cilium-gateway-class-config.yaml` →
   `ciliumgatewayclassconfig.cilium.io/cilium-homelab created` (повторно —
   `unchanged`), `status.conditions[Accepted]=True`.
2. `kubectl patch gatewayclass cilium --type merge -p
   '{"spec":{"parametersRef":{"group":"cilium.io","kind":"CiliumGatewayClassConfig","name":"cilium-homelab","namespace":"kube-system"}}}'`
   → `gatewayclass.gateway.networking.k8s.io/cilium patched`.
3. Дождаться обновления Envoy-конфига (обычно < 10 с): в
   `CiliumEnvoyConfig cilium-gateway-argocd-gateway` нет
   `envoy.filters.http.grpc_web`.
4. Проверка по сценариям спеки (gRPC-web `curl`/`argocd login`, регрессия
   остальных входов).

## Откат

```bash
kubectl patch gatewayclass cilium --type json \
  -p '[{"op":"remove","path":"/spec/parametersRef"}]'
kubectl delete -f k8s/cilium/cilium-gateway-class-config.yaml
```

Остаётся: `GatewayClass cilium` без `parametersRef` (дефолт — трансляция
gRPC-web включена), Envoy-конфиги возвращаются к исходным; Argo CD, Gateway,
DNS, сертификаты и Applications не затрагиваются. Повторный откат безвреден
(`--ignore-not-found` для delete; remove отсутствующего path даёт ошибку —
проверять `kubectl get gatewayclass cilium -o jsonpath='{.spec.parametersRef}'`).

## Проверка принципов проекта

- **Spec-First**: change `argocd-grpc-web-gateway` (proposal, design, specs,
  tasks) + обновление `openspec/specs/cluster/gitops-delivery/spec.md` при
  архивации.
- **Воспроизводимость и пины**: новых версий нет; используются существующие
  Cilium `1.20.5` и CRD Gateway API `v1.6.3`.
- **Идемпотентность и обратимость**: `kubectl apply` + `patch --type merge`
  идемпотентны; откат — две команды, следов в кластере не остаётся.
- **Проверяемость**: каждый сценарий спеки — команда с ожидаемым выводом;
  фактический вывод фиксируется в README `k8s/cilium/README.md` и
  `k8s/argocd/README.md`.
- **Топология/кворум etcd**: ноды не перезапускаются, etcd не затрагивается.
- **TopoLVM/ёмкость**: тома и `nuc3` не затрагиваются, новых ресурсов в
  кластере нет (один CR + поле в GatewayClass).
- **Секреты**: в артефактах и манифесте секретов нет.

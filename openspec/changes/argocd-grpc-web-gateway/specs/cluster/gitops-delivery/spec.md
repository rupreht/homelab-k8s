# Spec Delta

## ADDED Requirements

### Requirement: CLI-доступ к Argo CD через LAN-gateway по gRPC-web

Argo CD CLI SHALL иметь возможность входить в API `https://argocd.homelab.lan`
через Cilium Gateway `argocd-gateway` по gRPC-web (без `kubectl port-forward`),
а `cilium-envoy` MUST NOT транслировать gRPC-web-запросы в gRPC на путях, где
backend не говорит по HTTP/2.

#### Scenario: gRPC-web-запрос доходит до argocd-server и обрабатывается им

- **WHEN** выполняют
  `curl -s -D - -o /dev/null -X POST https://argocd.homelab.lan/session.SessionService/Create -H 'Content-Type: application/grpc-web+proto' --data-binary ''`
  и
  `argocd login argocd.homelab.lan --grpc-web --skip-test-tls --username admin --password invalid`
- **THEN** `curl` возвращает `HTTP/1.1 200 OK` с `content-type:
  application/grpc-web+proto` и `grpc-status` (не `404 page not found`), а
  `argocd login` возвращает `rpc error: code = Unauthenticated desc = Invalid
  username or password` (запрос дошёл до `argocd-server`, а не отклонён с
  `404`)

#### Scenario: GatewayClass использует CiliumGatewayClassConfig без трансляции gRPC-web

- **WHEN** выполняют
  `kubectl -n kube-system get ciliumgatewayclassconfig cilium-homelab -o jsonpath='{.spec.httpOptions.grpcWebTranslation.enabled}'`,
  `kubectl get gatewayclass cilium -o jsonpath='{.spec.parametersRef.name}{"\n"}{.status.conditions[?(@.type=="Accepted")].status}'`
  и
  `kubectl -n argocd get ciliumenvoyconfig cilium-gateway-argocd-gateway -o json | jq -r '[.spec.resources[]|select(.["@type"]|test("Listener"))|.filterChains[].filters[0].typedConfig.httpFilters[].name]|unique|join(",")'`
- **THEN** `Enabled` равен `false`, `parametersRef.name` —
  `cilium-homelab` при `Accepted=True`, а в списке HTTP-фильтров Envoy нет
  `envoy.filters.http.grpc_web`

#### Scenario: Остальные LAN-входы и веб-доступ Argo CD не затронуты

- **WHEN** выполняют
  `curl -s -o /dev/null -w '%{http_code}' https://grafana.homelab.lan/`,
  `curl -s -o /dev/null -w '%{http_code}' https://alertmanager.homelab.lan/`,
  `curl -s -o /dev/null -w '%{http_code}' https://sso.homelab.lan/`,
  `curl -s -o /dev/null -w '%{http_code}' https://argocd.homelab.lan/` и
  `curl -s -X POST https://argocd.homelab.lan/api/v1/session -H 'Content-Type: application/json' -d '{"username":"admin","password":"invalid"}'`
- **THEN** первые три отвечают `302`/`200`/`302`, UI Argo CD — `200`, а REST
  `/api/v1/session` отвечает `Invalid username or password` (не `404`/`502`);
  редирект `/auth/login` ведёт на `sso.homelab.lan` с `client_id=argocd`

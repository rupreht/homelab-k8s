# Tasks

## 1. Подготовка и сверка

- [x] 1.1 Сверить живое состояние: `kubectl -n argocd get application public-gateway -o jsonpath='{range .status.resources[*]}{.kind}/{.namespace}/{.name} {end}'` → Namespace, Certificate, 2× ClusterIssuer, Gateway, HTTPRoute, ReferenceGrant; `kubectl -n keycloak get referencegrant` → `keycloak-http-public-gateway` и `keycloak-tls` (трассировка: D1, D2).
- [x] 1.2 Зафиксировать, что cert-manager и Secret'ы остаются: `kubectl -n cert-manager get pods,secret` → 3 пода Running, `cloudflare-api-token` и ACME-ключи на месте (трассировка: D2). **Выполнено**: оставлены по решению оператора.

## 2. Кластер: удаление public-gateway

- [x] 2.1 Удалить Argo CD Application `public-gateway`: `kubectl -n argocd delete application public-gateway` (трассировка: D1).
- [x] 2.2 Удалить объекты: `kubectl delete -f k8s/public-gateway/namespace.yaml --ignore-not-found` (каскад: Gateway/Service `.220`, HTTPRoute, Certificate, Secret), `kubectl -n keycloak delete referencegrant keycloak-http-public-gateway --ignore-not-found`, `kubectl delete clusterissuer letsencrypt-prod letsencrypt-staging --ignore-not-found` (трассировка: D1).
- [x] 2.3 Проверить: `kubectl get ns public-gateway` → NotFound; `kubectl get gateway,httproute -A | rg public-gateway` → пусто; `kubectl get clusterissuer` → пусто; `kubectl -n keycloak get referencegrant` → только `keycloak-tls`; `kubectl get svc -A | rg 192.168.88.220` → пусто; `kubectl -n cert-manager get pods` → по-прежнему Running (трассировка: D1, D2).
- [x] 2.4 Проверить LAN-доступы: `sso.homelab.lan` discovery → `200`, `argocd.homelab.lan` → `200`, `grafana.homelab.lan` → `302`, `curl -sk https://192.168.88.2:6443/livez` → `200`, `kubectl get nodes` → 3 `Ready` (трассировка: D1).

## 3. Cloudflare DNS

- [x] 3.1 Удалить A-запись `sso.homelab.rupreht.ru` и TXT `_acme-challenge.sso.homelab.rupreht.ru` (если есть) через Cloudflare API токеном из Secret `cert-manager/cloudflare-api-token`; Secret не удалять (трассировка: D3). Проверка: `dig +short @1.1.1.1 sso.homelab.rupreht.ru` → пусто, `dig +short @1.1.1.1 TXT _acme-challenge.sso.homelab.rupreht.ru` → пусто.

## 4. Keycloak: фиксированный hostname

- [x] 4.1 В `k8s/keycloak/deployment.yaml` заменить `--hostname-strict=false` на `--hostname=https://sso.homelab.lan`, обновить комментарий; применить `kubectl apply -f k8s/keycloak/deployment.yaml`, дождаться `kubectl -n keycloak rollout status deploy/keycloak` (трассировка: D4).
- [x] 4.2 Проверить: `kubectl -n keycloak rollout status deploy/keycloak` → успешно; discovery `curl -sk https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration | jq -r .issuer` → `https://sso.homelab.lan/realms/homelab`; `curl -sk https://sso.homelab.lan/admin/` из LAN → `302`; редирект Argo CD `/auth/login` → `303` на `sso.homelab.lan` (трассировка: D4, D5).

## 5. Репозиторий, документация и спеки

- [x] 5.1 Удалить `k8s/public-gateway/` и `apps/public-gateway/application.yaml`; убрать `public-gateway` из `apps/homelab-project.yaml` (destinations) (трассировка: D5).
- [x] 5.2 Обновить `mikrotik/close-public-ingress.rsc` (только правила kube-api 6443; 443-правила и public-gateway удалены) и `mikrotik/README.md`, `k8s/kube-api-public-ingress/README.md`, `k8s/argocd/README.md`, `k8s/keycloak/README.md` (трассировка: D5).
- [x] 5.3 Обновить `docs/plan.md` (раздел public-gateway и IP-план `.220`: удалены 23.12.2026; Keycloak `--hostname=https://sso.homelab.lan`) и `docs/versions.md` (журнал проверки 23.12.2026 с командами и ожидаемыми выводами) (трассировка: D5).
- [x] 5.4 Добавить дельты спек `network/public-ingress`, `cluster/gitops-delivery`, `access/developer-access`; обновить Purpose `network/public-ingress`; `openspec validate --all --strict` → passed (трассировка: D5).

# network/public-ingress Specification

## Purpose

Публичный вход из интернета в кластер отсутствует: объекты `public-gateway`
(Gateway `.220`, HTTPRoute `keycloak-public`, Certificate/ClusterIssuer'ы) и
DNS-запись `sso.homelab.rupreht.ru` удалены 23.12.2026 (change
`retire-public-gateway`), правила MikroTik 443/6443 удалены ранее. cert-manager
оставлен установленным; LAN-доступ `https://sso.homelab.lan` не меняется.

## Requirements

### Requirement: Объекты публичного входа Keycloak удалены

Кластерные и git-объекты публичного входа Keycloak (HTTPRoute `keycloak-public`,
ReferenceGrant `keycloak-http-public-gateway`, Gateway `public-gateway`,
Certificate/ClusterIssuer'ы, namespace и Argo CD Application `public-gateway`,
каталоги `k8s/public-gateway`/`apps/public-gateway`) и A-запись
`sso.homelab.rupreht.ru` SHALL быть удалены; LB-IP `.220` освобождён.
cert-manager с Secret'ами и LAN-доступы (`*.homelab.lan`, VIP `.2:6443`) SHALL
оставаться без изменений.

#### Scenario: Кластерные объекты public-gateway отсутствуют

- **WHEN** выполняют `kubectl get ns public-gateway`, `kubectl get gateway,httproute -A | rg 'public-gateway|keycloak-public'`, `kubectl get clusterissuer` и `kubectl -n keycloak get referencegrant`
- **THEN** namespace `public-gateway` — `NotFound`, Gateway/HTTPRoute `public-gateway`/`keycloak-public` отсутствуют, `ClusterIssuer`'ов нет, в ns `keycloak` остался только ReferenceGrant `keycloak-tls`

#### Scenario: LB-IP .220 освобождён, Application удалён

- **WHEN** выполняют `kubectl get svc -A | rg '192.168.88.220'` и `kubectl -n argocd get application public-gateway`
- **THEN** оба вывода пусты (`NotFound`/нет сервиса)

#### Scenario: DNS-запись удалена

- **WHEN** выполняют `dig +short @1.1.1.1 sso.homelab.rupreht.ru`
- **THEN** вывод пуст (записи A и TXT `_acme-challenge` удалены)

#### Scenario: cert-manager оставлен, LAN-доступы работают

- **WHEN** выполняют `kubectl -n cert-manager get pods` и проверяют `curl -sk -o /dev/null -w '%{http_code}' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration`, `https://argocd.homelab.lan/`, `https://192.168.88.2:6443/livez`
- **THEN** 3 пода cert-manager в `Running`, discovery IdP — `200`, Argo CD — `200`, `livez` — `200`, `kubectl get nodes` — 3 ноды `Ready`

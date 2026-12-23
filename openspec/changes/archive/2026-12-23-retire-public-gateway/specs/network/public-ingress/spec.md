# Spec Delta

## REMOVED Requirements

### Requirement: LAN-доступ Keycloak не меняется

**Reason**: публичный вход Keycloak удалён 23.12.2026 (retire `public-gateway`); требование о неизменности LAN-доступа при включении публичного входа потеряло смысл.

**Migration**: LAN-доступ IdP `https://sso.homelab.lan` (LB-IP `.211`, TLS `homelab-ca`) закреплён в `access/developer-access` и остаётся без изменений.

### Requirement: WAN-доступ к публичному Gateway закрыт на MikroTik

**Reason**: вместе с кластерными объектами `public-gateway` удалены и остатки публичного входа; отдельное требование о сохранении объектов `public-gateway` заменено требованием об их удалении.

**Migration**: заменено требованием «Объекты публичного входа Keycloak удалены» (ниже); на MikroTik правил `public ingress` нет.

## ADDED Requirements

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

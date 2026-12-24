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
Certificate/ClusterIssuer'ы public-gateway, namespace и Argo CD Application
`public-gateway`, каталоги `k8s/public-gateway`/`apps/public-gateway`) и A-запись
`sso.homelab.rupreht.ru` SHALL быть удалены; LB-IP `.220` освобождён.
cert-manager с Secret'ами и LAN-доступы (`*.homelab.lan`, VIP `.2:6443`) SHALL
оставаться без изменений. Единственный допустимый `ClusterIssuer` —
`letsencrypt-prod` для DNS-01-выпуска сертификата raspisatr
(`raspisatr.homelab.rupreht.ru`); публичного входа он не создаёт.

#### Scenario: Кластерные объекты public-gateway отсутствуют

- **WHEN** выполняют `kubectl get ns public-gateway`, `kubectl get gateway,httproute -A | rg 'public-gateway|keycloak-public'`, `kubectl get clusterissuer` и `kubectl -n keycloak get referencegrant`
- **THEN** namespace `public-gateway` — `NotFound`, Gateway/HTTPRoute `public-gateway`/`keycloak-public` отсутствуют, `kubectl get clusterissuer` показывает только `letsencrypt-prod`, в ns `keycloak` остался только ReferenceGrant `keycloak-tls`

#### Scenario: LB-IP .220 освобождён, Application удалён

- **WHEN** выполняют `kubectl get svc -A | rg '192.168.88.220'` и `kubectl -n argocd get application public-gateway`
- **THEN** оба вывода пусты (`NotFound`/нет сервиса)

#### Scenario: DNS-запись удалена

- **WHEN** выполняют `dig +short @1.1.1.1 sso.homelab.rupreht.ru`
- **THEN** вывод пуст (записи A и TXT `_acme-challenge` удалены)

#### Scenario: cert-manager оставлен, LAN-доступы работают

- **WHEN** выполняют `kubectl -n cert-manager get pods` и проверяют `curl -sk -o /dev/null -w '%{http_code}' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration`, `https://argocd.homelab.lan/`, `https://192.168.88.2:6443/livez`
- **THEN** 3 пода cert-manager в `Running`, discovery IdP — `200`, Argo CD — `200`, `livez` — `200`, `kubectl get nodes` — 3 ноды `Ready`

### Requirement: Сертификат Let's Encrypt для raspisatr

`https://raspisatr.homelab.rupreht.ru` SHALL отдаваться с действующим
сертификатом Let's Encrypt (prod), выпущенным через cert-manager по DNS-01
(Cloudflare, зона `rupreht.ru`), для домена `raspisatr.homelab.rupreht.ru`;
ClusterIssuer `letsencrypt-prod` и Certificate `raspisatr-tls` в
`gateway-system` SHALL быть описаны в git (`k8s/raspisatr/tls/letsencrypt.yaml`,
ресурс `kustomization.yaml`); Secret `gateway-system/raspisatr-tls` SHALL
управляться cert-manager'ом и продлеваться автоматически; WAN-порты и правила
MikroTik SHALL не меняться.

#### Scenario: Certificate выпущен и Ready

- **WHEN** выполняют
  `kubectl -n gateway-system get certificate raspisatr-tls -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}{" "}{.spec.dnsNames[0]}{" "}{.spec.secretName}'`
- **THEN** вывод — `True raspisatr.homelab.rupreht.ru raspisatr-tls`, а
  `kubectl get clusterissuer letsencrypt-prod` показывает `READY=True`

#### Scenario: Gateway отдаёт сертификат Let's Encrypt

- **WHEN** выполняют
  `echo | openssl s_client -connect 192.168.88.214:443 -servername raspisatr.homelab.rupreht.ru 2>/dev/null | openssl x509 -noout -issuer -ext subjectAltName`
- **THEN** `issuer` содержит `Let's Encrypt`, а `subjectAltName` —
  `DNS:raspisatr.homelab.rupreht.ru`

#### Scenario: HTTPS проверяется без -k

- **WHEN** выполняют
  `curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/`
  (системное доверие к `homelab-ca` не используется)
- **THEN** `http_code` — `200`/`302`, `ssl_verify_result` — `0`

#### Scenario: DNS-01 не оставляет записей и не открывает WAN

- **WHEN** выполняют
  `dig +short @1.1.1.1 TXT _acme-challenge.raspisatr.homelab.rupreht.ru` и
  `kubectl -n cert-manager get challenges.acme.cert-manager.io`
- **THEN** вывод `dig` пуст (TXT удалён solver'ом), pending-challenge'ей нет, а
  на MikroTik новых правил dst-nat/forward для `.214` не добавлено

#### Scenario: Автопродление настроено

- **WHEN** выполняют
  `kubectl -n gateway-system get certificate raspisatr-tls -o jsonpath='{.spec.duration}{" "}{.spec.renewBefore}'`
- **THEN** вывод — `2160h0m0s 720h0m0s` (90 дней срок, продление за 30 дней до
  истечения)

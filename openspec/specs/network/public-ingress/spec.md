# network/public-ingress Specification

## Purpose

Публичный вход из интернета в кластер — только для raspisatr и wildcard-зоны
`*.homelab.rupreht.ru` (change `raspisatr-public-ingress`, 24.12.2026): MikroTik
публикует WAN :80/:443 на LB-IP `192.168.88.214` (Cilium Gateway
`raspisatr-gateway`), DNS-записи зоны `rupreht.ru` — в Cloudflare в режиме DNS
only, TLS — Let's Encrypt (wildcard `*.homelab.rupreht.ru`, DNS-01). Объекты
прежнего `public-gateway` (`.220`, `sso.homelab.rupreht.ru`) удалены 23.12.2026
(change `retire-public-gateway`); Keycloak, `*.homelab.lan`, LB-IP `.211`/`.212`/
`.213`, Kubernetes API 6443 и прочие порты из WAN недоступны.

## Requirements

### Requirement: Объекты публичного входа Keycloak удалены

Кластерные и git-объекты публичного входа Keycloak (HTTPRoute `keycloak-public`,
Gateway `public-gateway`, namespace и Application `public-gateway`, каталоги
`k8s/public-gateway`/`apps/public-gateway`, A-запись `sso.homelab.rupreht.ru`)
SHALL быть удалены; LB-IP `.220` освобождён. cert-manager с Secret'ами и
LAN-доступы (`*.homelab.lan`, VIP `.2:6443`) SHALL оставаться без изменений.
Единственный допустимый `ClusterIssuer` — `letsencrypt-prod`; Keycloak SHALL NOT
публиковаться из WAN.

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

#### Scenario: Keycloak недоступен из WAN

- **WHEN** с внешнего хоста (не LAN) выполняют `curl -m 5 -o /dev/null -w '%{http_code}' https://sso.homelab.rupreht.ru/` и `getent hosts sso.homelab.rupreht.ru`
- **THEN** запрос завершается неуспешно (`000`/timeout/DNS-ошибка), а не `200`

### Requirement: Сертификат Let's Encrypt для raspisatr

`https://raspisatr.homelab.rupreht.ru` и любой хост `*.homelab.rupreht.ru`
SHALL отдаваться с действующим сертификатом Let's Encrypt (prod) через
cert-manager (DNS-01 Cloudflare, зона `rupreht.ru`) с SAN `*.homelab.rupreht.ru`.
Certificate `raspisatr-tls` (`gateway-system`) SHALL быть описан в git
(`k8s/raspisatr/tls/letsencrypt.yaml`) и продлеваться автоматически.

#### Scenario: Certificate выпущен и Ready

- **WHEN** выполняют
  `kubectl -n gateway-system get certificate raspisatr-tls -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}{" "}{.spec.dnsNames[0]}{" "}{.spec.secretName}'`
- **THEN** вывод — `True *.homelab.rupreht.ru raspisatr-tls`, а
  `kubectl get clusterissuer letsencrypt-prod` показывает `READY=True`

#### Scenario: Сертификат содержит wildcard SAN

- **WHEN** выполняют
  `kubectl -n gateway-system get certificate raspisatr-tls -o jsonpath='{.spec.dnsNames}'`
- **THEN** вывод — `["*.homelab.rupreht.ru"]` (ровно один wildcard SAN, без
  дублирующего exact-имени)

#### Scenario: Gateway отдаёт сертификат Let's Encrypt

- **WHEN** выполняют
  `echo | openssl s_client -connect 192.168.88.214:443 -servername raspisatr.homelab.rupreht.ru 2>/dev/null | openssl x509 -noout -issuer -ext subjectAltName`
- **THEN** `issuer` содержит `Let's Encrypt`, а `subjectAltName` —
  `DNS:*.homelab.rupreht.ru`

#### Scenario: HTTPS проверяется без -k

- **WHEN** выполняют
  `curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login`
  (системное доверие к `homelab-ca` не используется)
- **THEN** `http_code` — `200`, `ssl_verify_result` — `0` (корень `/` не
  замаршрутизирован — `404` с тем же валидным сертификатом)

#### Scenario: DNS-01 не оставляет записей и не открывает WAN

- **WHEN** выполняют
  `dig +short @1.1.1.1 TXT _acme-challenge.homelab.rupreht.ru`,
  `dig +short @1.1.1.1 TXT _acme-challenge.raspisatr.homelab.rupreht.ru` и
  `kubectl -n cert-manager get challenges.acme.cert-manager.io`
- **THEN** выводы `dig` пусты (TXT удалены solver'ом), pending-challenge'ей нет,
  а на MikroTik нет новых правил dst-nat/forward ни для одного адреса, кроме
  `192.168.88.214` на портах 80 и 443

#### Scenario: Автопродление настроено

- **WHEN** выполняют
  `kubectl -n gateway-system get certificate raspisatr-tls -o jsonpath='{.spec.duration}{" "}{.spec.renewBefore}'`
- **THEN** вывод — `2160h0m0s 720h0m0s` (90 дней срок, продление за 30 дней до
  истечения)

### Requirement: Публичный WAN-вход raspisatr на MikroTik

MikroTik SHALL содержать ровно два правила dst-nat (`<WAN-IP>:80` →
`192.168.88.214:80`, `<WAN-IP>:443` → `192.168.88.214:443`, вход с WAN-интерфейса
`ether1`) и соответствующие точечные forward accept правила для `.214` на портах
80 и 443; весь остальной трафик с WAN (`6443`, прочие LB-IP `.2`/`.211`/`.212`/
`.213`, прочие порты) SHALL оставаться закрытым дефолтным правилом.

#### Scenario: Правила публичного входа созданы

- **WHEN** на MikroTik выполняют `/ip/firewall/nat/print where comment~"public ingress"` и `/ip/firewall/filter/print where comment~"public ingress"`
- **THEN** в nat — 2 правила dst-nat (`80` и `443` → `192.168.88.214`), в filter —
  2 правила forward accept для `192.168.88.214` на `80` и `443`; новых правил для
  других адресов/портов нет

#### Scenario: Внешний HTTPS до raspisatr

- **WHEN** с внешнего хоста (не LAN) выполняют
  `curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' https://raspisatr.homelab.rupreht.ru/app/login`
- **THEN** вывод — `200 0` (сертификат Let's Encrypt проверен без `-k`)

#### Scenario: Внешний HTTP отвечает редиректом на HTTPS

- **WHEN** с внешнего хоста выполняют
  `curl -sS -o /dev/null -w '%{http_code} %{redirect_url}\n' http://raspisatr.homelab.rupreht.ru/app/login`
- **THEN** вывод — `301 https://raspisatr.homelab.rupreht.ru:443/app/login`
  (Envoy добавляет явный `:443`)

#### Scenario: Остальной WAN закрыт

- **WHEN** с внешнего хоста выполняют
  `curl -m 5 -o /dev/null -w '%{http_code}' --resolve kube-vip:6443:192.168.88.2 https://kube-vip:6443/livez`
  и `curl -m 5 -o /dev/null -w '%{http_code}' https://raspisatr.homelab.rupreht.ru:8091/`
- **THEN** оба запроса не устанавливают соединение (`000`/timeout)

#### Scenario: LAN-доступ не изменился

- **WHEN** выполняют `getent hosts raspisatr.homelab.rupreht.ru` на ноде и
  `curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login`
- **THEN** DNS резолвится в `192.168.88.214`, ответ — `200 0`

### Requirement: Wildcard DNS `*.homelab.rupreht.ru`

Публичный DNS (Cloudflare, зона `rupreht.ru`, режим DNS only) SHALL содержать
A-записи `raspisatr.homelab.rupreht.ru` и `*.homelab.rupreht.ru` → `<WAN-IP>`
(`proxied=false`).

#### Scenario: Wildcard DNS резолвится в WAN-IP

- **WHEN** выполняют `dig +short @1.1.1.1 foo.homelab.rupreht.ru` и `dig +short @1.1.1.1 raspisatr.homelab.rupreht.ru`
- **THEN** оба вывода — `<WAN-IP>` (DNS only, без IP Cloudflare)

### Requirement: Wildcard-listener и редирект HTTP → HTTPS

Gateway `raspisatr-gateway` SHALL обслуживать listener'ы :80 и :443 с hostname
`*.homelab.rupreht.ru` (TLS — Secret `raspisatr-tls`); любой хост зоны по HTTP
SHALL получать `301` на тот же URL со схемой `https`.

#### Scenario: Wildcard-сертификат отдаётся на произвольный хост

- **WHEN** с внешнего хоста выполняют
  `echo | openssl s_client -connect raspisatr.homelab.rupreht.ru:443 -servername foo.homelab.rupreht.ru 2>/dev/null | openssl x509 -noout -issuer -ext subjectAltName`
- **THEN** `issuer` содержит `Let's Encrypt`, а `subjectAltName` —
  `DNS:*.homelab.rupreht.ru`

#### Scenario: Редирект HTTP → HTTPS для любого хоста зоны

- **WHEN** из LAN выполняют
  `curl -sS -o /dev/null -w '%{http_code} %{redirect_url}\n' --resolve foo.homelab.rupreht.ru:80:192.168.88.214 http://foo.homelab.rupreht.ru/x`
- **THEN** вывод — `301 https://foo.homelab.rupreht.ru:443/x`
  (Envoy добавляет явный `:443`)

### Requirement: Публикуется только raspisatr

По HTTPS на wildcard-listener'ах SHALL обслуживаться только явно
замаршрутизированный `raspisatr.homelab.rupreht.ru` (пути `/app*`, `/static*`,
`/calendar/*`, `/arrival/*`, `/cancel/*`, `/media/*`); все прочие хосты зоны и
пути `/internal/*`, `/healthz`, `/metrics` SHALL возвращать `404`.

#### Scenario: Неизвестный хост получает 404 по HTTPS

- **WHEN** из LAN выполняют
  `curl -sS -k -o /dev/null -w '%{http_code}\n' --resolve foo.homelab.rupreht.ru:443:192.168.88.214 https://foo.homelab.rupreht.ru/`
- **THEN** вывод — `404`

#### Scenario: Внутренние пути не публикуются

- **WHEN** из LAN выполняют
  `curl -sS -k -o /dev/null -w '%{http_code}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/internal/health`
  и с тем же `--resolve` запрашивают `/healthz` и `/metrics`
- **THEN** все три ответа — `404`

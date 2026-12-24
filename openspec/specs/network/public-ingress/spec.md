# network/public-ingress Specification

## Purpose

Публичный вход из интернета в кластер — только для raspisatr, IdP и Grafana на
wildcard-зоне `*.homelab.rupreht.ru` (changes `raspisatr-public-ingress` и
`open-external-grafana-sso`, 24.12.2026): MikroTik публикует WAN :80/:443 на
LB-IP `192.168.88.214` (Cilium Gateway `public-gateway`, ns `gateway-system`,
Application `gateway-api`), DNS-записи зоны `rupreht.ru` — в Cloudflare в режиме
DNS only, TLS — Let's Encrypt (wildcard `*.homelab.rupreht.ru`, DNS-01). LAN DNS
MikroTik резолвит публичные имена в `.214`; `/admin` Keycloak и `/admin*`
Grafana с публичных адресов закрыты (403); `*.homelab.lan`, LB-IP `.211`/`.212`/
`.213`, Kubernetes API 6443 и прочие порты из WAN недоступны.

## Requirements

### Requirement: Сертификат Let's Encrypt для raspisatr

`https://raspisatr.homelab.rupreht.ru`, `https://sso.homelab.rupreht.ru`,
`https://grafana.homelab.rupreht.ru` и любой хост `*.homelab.rupreht.ru` SHALL
отдаваться с действующим сертификатом Let's Encrypt (prod) через cert-manager
(DNS-01 Cloudflare, зона `rupreht.ru`) с SAN `*.homelab.rupreht.ru`.
Certificate `raspisatr-tls` (`gateway-system`) SHALL быть описан в git
(`k8s/gateway-api/tls/letsencrypt.yaml`) и продлеваться автоматически.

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
  `curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' https://raspisatr.homelab.rupreht.ru/app/login`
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

Gateway `public-gateway` (ns `gateway-system`) SHALL обслуживать listener'ы :80 и
:443 с hostname `*.homelab.rupreht.ru` (TLS — Secret `raspisatr-tls`); любой хост
зоны по HTTP SHALL получать `301` на тот же URL со схемой `https`
(HTTPRoute `public-http-redirect` в `gateway-system`).

#### Scenario: Wildcard-сертификат отдаётся на произвольный хост

- **WHEN** с внешнего хоста выполняют
  `echo | openssl s_client -connect sso.homelab.rupreht.ru:443 -servername foo.homelab.rupreht.ru 2>/dev/null | openssl x509 -noout -issuer -ext subjectAltName`
- **THEN** `issuer` содержит `Let's Encrypt`, а `subjectAltName` —
  `DNS:*.homelab.rupreht.ru`

#### Scenario: Редирект HTTP → HTTPS для любого хоста зоны

- **WHEN** из LAN выполняют
  `curl -sS -o /dev/null -w '%{http_code} %{redirect_url}\n' --resolve foo.homelab.rupreht.ru:80:192.168.88.214 http://foo.homelab.rupreht.ru/x`
- **THEN** вывод — `301 https://foo.homelab.rupreht.ru:443/x`
  (Envoy добавляет явный `:443`)

### Requirement: Публичный Gateway называется public-gateway и принадлежит gateway-api

Gateway с LB-IP `192.168.88.214` SHALL называться `public-gateway` (namespace
`gateway-system`) и управляться Argo CD Application `gateway-api`
(`k8s/gateway-api/public-gateway.yaml`), а не Application `raspisatr`; TLS
(`k8s/gateway-api/tls/letsencrypt.yaml`) и HTTPRoute `public-http-redirect`
SHALL лежать в `gateway-api`; все HTTPRoute приложений SHALL ссылаться на
parentRef `public-gateway`.

#### Scenario: Gateway и Application на месте

- **WHEN** выполняют
  `kubectl -n gateway-system get gateway public-gateway -o jsonpath='{.status.addresses[0].value}{" "}{.status.conditions[?(@.type=="Programmed")].status}'`
  и `kubectl -n argocd get application gateway-api -o jsonpath='{.spec.source.path}'`
- **THEN** вывод — `192.168.88.214 True` и `k8s/gateway-api`; Gateway
  `raspisatr-gateway` отсутствует (`NotFound`)

#### Scenario: raspisatr больше не владеет Gateway

- **WHEN** выполняют `rg -n 'raspisatr-gateway' k8s/ apps/` и
  `kubectl -n argocd get application raspisatr -o jsonpath='{range .status.resources[*]}{.kind}/{.name}{" "}{end}'`
- **THEN** поиск пуст, а среди ресурсов Application `raspisatr` нет `Gateway/*`
  и `Certificate/*` (остались `HTTPRoute/raspisatr-webui`,
  `HTTPRoute/raspisatr-api` и ресурсы dev-raspisatr)

#### Scenario: Маршруты привязаны к public-gateway

- **WHEN** выполняют
  `kubectl -n keycloak get httproute keycloak-public -o jsonpath='{.spec.parentRefs[0].name}'`,
  `kubectl -n monitoring get httproute grafana-external -o jsonpath='{.spec.parentRefs[0].name}'`,
  `kubectl -n dev-raspisatr get httproute raspisatr-webui -o jsonpath='{.spec.parentRefs[0].name}'`
  и `kubectl -n gateway-system get httproute public-http-redirect -o jsonpath='{.spec.parentRefs[0].name}'`
- **THEN** все четыре вывода — `public-gateway`, а HTTPRoute в статусе
  `Accepted=True ResolvedRefs=True`

### Requirement: Публикация IdP и Grafana через публичный Gateway `.214`

Gateway `public-gateway` (LB-IP `192.168.88.214`, wildcard-listener'ы
`*.homelab.rupreht.ru`, TLS `raspisatr-tls` Let's Encrypt) SHALL маршрутизировать
`sso.homelab.rupreht.ru` → `keycloak/keycloak-http:80` и
`grafana.homelab.rupreht.ru` → `monitoring/grafana:80` через HTTPRoute в
namespace сервисов; `allowedRoutes` SHALL пускать `gateway-system`,
`dev-raspisatr`, `monitoring`, `keycloak`.

#### Scenario: HTTPRoute и allowedRoutes на месте

- **WHEN** выполняют
  `kubectl -n keycloak get httproute keycloak-public -o jsonpath='{.spec.hostnames[0]}{" "}{.spec.rules[0].backendRefs[0].name}'`
  и
  `kubectl -n monitoring get httproute grafana-external -o jsonpath='{.spec.hostnames[0]}{" "}{.spec.rules[0].backendRefs[0].name}'`
  и `kubectl -n gateway-system get gateway public-gateway -o jsonpath='{.spec.listeners[0].allowedRoutes.namespaces.selector}'`
- **THEN** выводы — `sso.homelab.rupreht.ru keycloak-http` и
  `grafana.homelab.rupreht.ru grafana`, а селектор содержит
  `kubernetes.io/metadata.name` с `In`
  `[gateway-system, dev-raspisatr, monitoring, keycloak]`

#### Scenario: Публичный discovery IdP из интернета

- **WHEN** с внешнего хоста (не LAN) выполняют
  `curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration`
- **THEN** вывод — `200 0` (сертификат Let's Encrypt проверен без `-k`), а
  `curl -sS https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration | jq -r .issuer` — `https://sso.homelab.rupreht.ru/realms/homelab` (OIDC-пути `/realms/...` и корень Grafana доступны из интернета и из LAN)

#### Scenario: Публичная Grafana из интернета

- **WHEN** с внешнего хоста (не LAN) выполняют
  `curl -sS -o /dev/null -w '%{http_code}\n' https://grafana.homelab.rupreht.ru/`
  и `curl -sS -o /dev/null -w '%{http_code} %{redirect_url}\n' http://grafana.homelab.rupreht.ru/`
- **THEN** первый вывод — `302` (редирект на `/login`), второй — `301 https://grafana.homelab.rupreht.ru:443/`

#### Scenario: Сертификат на публичных именах — Let's Encrypt

- **WHEN** выполняют
  `echo | openssl s_client -connect 192.168.88.214:443 -servername sso.homelab.rupreht.ru 2>/dev/null | openssl x509 -noout -issuer -ext subjectAltName`
  и то же с `-servername grafana.homelab.rupreht.ru`
- **THEN** в обоих случаях `issuer` содержит `Let's Encrypt`, а
  `subjectAltName` — `DNS:*.homelab.rupreht.ru`

#### Scenario: LAN-доступ по публичным именам без hairpin

- **WHEN** на ноде выполняют `getent hosts sso.homelab.rupreht.ru` и
  `getent hosts grafana.homelab.rupreht.ru`, затем
  `curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration`
- **THEN** оба имени резолвятся в `192.168.88.214`, ответ — `200 0`

### Requirement: LAN DNS для публичных имён IdP и Grafana

MikroTik SHALL содержать static A-записи `sso.homelab.rupreht.ru` и
`grafana.homelab.rupreht.ru` → `192.168.88.214` (идемпотентные `.rsc`), чтобы
LAN-клиенты, ноды и поды (CoreDNS форвардит на `192.168.88.1`) ходили на
публичные имена без WAN-hairpin; публичный DNS и правила NAT/forward MikroTik
SHALL оставаться без изменений.

#### Scenario: Static DNS-записи созданы и идемпотентны

- **WHEN** на MikroTik выполняют
  `/ip/dns/static/print where name~"homelab.rupreht.ru"` и повторно импортируют
  `mikrotik/dns-static-sso.rsc` и `mikrotik/dns-static-grafana-public.rsc`
- **THEN** есть записи `sso.homelab.rupreht.ru` и `grafana.homelab.rupreht.ru`
  с адресом `192.168.88.214`, повторный импорт выводит `already present`

#### Scenario: Новых WAN-правил нет

- **WHEN** на MikroTik выполняют
  `/ip/firewall/nat/print where comment~"public ingress"` и
  `/ip/firewall/filter/print where comment~"public ingress"`
- **THEN** по-прежнему 2 dst-nat и 2 forward accept только для
  `192.168.88.214` на портах 80 и 443; других адресов/портов нет

### Requirement: Публикуются только raspisatr, IdP и Grafana

По HTTPS на wildcard-listener'ах `.214` SHALL обслуживаться только
`raspisatr.homelab.rupreht.ru`, `sso.homelab.rupreht.ru` и
`grafana.homelab.rupreht.ru`; прочие хосты зоны SHALL возвращать `404`, а
`/admin` и `/admin/...` Keycloak и `/admin*` Grafana с публичных адресов SHALL
возвращать `403`; Alertmanager, Hubble UI, Argo CD UI и Kubernetes API
(`192.168.88.2:6443`) SHALL оставаться недоступны из WAN.

#### Scenario: Неизвестный хост получает 404

- **WHEN** из LAN выполняют
  `curl -sS -k -o /dev/null -w '%{http_code}\n' --resolve foo.homelab.rupreht.ru:443:192.168.88.214 https://foo.homelab.rupreht.ru/`
- **THEN** вывод — `404`

#### Scenario: Консоль администратора IdP закрыта снаружи

- **WHEN** с внешнего хоста (не LAN) выполняют
  `curl -sS -o /dev/null -w '%{http_code}\n' https://sso.homelab.rupreht.ru/admin/`
- **THEN** вывод — `403`, а для `/realms/homelab/.well-known/openid-configuration` — `200`

#### Scenario: Server-admin Grafana закрыт снаружи

- **WHEN** с внешнего хоста (не LAN) выполняют
  `curl -sS -o /dev/null -w '%{http_code}\n' https://grafana.homelab.rupreht.ru/admin/users`
- **THEN** вывод — `403`; из LAN `curl -sk -o /dev/null -w '%{http_code}' https://grafana.homelab.lan/admin/users` — не `403`

#### Scenario: Остальные сервисы и API из WAN закрыты

- **WHEN** с внешнего хоста выполняют
  `curl -m 5 -o /dev/null -w '%{http_code}' --resolve kube:6443:192.168.88.2 https://kube:6443/livez`,
  `curl -m 5 -o /dev/null -w '%{http_code}' https://alertmanager.homelab.rupreht.ru/` и
  `curl -m 5 -o /dev/null -w '%{http_code}' https://argocd.homelab.rupreht.ru/`
- **THEN** все три завершаются без соединения (`000`/timeout/`404`), а не `200`

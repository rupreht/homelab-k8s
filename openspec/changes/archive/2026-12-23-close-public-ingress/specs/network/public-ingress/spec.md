# Spec Delta

## Purpose

Публичный WAN-вход в кластер через MikroTik закрыт (решение оператора
23.12.2026): кластерные объекты `public-gateway` сохранены, но правила dst-nat и
forward accept для WAN:443 → `192.168.88.220:443` на MikroTik удалены. Доступ к
IdP остаётся только из LAN (`https://sso.homelab.lan`).

## REMOVED Requirements

### Requirement: Публичный вход через выделенный LB-IP шлюза

**Reason**: WAN-доступ к `sso.homelab.rupreht.ru` закрыт по решению оператора 23.12.2026: MikroTik не публикует 443 из интернета; кластерные объекты `public-gateway` (LB-IP `.220`) сохранены, но снаружи недоступны.

**Migration**: Заменено требованием «WAN-доступ к публичному Gateway закрыт на MikroTik» (ниже); LAN-доступ к IdP остаётся по `https://sso.homelab.lan`.

### Requirement: TLS-сертификаты Let's Encrypt на публичном Gateway

**Reason**: публичный WAN-вход снят; сертификат Let's Encrypt (`sso-homelab-rupreht-ru`) и ClusterIssuer'ы сохранены в кластере, но больше не являются внешним контрактом.

**Migration**: нет — внешние OIDC-клиенты используют LAN-hostname `https://sso.homelab.lan` (сертификат `homelab-ca`).

### Requirement: Маршрутизация по hostname до Keycloak

**Reason**: публичный hostname `sso.homelab.rupreht.ru` из WAN не обслуживается; HTTPRoute `keycloak-public` сохранён в кластере без внешней публикации.

**Migration**: нет — LAN-доступ к IdP описан в `access/developer-access` и `network/private-cluster-network`.

## ADDED Requirements

### Requirement: WAN-доступ к публичному Gateway закрыт на MikroTik

MikroTik SHALL NOT содержать правил dst-nat `<WAN-IP>:443 → 192.168.88.220:443` и
forward accept на `.220:443`; запросы к `sso.homelab.rupreht.ru` из интернета SHALL
быть недоступны. Кластерные объекты `public-gateway` (Gateway `.220`, HTTPRoute
`keycloak-public`, Certificate `sso-homelab-rupreht-ru`) SHALL сохраняться, а
LAN-доступ `https://sso.homelab.lan` SHALL оставаться без изменений.

#### Scenario: Внешний клиент не достигает публичного Gateway

- **WHEN** с внешнего хоста (не LAN) выполняют `curl -m 5 -o /dev/null -w '%{http_code}' https://sso.homelab.rupreht.ru/`
- **THEN** соединение не устанавливается (`000` / timeout), а не `200`

#### Scenario: На MikroTik нет правил публичного входа

- **WHEN** на MikroTik выполняют `/ip/firewall/nat/print where comment~"public ingress"` и `/ip/firewall/filter/print where comment~"public ingress"`
- **THEN** оба вывода пусты; в `/ip/firewall/nat/print` остаются только `redirect dns-query` и `defconf: masquerade`

#### Scenario: Кластерные объекты public-gateway сохранены

- **WHEN** выполняют `kubectl -n public-gateway get gateway public-gateway -o jsonpath='{.status.addresses[0].value}'` и `kubectl -n public-gateway get httproute keycloak-public -o jsonpath='{range .status.parents[*].conditions[*]}{.type}={.status} {end}'`
- **THEN** Gateway отдаёт `192.168.88.220` (`Programmed=True`), HTTPRoute — `Accepted=True ResolvedRefs=True`

#### Scenario: LAN-доступ к IdP не изменился

- **WHEN** из LAN выполняют `curl -sk -o /dev/null -w '%{http_code}' --resolve sso.homelab.lan:443:192.168.88.211 https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration`
- **THEN** возвращается `200`

# network/public-ingress Specification

## Purpose

Публичный вход из интернета в кластер: MikroTik принимает внешний TCP/443 на
свой WAN-адрес и направляет его на выделенный LB-IP публичного Cilium Gateway,
который терминирует TLS Let's Encrypt и маршрутизирует запросы по hostname до
сервисов кластера.

## Requirements

### Requirement: LAN-доступ Keycloak не меняется

LAN-вход `https://sso.homelab.lan` (LB-IP `192.168.88.211`, TLS от `homelab-ca`)
SHALL остаться без изменений после включения публичного входа: те же адреса, тот же
сертификат, тот же путь к backend'у.

#### Scenario: LAN-доступ работает после включения public ingress

- **WHEN** из LAN выполняют `curl -fsS -o /dev/null -w '%{http_code}' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration` и `openssl s_client -connect sso.homelab.lan:443 </dev/null 2>/dev/null | openssl x509 -noout -issuer`
- **THEN** возвращается `200`, issuer содержит `homelab-ca` (не Let's Encrypt)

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

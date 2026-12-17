# network/public-ingress Specification

## Purpose

Публичный вход из интернета в кластер: MikroTik принимает внешний TCP/443 на
свой WAN-адрес и направляет его на выделенный LB-IP публичного Cilium Gateway,
который терминирует TLS Let's Encrypt и маршрутизирует запросы по hostname до
сервисов кластера.

## Requirements

### Requirement: Публичный вход через выделенный LB-IP шлюза

Публичный HTTP/HTTPS-вход сервисов SHALL проходить только через один выделенный
LB-IP публичного Gateway из пула `192.168.88.200–240` (`<gateway-lb-ip>`),
анонсируемый в MikroTik по BGP; прочие адреса пула из WAN недоступны. MikroTik
SHALL выполнять dst-nat `<WAN-IP>:443 → <gateway-lb-ip>:443` и разрешать forward
только на этот адрес и порт. Исключение — Kubernetes API: отдельное правило на
порту 6443 (capability `network/kube-api-public-ingress`).

#### Scenario: Внешний клиент достигает Gateway

- **WHEN** с внешнего хоста (не LAN) выполняют `curl -sko /dev/null -w '%{http_code}' https://sso.homelab.rupreht.ru/`
- **THEN** возвращается `200` (или код ответа backend'а для `/`), соединение не висит до таймаута

#### Scenario: Остальной LB-пул из WAN закрыт

- **WHEN** с внешнего хоста выполняют `curl -m 5 -o /dev/null https://192.168.88.211/` (LAN-адрес Keycloak) напрямую по WAN-адресу MikroTik, не через dst-nat
- **THEN** соединение не устанавливается (timeout или refuse), порт для других LB-адресов пула из WAN не открыт

#### Scenario: Исключение для Kubernetes API не открывает порт 443 на VIP

- **WHEN** с внешнего хоста выполняют `curl -m 5 -o /dev/null https://192.168.88.2/` (443 на VIP API-сервера) и `curl -sS -o /dev/null -w '%{http_code}' https://kube.homelab.rupreht.ru:6443/livez`
- **THEN** порт 443 на VIP из WAN недоступен (timeout или refuse), а `6443` возвращает `200`

### Requirement: TLS-сертификаты Let's Encrypt на публичном Gateway

Публичный Gateway SHALL терминировать TLS сертификатом от Let's Encrypt для
публичного hostname Keycloak (placeholder `sso.homelab.rupreht.ru`), выданным и
продлеваемым автоматически; браузер и OIDC-клиенты SHALL доверять сертификату
без установки дополнительного CA.

#### Scenario: Сертификат выдан публичным CA

- **WHEN** выполняют `echo | openssl s_client -connect sso.homelab.rupreht.ru:443 -servername sso.homelab.rupreht.ru 2>/dev/null | openssl x509 -noout -issuer -dates`
- **THEN** issuer содержит Let's Encrypt, а `notAfter` — в пределах срока действия сертификата (не просрочен)

#### Scenario: Сертификат продлевается автоматически

- **WHEN** проверяют Secret сертификата в кластере (`kubectl -n <gateway-ns> get secret <cert-secret> -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -enddate`) менее чем за 30 дней до `notAfter`
- **THEN** сертификат уже продлён (issuer Let's Encrypt, новый срок действия), ручное вмешательство не требуется

### Requirement: Маршрутизация по hostname до Keycloak

Публичный hostname SHALL маршрутизироваться HTTPRoute'ом до существующего
Service `keycloak-http` (тот же IdP, что и LAN-вход); другие hostname на этом
Gateway не обрабатываются.

#### Scenario: Discovery-документ доступен по публичному hostname

- **WHEN** с внешнего хоста выполняют `curl -fsS https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration`
- **THEN** возвращается `200` с JSON realm `homelab` (поле `issuer` — LAN-hostname Keycloak `https://sso.homelab.lan/realms/homelab`: Keycloak настроен на LAN-hostname, публичный issuer — отдельный change)

#### Scenario: Чужой Host отклоняется

- **WHEN** с внешнего хоста выполняют `curl -sk -o /dev/null -w '%{http_code}' https://<gateway-lb-ip>/ -H 'Host: чужой.example'` (или `--resolve`)
- **THEN** возвращается `404` (маршрут не найден), запрос до backend'а не доходит

### Requirement: LAN-доступ Keycloak не меняется

LAN-вход `https://sso.homelab.lan` (LB-IP `192.168.88.211`, TLS от `homelab-ca`)
SHALL остаться без изменений после включения публичного входа: те же адреса, тот же
сертификат, тот же путь к backend'у.

#### Scenario: LAN-доступ работает после включения public ingress

- **WHEN** из LAN выполняют `curl -fsS -o /dev/null -w '%{http_code}' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration` и `openssl s_client -connect sso.homelab.lan:443 </dev/null 2>/dev/null | openssl x509 -noout -issuer`
- **THEN** возвращается `200`, issuer содержит `homelab-ca` (не Let's Encrypt)

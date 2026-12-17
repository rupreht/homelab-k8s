# Spec Delta

## MODIFIED Requirements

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

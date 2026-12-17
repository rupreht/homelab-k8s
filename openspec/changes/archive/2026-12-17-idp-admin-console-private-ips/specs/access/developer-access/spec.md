# Spec Delta

## Purpose

Даёт разработчикам лаборатории вход в Kubernetes по OIDC-токену IdP и личный изолированный namespace с квотами, а администратору — воспроизводимое из git заведение тенантов и разбор инцидентов по журналам входа и аудита.

## MODIFIED Requirements

### Requirement: Консоль администратора IdP недоступна с публичного адреса

Публичный адрес IdP `https://sso.homelab.lan` SHALL обслуживать консоль администратора и Admin REST API по пути `/admin` только для источников из приватных диапазонов (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `127.0.0.0/8`, `fc00::/7`, `fe80::/10`, `::1/128`); запросы к `/admin` и `/admin/...` с остальных адресов SHALL получать `403`, а OIDC-пути `/realms/...` SHALL оставаться доступными всем источникам.

#### Scenario: Консоль и Admin REST API закрыты с публичного адреса

- **WHEN** запрос к `https://sso.homelab.lan/admin/` или `https://sso.homelab.lan/admin/realms/homelab/events` выполняют с IP-адреса вне приватных диапазонов (например, публичный адрес клиента)
- **THEN** Gateway отвечает `403` (не `200` и не `302`)

#### Scenario: Доступ к консоли и Admin REST API из приватной сети сохранён

- **WHEN** с ноутбука в LAN (`192.168.88.0/24`) выполняют `curl -sk -o /dev/null -w '%{http_code}' https://sso.homelab.lan/admin/` и `curl -sk -o /dev/null -w '%{http_code}' https://sso.homelab.lan/admin/realms/homelab/events`
- **THEN** первая команда печатает `302` (редирект Keycloak на вход в консоль), вторая — `401` (Admin REST API доступен без токена только как `401`), а не `403` и не `404`

#### Scenario: OIDC-вход и discovery не затронуты

- **WHEN** выполняют `curl -fsS -o /dev/null -w '%{http_code}' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration` и `curl -fsS -o /dev/null -w '%{http_code}' https://sso.homelab.lan/realms/homelab/account/`
- **THEN** обе команды печатают `200`, а браузер разработчика открывает форму входа IdP

#### Scenario: Администратор сохраняет внутренний доступ к Admin REST API

- **WHEN** администратор выполняет `kubectl -n keycloak port-forward svc/keycloak-http 18080:80` и затем `curl -sS -H 'Host: sso.homelab.lan' -o /dev/null -w '%{http_code}' http://127.0.0.1:18080/admin/realms/homelab/events`
- **THEN** команда печатает `401` (Admin REST API доступен, требуется токен), а не `403` и не `404`

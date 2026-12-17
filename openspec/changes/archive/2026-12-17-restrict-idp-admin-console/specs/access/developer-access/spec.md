# Spec Delta

## Purpose

Даёт разработчикам лаборатории вход в Kubernetes по OIDC-токену IdP и личный изолированный namespace с квотами, а администратору — воспроизводимое из git заведение тенантов и разбор инцидентов по журналам входа и аудита.

## ADDED Requirements

### Requirement: Консоль администратора IdP недоступна с публичного адреса

Публичный адрес IdP `https://sso.homelab.lan` SHALL не обслуживать консоль администратора и Admin REST API по пути `/admin`: запросы к `/admin` и `/admin/...` SHALL завершаться кодом `404`, при этом OIDC-пути `/realms/...` SHALL продолжать отвечать, а администратор SHALL сохранять доступ к Admin REST API через port-forward в namespace `keycloak`.

#### Scenario: Консоль и Admin REST API закрыты с публичного адреса

- **WHEN** с ноутбука в LAN выполняют `curl -sk -o /dev/null -w '%{http_code}' https://sso.homelab.lan/admin/` и `curl -sk -o /dev/null -w '%{http_code}' https://sso.homelab.lan/admin/realms/homelab/events`
- **THEN** обе команды печатают `404` (не `200` и не `302`)

#### Scenario: OIDC-вход и discovery не затронуты

- **WHEN** выполняют `curl -fsS -o /dev/null -w '%{http_code}' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration` и `curl -fsS -o /dev/null -w '%{http_code}' https://sso.homelab.lan/realms/homelab/account/`
- **THEN** обе команды печатают `200`, а браузер разработчика открывает форму входа IdP

#### Scenario: Администратор сохраняет внутренний доступ к Admin REST API

- **WHEN** администратор выполняет `kubectl -n keycloak port-forward svc/keycloak-http 18080:80` и затем `curl -sS -H 'Host: sso.homelab.lan' -o /dev/null -w '%{http_code}' http://127.0.0.1:18080/admin/realms/homelab/events`
- **THEN** команда печатает `401` (Admin REST API доступен, требуется токен), а не `404`

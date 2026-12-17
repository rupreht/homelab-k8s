# Proposal: Доступ к консоли администратора IdP только из приватных сетей

## Why

Предыдущее изменение `restrict-idp-admin-console` закрыло `/admin` для всех, включая оператора из LAN — администратор потерял доступ к консоли и Admin REST API. Нужно вернуть доступ из приватных диапазонов (RFC1918 и аналоги IPv6), не открывая `/admin` для публичных адресов.

## What Changes

- Правило HTTPRoute `keycloak` для `/admin` с `URLRewrite` убирается: маршрут снова обслуживает `/` в Keycloak.
- Добавляется `CiliumClusterwideNetworkPolicy` на `reserved:ingress`: путь `/admin` разрешён только источникам из `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `127.0.0.0/8`, `fc00::/7`, `fe80::/10`, `::1/128`; остальным источникам доступны только пути вне `/admin` (ответ `403` на `/admin`).
- OIDC-пути (`/realms/...`), discovery и форма входа остаются доступны всем клиентам Gateway без ограничений.
- Обновляются README `k8s/keycloak`, `docs/plan.md`, `docs/versions.md` и спецификация `access/developer-access`.

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `access/developer-access`: требование о недоступности консоли администратора IdP с публичного адреса уточняется — `/admin` возвращает `403` только для публичных источников и остаётся доступен из приватных сетей (IPv4 RFC1918 и IPv6 ULA/link-local/loopback).

## Impact

- `k8s/keycloak/values.yaml` — удаление правила `/admin` из `httpRoute.rules`.
- `k8s/keycloak/ciliumnetworkpolicy-admin-private.yaml` — новая `CiliumClusterwideNetworkPolicy`.
- `k8s/keycloak/README.md`, `docs/plan.md`, `docs/versions.md`.
- Живой кластер: HTTPRoute `keycloak` и `CiliumClusterwideNetworkPolicy keycloak-admin-private-only`; LB-IP `192.168.88.211`, DNS и TLS не меняются.

## Вне области

- Изменение TLS, DNS, LB-IP, Gateway listeners и realm/клиентов Keycloak.
- Аутентификация и роли администраторов Keycloak.
- Отдельный административный hostname/порт и `--hostname-admin`.
- Настройка MikroTik NAT/firewall и защита от сценария, где WAN-трафик SNAT-ится в приватный адрес.
- Ограничение доступа к `/admin` для IPv6-клиентов сверх перечисленных приватных диапазонов.

# Spec Delta

## ADDED Requirements

### Requirement: Keycloak закрепляет hostname https://sso.homelab.lan

Keycloak SHALL запускаться с фиксированным `--hostname=https://sso.homelab.lan` (и MUST NOT использовать `--hostname-strict=false`); issuer OIDC SHALL быть `https://sso.homelab.lan/realms/homelab` и MUST NOT зависеть от заголовков Host/Forwarded. Причина: публичный вход `sso.homelab.rupreht.ru` удалён 23.12.2026, единственный вход — LAN `https://sso.homelab.lan`.

#### Scenario: Аргументы Deployment фиксируют hostname

- **WHEN** выполняют `kubectl -n keycloak get deploy keycloak -o jsonpath='{.spec.template.spec.containers[0].args}'`
- **THEN** вывод содержит `--hostname=https://sso.homelab.lan` и не содержит `--hostname-strict=false`

#### Scenario: Discovery отдаёт LAN-issuer

- **WHEN** выполняют `curl -sk https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration | jq -r .issuer`
- **THEN** возвращается `https://sso.homelab.lan/realms/homelab`

#### Scenario: OIDC-редирект Argo CD ведёт на LAN-hostname

- **WHEN** выполняют `curl -s -o /dev/null -D - --resolve argocd.homelab.lan:443:192.168.88.213 https://argocd.homelab.lan/auth/login | rg -i '^location'`
- **THEN** возвращается `303` с `Location: https://sso.homelab.lan/realms/homelab/protocol/openid-connect/auth?...client_id=argocd...`

## MODIFIED Requirements

### Requirement: Конфигурация OIDC воспроизводима, секрет вне git

Конфигурация входа Grafana SHALL быть воспроизводимой из репозитория: клиент
`grafana` и группа `grafana-users` описаны в realm-файле и применены в живом
realm; секция `[auth.generic_oauth]` SHALL задаваться в `Grafana` CR и попадать
в ConfigMap `monitoring/grafana-ini`; клиентский секрет SHALL храниться только в
Secret кластера (`grafana-oauth`), а CA для TLS монтироваться из
`k8s/keycloak/tls/letsencrypt-root-x1.crt`.

#### Scenario: В git нет клиентского секрета

- **WHEN** выполняют
  `rg -n 'client_secret\s*=\s*\S' k8s/monitoring/grafana.yaml k8s/monitoring/kube-prometheus-stack-values.yaml`
  и `rg -n 'GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET' k8s/monitoring/grafana.yaml k8s/monitoring/kube-prometheus-stack-values.yaml`
- **THEN** обе команды не находят совпадений (в манифестах только ссылка на
  Secret, без значения)

#### Scenario: Конфигурация Grafana и Secret на месте

- **WHEN** выполняют
  `kubectl -n monitoring get cm grafana-ini -o jsonpath='{.data.grafana\.ini}' | rg -A25 '\[auth.generic_oauth\]'`
  и `kubectl -n monitoring get secret grafana-oauth -o jsonpath='{.data.GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET}' | wc -c`
- **THEN** вывод конфигурации содержит `enabled = true`, `client_id = grafana`,
  `role_attribute_strict = true`,
  `tls_client_ca = /etc/grafana/certs/letsencrypt-root-x1.crt`,
  `root_url = https://grafana.homelab.rupreht.ru/`,
  `auth_url = https://sso.homelab.rupreht.ru/realms/homelab/protocol/openid-connect/auth`
  и не содержит `tls_skip_verify_insecure = true`, а длина значения Secret'а больше нуля

#### Scenario: Клиент и группа есть в realm

- **WHEN** выполняют
  `curl -fsS -H "Authorization: Bearer $ADMIN_TOKEN" https://sso.homelab.rupreht.ru/admin/realms/homelab/clients?clientId=grafana`
  и `curl -fsS -H "Authorization: Bearer $ADMIN_TOKEN" https://sso.homelab.rupreht.ru/admin/realms/homelab/groups?search=grafana-users`
- **THEN** первый ответ содержит клиент `"clientId":"grafana"` с
  `"publicClient":false`, `"redirectUris"` включающими
  `https://grafana.homelab.rupreht.ru/login/generic_oauth` (и post-logout URI
  `https://grafana.homelab.rupreht.ru/*`), второй — группу `"name":"grafana-users"`

### Requirement: Локальный администратор Grafana сохраняется как break-glass

Локальная учётная запись администратора Grafana SHALL оставаться работоспособной
независимо от доступности Keycloak — вход по логину/паролю и Admin API;
учётные данные SHALL храниться в Secret `monitoring/grafana-admin-credentials`
(ключи `GF_SECURITY_ADMIN_USER`/`GF_SECURITY_ADMIN_PASSWORD`), создаваемом
вручную до применения `Grafana` CR.

#### Scenario: Basic auth администратора работает при включённом OIDC

- **WHEN** выполняют
  `curl -sk -u admin:<admin-password> -o /dev/null -w '%{http_code}' https://grafana.homelab.lan/api/user`
- **THEN** ответ `200`, а
  `curl -sk -u admin:<admin-password> https://grafana.homelab.lan/api/user`
  возвращает `"login":"admin"` и `"isGrafanaAdmin":true`

#### Scenario: Пароль break-glass не перегенерирован оператором

- **WHEN** сравнивают
  `kubectl -n monitoring get secret grafana-admin-credentials -o jsonpath='{.data.GF_SECURITY_ADMIN_PASSWORD}' | base64 -d | shasum -a 256`
  со значением из `kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d | shasum -a 256`
- **THEN** хеши совпадают (пароль перенесён из прежнего Secret'а, а не сгенерирован заново)

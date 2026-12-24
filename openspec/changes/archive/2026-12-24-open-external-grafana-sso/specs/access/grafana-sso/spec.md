# Spec Delta

## MODIFIED Requirements

### Requirement: Вход в Grafana по OIDC через Keycloak

Grafana SHALL аутентифицировать пользователей через Keycloak realm `homelab`
(issuer `https://sso.homelab.rupreht.ru/realms/homelab`, клиент `grafana`,
Authorization Code flow), а TLS-соединения к IdP SHALL проверяться по
корневому сертификату Let's Encrypt ISRG Root X1
(`/etc/grafana/certs/letsencrypt-root-x1.crt`) без отключения проверки
сертификата; публичный адрес Grafana — `https://grafana.homelab.rupreht.ru`.

#### Scenario: Страница входа перенаправляет на Keycloak

- **WHEN** выполняют
  `curl -sS -k -o /dev/null -w '%{http_code} %{redirect_url}' https://grafana.homelab.rupreht.ru/login/generic_oauth`
- **THEN** ответ начинается с `302`, а `redirect_url` указывает на
  `https://sso.homelab.rupreht.ru/realms/homelab/protocol/openid-connect/auth` и
  содержит `client_id=grafana` и
  `redirect_uri=https%3A%2F%2Fgrafana.homelab.rupreht.ru%2Flogin%2Fgeneric_oauth`

#### Scenario: Пользователь Keycloak входит в Grafana

- **WHEN** пользователь `gv-test` из группы `grafana-users` проходит вход через
  форму Keycloak (Authorization Code) с браузерными cookies по публичному адресу
- **THEN** Grafana открывает сессию, а
  `curl -sS -b <cookies> https://grafana.homelab.rupreht.ru/api/user` возвращает
  `"login":"gv-test"` и `"email":"gv-test@homelab.lan"`

### Requirement: Конфигурация OIDC воспроизводима, секрет вне git

Конфигурация входа Grafana SHALL быть воспроизводимой из репозитория: клиент
`grafana` и группа `grafana-users` описаны в realm-файле и применены в живом
realm; клиентский секрет SHALL храниться только в Secret кластера (в git
отсутствует); CA для TLS SHALL монтироваться из публичного ISRG Root X1
(`k8s/keycloak/tls/letsencrypt-root-x1.crt`).

#### Scenario: В git нет клиентского секрета

- **WHEN** выполняют
  `rg -n 'client_secret\s*=\s*\S' k8s/monitoring/kube-prometheus-stack-values.yaml`
  и `rg -n 'GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET\s*=\s*\S' k8s/`
- **THEN** обе команды не находят совпадений (в values и манифестах только
  ссылка на Secret, без значения)

#### Scenario: Конфигурация Grafana и Secret на месте

- **WHEN** выполняют
  `kubectl -n monitoring get cm grafana -o jsonpath='{.data.grafana\.ini}' | rg -A25 '\[auth.generic_oauth\]'`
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

### Requirement: Выход завершает сессию Keycloak

Выход из Grafana SHALL перенаправлять браузер на logout-endpoint Keycloak по
публичному адресу с возвратом на страницу входа публичной Grafana, завершая
сессию IdP.

#### Scenario: Logout ведёт в Keycloak

- **WHEN** после входа через Keycloak выполняют
  `curl -sS -b <cookies> -o /dev/null -w '%{http_code} %{redirect_url}' https://grafana.homelab.rupreht.ru/logout`
- **THEN** ответ начинается с `302`, а `redirect_url` указывает на
  `https://sso.homelab.rupreht.ru/realms/homelab/protocol/openid-connect/logout`
  с параметром
  `post_logout_redirect_uri=https%3A%2F%2Fgrafana.homelab.rupreht.ru%2Flogin`

## ADDED Requirements

### Requirement: Публичная Grafana закрывает server-admin снаружи

Server-admin пути Grafana (`/admin`, `/admin/...`) SHALL быть недоступны с
публичных адресов (`403` от Cilium L7-политики `keycloak-admin-private-only` на
`reserved:ingress`), оставаясь доступными из LAN; org-роли `Admin`/`Viewer`,
выдаваемые группами Keycloak, работают через публичный адрес.

#### Scenario: /admin Grafana с публичного адреса

- **WHEN** с внешнего хоста (не LAN) выполняют
  `curl -sS -o /dev/null -w '%{http_code}\n' https://grafana.homelab.rupreht.ru/admin/users`
- **THEN** вывод — `403`

#### Scenario: Обычные страницы Grafana доступны снаружи

- **WHEN** с внешнего хоста выполняют
  `curl -sS -o /dev/null -w '%{http_code}\n' https://grafana.homelab.rupreht.ru/login`
- **THEN** вывод — `200`, а `/api/user` без сессии — `401`

### Requirement: Brute-force protection realm включён

Realm `homelab` SHALL иметь включённую защиту от перебора паролей
(`bruteForceProtected: true`) в `k8s/keycloak/realm-homelab.json` и в живом
realm; политика паролей `length(12)` SHALL сохраняться.

#### Scenario: Защита от перебора в живом realm

- **WHEN** выполняют
  `curl -fsS -H "Authorization: Bearer $ADMIN_TOKEN" https://sso.homelab.rupreht.ru/admin/realms/homelab | jq '{bruteForceProtected, passwordPolicy}'`
- **THEN** вывод содержит `"bruteForceProtected": true` и `"passwordPolicy": "length(12)"`

#### Scenario: Настройка воспроизводима из git

- **WHEN** выполняют `jq '{bruteForceProtected, passwordPolicy}' k8s/keycloak/realm-homelab.json`
- **THEN** вывод — `{"bruteForceProtected": true, "passwordPolicy": "length(12)"}`

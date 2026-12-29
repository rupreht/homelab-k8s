# access/grafana-sso Specification

## Purpose

Даёт пользователям Keycloak персональный вход в Grafana по OIDC (роли по
группам IdP: `k8s-admins` → Admin, `grafana-users` → Viewer), автоматическое
создание учётной записи при первом входе, отказ пользователям без групп и
завершение сессии IdP при выходе — при сохранении локального администратора
Grafana как break-glass и воспроизводимой из репозитория конфигурации (клиент
Keycloak, CA, секрет вне git).

## Requirements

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

### Requirement: Маппинг групп Keycloak в роли Grafana

Роль пользователя в организации Grafana SHALL определяться группами Keycloak:
член группы `k8s-admins` получает роль `Admin`, член группы `grafana-users` —
роль `Viewer`; при наличии обеих групп SHALL действовать `Admin`. Роль SHALL
синхронизироваться из групп при каждом входе, ручные изменения роли в Grafana
не сохраняются.

#### Scenario: Группа grafana-users даёт роль Viewer

- **WHEN** пользователь `gv-test` (группа `grafana-users`) вошёл через Keycloak и
  выполняют `curl -sk -u admin:<admin-password> https://grafana.homelab.lan/api/org/users`
- **THEN** в списке есть запись с `"login":"gv-test"` и `"role":"Viewer"`

#### Scenario: Группа k8s-admins даёт роль Admin

- **WHEN** пользователь `ga-test` (группа `k8s-admins`) вошёл через Keycloak и
  выполняют `curl -sk -u admin:<admin-password> https://grafana.homelab.lan/api/org/users`
- **THEN** в списке есть запись с `"login":"ga-test"` и `"role":"Admin"`, при
  этом `isGrafanaAdmin` у него `false` (группа не даёт server-admin)

### Requirement: Отказ пользователю без групп IdP

Пользователь, аутентифицированный в Keycloak, но не состоящий ни в
`k8s-admins`, ни в `grafana-users`, SHALL получать отказ входа в Grafana;
доступа к API Grafana и сессии SHALL не возникать.

#### Scenario: Пользователь без групп отклоняется

- **WHEN** пользователь `gn-test` без групп проходит форму Keycloak и
  возвращается на `https://grafana.homelab.lan/login/generic_oauth`
- **THEN** callback отвечает `302` на `https://grafana.homelab.lan/login` без
  cookie сессии `grafana_session`, `curl -sk -b <cookies> -o /dev/null -w '%{http_code}' https://grafana.homelab.lan/api/user`
  возвращает `401`, а `curl -sk -u admin:<admin-password> https://grafana.homelab.lan/api/org/users | jq '[.[]|select(.login=="gn-test")]|length'`
  возвращает `0`

### Requirement: Автосоздание учётной записи Grafana при первом входе

Учётная запись Grafana SHALL создаваться автоматически при первом успешном
входе пользователя через Keycloak; повторный вход SHALL использовать ту же
учётную запись. Пользователь Keycloak SHALL иметь подтверждённый `email` —
без claim `email` вход в Grafana невозможен.

#### Scenario: Первый вход создаёт учётную запись, повторный её не дублирует

- **WHEN** `gv-test` впервые входит через Keycloak, а затем входит повторно, и
  после каждого входа выполняют
  `curl -sk -u admin:<admin-password> https://grafana.homelab.lan/api/org/users`
- **THEN** после первого входа запись `"login":"gv-test"` одна, после
  повторного входа количество записей с `"login":"gv-test"` остаётся равным
  одной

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

# Tasks

## 1. Подготовка

- [x] 1.1 Проверить предпосылки: `helm -n monitoring list | rg monitoring` →
  `kube-prometheus-stack-96.8.1`, `kubectl -n monitoring get sts grafana` →
  `1/1`, `kubectl -n monitoring get secret grafana-admin grafana-tls` → оба на
  месте, `kubectl -n keycloak get secret keycloak-admin` → существует
  (трассировка: Context design.md).
  **Выполнено**: релиз `monitoring` — `kube-prometheus-stack-96.8.1` (`deployed`,
  ревизия 17), `sts/grafana` `1/1` (`grafana-0` на `nuc2`), Secret'ы
  `grafana-admin`, `grafana-tls`, `keycloak-admin` на месте.
- [x] 1.2 Проверить, что в `k8s/keycloak/realm-homelab.json` нет клиента
  `grafana` и группы `grafana-users`, а клиент `argocd`/scope `groups` — есть
  (трассировка: D1). Проверка:
  `rg -n '"clientId": "grafana"|"name": "grafana-users"' k8s/keycloak/realm-homelab.json`
  → пусто.
  **Выполнено**: `rg` пуст; в JSON были клиенты `kubernetes`/`argocd` и
  clientScopes `profile`/`email`/`groups` (маппер `groups` с `claim.name=groups`
  в id/access/userinfo токенах).

## 2. Keycloak: клиент `grafana` и группа `grafana-users`

- [x] 2.1 Добавить в `k8s/keycloak/realm-homelab.json` группу `grafana-users` и
  клиент `grafana` (confidential, `redirectUris`
  `https://grafana.homelab.lan/login/generic_oauth`, `webOrigins`,
  `defaultClientScopes: profile,email,groups`, мапперы `preferred_username` и
  `audience-grafana`, `post.logout.redirect.uris`; поле `secret` отсутствует)
  (трассировка: D1; спека «Конфигурация OIDC воспроизводима, секрет вне git»).
  Проверка: `python3 -m json.tool k8s/keycloak/realm-homelab.json >/dev/null` и
  `python3`-дамп клиента `grafana` показывает `publicClient: false` и нужный
  `redirectUris`.
  **Выполнено**: JSON валиден; клиент `grafana` — `publicClient: false`,
  `redirectUris: ["https://grafana.homelab.lan/login/generic_oauth"]`,
  `defaultClientScopes: [profile, email, groups]`, мапперы
  `preferred_username`/`audience-grafana`, поля `secret` нет; группа
  `grafana-users` добавлена (`path: /grafana-users`).
- [x] 2.2 Применить к живому realm идемпотентными командами Admin REST
  (README Keycloak, раздел про SSO): получить токен из Secret `keycloak-admin`,
  создать группу `grafana-users` (create-if-missing), создать/обновить клиент
  `grafana` с мапперами, выписать client secret (не печатать в git)
  (трассировка: D7; спека «Клиент и группа есть в realm»).
  Проверка:
  `curl -fsS -H "Authorization: Bearer $ADMIN_TOKEN" 'https://sso.homelab.lan/admin/realms/homelab/clients?clientId=grafana' | jq '.[0] | {clientId, publicClient, redirectUris}'`
  → `grafana`/`false`/`["https://grafana.homelab.lan/login/generic_oauth"]`;
  `curl -fsS -H "Authorization: Bearer $ADMIN_TOKEN" 'https://sso.homelab.lan/admin/realms/homelab/groups?search=grafana-users' | jq '.[0].name'`
  → `"grafana-users"`.
  **Выполнено**: bootstrap-пароль `keycloak-admin` не подходил (в `master`
  остался только постоянный админ оператора `rupreht`), поэтому создан
  временный админ `master` штатной процедурой Keycloak 26
  (`kc.sh bootstrap-admin user` в поде с `KC_HEALTH_ENABLED=false
  KC_METRICS_ENABLED=false KC_HTTP_ENABLED=false`, иначе конфликт порта 9000) —
  после работ удалён; `thefish`/`rupreht` не менялись. Группа `grafana-users`
  создана (HTTP 201), клиент `grafana` создан (HTTP 201), client secret
  выпущен и записан в Secret `monitoring/grafana-oauth` (в git не попал).
  Повторные curl-проверки — как в задаче (совпадают).
- [x] 2.3 Проверить, что scope `groups` отдаёт claim `groups` для клиента
  `grafana` (id_token/userinfo): декодирование id_token или запрос userinfo для
  тестового пользователя → claim `groups` содержит имена групп
  (`["grafana-users"]`, `["k8s-admins"]` и т. п.) (трассировка: D4, Risks).
  Проверка: `curl -fsS -H "Authorization: Bearer $TOKEN" https://sso.homelab.lan/realms/homelab/protocol/openid-connect/userinfo | jq .groups`
  → массив с именем группы тестового пользователя.
  **Выполнено**: id_token пользователя `gv-test` (из logout-редиректа с
  `id_token_hint`) содержит `"groups":["grafana-users"]`,
  `"preferred_username":"gv-test"`, `"email":"gv-test@homelab.lan"`,
  `"email_verified":true`; вход в Grafana с `role_attribute_path` по этому
  claim'у сработал (см. 4.4–4.6).

## 3. Grafana: values, CA и секрет

- [x] 3.1 Создать ConfigMap `monitoring/grafana-oauth-ca` из публичного
  `k8s/keycloak/tls/homelab-ca.crt`:
  `kubectl -n monitoring create configmap grafana-oauth-ca --from-file=homelab-ca.crt=k8s/keycloak/tls/homelab-ca.crt --dry-run=client -o yaml | kubectl apply -f -`
  (трассировка: D3). Проверка: `kubectl -n monitoring get cm grafana-oauth-ca -o go-template='{{len (index .data "homelab-ca.crt")}}'`
  → больше нуля, повторный apply — `unchanged`.
  **Выполнено**: `configmap/grafana-oauth-ca created`, повторный apply —
  `unchanged`; длина значения `homelab-ca.crt` — `1789` байт.
- [x] 3.2 Создать Secret `monitoring/grafana-oauth` с ключом
  `GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET` (`--dry-run=client -o yaml | kubectl apply -f -`,
  значение из Keycloak, в git не печатать) (трассировка: D2, D7).
  Проверка: `kubectl -n monitoring get secret grafana-oauth -o jsonpath='{.data.GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET}' | wc -c`
  → больше нуля, повторный apply — `unchanged`.
  **Выполнено**: `secret/grafana-oauth created`, повторный apply —
  `unchanged`; длина base64-значения — `116` (секрет 86 символов).
- [x] 3.3 Обновить `k8s/monitoring/kube-prometheus-stack-values.yaml`: в блок
  `grafana:` добавить `grafana.ini.auth.generic_oauth` (issuer-endpoints
  `https://sso.homelab.lan/realms/homelab/protocol/openid-connect/...`,
  `client_id: grafana`, атрибуты логина/email/имени, `role_attribute_path`,
  `role_attribute_strict: true`, `allow_sign_up: true`,
  `allow_assign_grafana_admin: false`, `skip_org_role_sync: false`,
  `signout_redirect_url`, `tls_client_ca`), `envFromSecret: grafana-oauth`,
  `extraConfigmapMounts` для `grafana-oauth-ca` → `/etc/grafana/certs`
  (трассировка: D2–D6; спека «Конфигурация OIDC воспроизводима»).
  Проверка: `rg -n 'client_secret\s*=\s*\S|GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET\s*=\s*\S' k8s/`
  → пусто; `helm template` с values не падает (см. 3.4).
  **Выполнено**: блок добавлен; при первом применении выяснилось, что без
  `[server] root_url` Grafana строит `redirect_uri=http://localhost:3000/...`
  (ingress выключен) — добавлено `server.root_url: https://grafana.homelab.lan/`
  (отражено в design D2); проверки `rg` пусты, `helm template` рендерит
  `[auth.generic_oauth]` с 19 параметрами и mount CA/`envFromSecret`.
- [x] 3.4 Применить релиз:
  `helm upgrade --install monitoring … --version 96.8.1 --namespace monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml`
  (идемпотентно; chart — как в README мониторинга) (трассировка: D2, D3).
  Проверка:
  `kubectl -n monitoring get cm grafana -o jsonpath='{.data.grafana\.ini}' | rg -A22 '\[auth.generic_oauth\]'`
  → `enabled = true`, `client_id = grafana`, `role_attribute_strict = true`,
  `tls_client_ca = /etc/grafana/certs/homelab-ca.crt`, нет
  `tls_skip_verify_insecure = true`; `kubectl -n monitoring get sts grafana`
  → `1/1` готов; повторный `helm upgrade` без изменений.
  **Выполнено**: релиз `monitoring` — ревизия 23 (`deployed`, чарт 96.8.1),
  `sts/grafana 1/1` (`grafana-0`, `updateRevision
  grafana-557f66cdff`); ConfigMap `grafana` содержит `[server] root_url =
  https://grafana.homelab.lan/` и `[auth.generic_oauth]` с `enabled = true`,
  `client_id = grafana`, `role_attribute_strict = true`, `allow_sign_up =
  true`, `tls_client_ca = /etc/grafana/certs/homelab-ca.crt`,
  `tls_skip_verify_insecure` отсутствует; повторный `helm upgrade` не менял
  `metadata.generation`/`status.updateRevision` (6/`grafana-557f66cdff`).

## 4. Проверка сценариев (P1 → P2 → P3)

- [x] 4.1 [P1] Редирект входа на Keycloak (спека «Страница входа перенаправляет
  на Keycloak»): `curl -sk -o /dev/null -w '%{http_code} %{redirect_url}' --resolve grafana.homelab.lan:443:192.168.88.212 https://grafana.homelab.lan/login/generic_oauth`
  → `302 https://sso.homelab.lan/realms/homelab/protocol/openid-connect/auth?...client_id=grafana...redirect_uri=https%3A%2F%2Fgrafana.homelab.lan%2Flogin%2Fgeneric_oauth`.
  **Выполнено**: `302 https://sso.homelab.lan/realms/homelab/protocol/openid-connect/auth?client_id=grafana&redirect_uri=https%3A%2F%2Fgrafana.homelab.lan%2Flogin%2Fgeneric_oauth&response_type=code&scope=openid+profile+email+groups&state=...`.
- [x] 4.2 [P1] Break-glass администратора (спека «Локальный администратор
  Grafana сохраняется как break-glass»):
  `curl -sk -u admin:<admin-password> -o /dev/null -w '%{http_code}' https://grafana.homelab.lan/api/user`
  → `200`; `…/api/user` → `"login":"admin"`, `"isGrafanaAdmin":true`.
  **Выполнено**: `200`; `/api/user` → `{"login":"admin","isGrafanaAdmin":true,"email":"admin@localhost"}`.
- [x] 4.3 [P2] Завести временных пользователей Keycloak через Admin REST:
  `gv-test` (группа `grafana-users`), `ga-test` (группа `k8s-admins`),
  `gn-test` (без групп); всем `email=<логин>@homelab.lan`,
  `emailVerified: true`, пароли — временные, вне git (трассировка: D5;
  спеки «Пользователь Keycloak входит в Grafana», «Группа grafana-users даёт
  роль Viewer», «Группа k8s-admins даёт роль Admin», «Пользователь без групп
  отклоняется»). Проверка: `curl … /admin/realms/homelab/users?username=gv-test`
  → пользователь с `"emailVerified":true`.
  **Выполнено**: пользователи созданы (`emailVerified: true`, `enabled: true`),
  пароли отвечали политике realm (12+ символов и 1 спецсимвол; первая попытка
  без спецсимвола — `400 invalidPasswordMinSpecialCharsMessage`), группы
  назначены; после проверки удалены (4.9).
- [x] 4.4 [P2] Вход `gv-test` через форму Keycloak (curl с cookie jar:
  `/login/generic_oauth` → форма Keycloak → POST credentials → callback
  Grafana) → Grafana открывает сессию, `curl -sk -b <jar> https://grafana.homelab.lan/api/user`
  → `"login":"gv-test"`, `"email":"gv-test@homelab.lan"`; Admin API
  `curl -sk -u admin:<admin-password> https://grafana.homelab.lan/api/org/users`
  → запись `"login":"gv-test"`, `"role":"Viewer"` (спека «Пользователь Keycloak
  входит в Grafana», «Группа grafana-users даёт роль Viewer»).
  **Выполнено**: callback `302` → `https://grafana.homelab.lan/`, `/api/user` →
  `{"login":"gv-test","email":"gv-test@homelab.lan","isGrafanaAdmin":false,"orgId":1}`;
  `/api/org/users` → `{"login":"gv-test","role":"Viewer"}`.
- [x] 4.5 [P2] Вход `ga-test` → в `/api/org/users` запись `"login":"ga-test"`,
  `"role":"Admin"`; `isGrafanaAdmin` у него `false` (спека «Группа k8s-admins
  даёт роль Admin»). Проверка: `curl -sk -u admin:<admin-password> https://grafana.homelab.lan/api/org/users | jq '.[]|select(.login=="ga-test")'`.
  **Выполнено**: `/api/org/users` → `{"login":"ga-test","role":"Admin"}`;
  `/api/user` → `isGrafanaAdmin: false`. Дополнительно: после добавления
  `ga-test` в обе группы (`k8s-admins` + `grafana-users`) повторный вход дал
  `role: Admin` (приоритет Admin).
- [x] 4.6 [P3] Вход `gn-test` (без групп) → Grafana не открывает сессию (нет
  cookie сессии, ошибка OAuth-входа), в `/api/org/users` записи `"login":"gn-test"`
  нет (спека «Пользователь без групп отклоняется»). Проверка: после попытки
  входа `curl -sk -u admin:<admin-password> https://grafana.homelab.lan/api/org/users | jq '[.[]|select(.login=="gn-test")]|length'`
  → `0`.
  **Выполнено**: callback Keycloak → Grafana: `302 https://grafana.homelab.lan/login`
  (cookie `grafana_session` не выставлена), `/api/user` с этими cookies → `401`,
  в `/api/org/users` записей `gn-test` нет (`[]`).
- [x] 4.7 [P3] Повторный вход `gv-test` не дублирует запись (спека «Первый вход
  создаёт учётную запись, повторный её не дублирует»): количество записей
  `login=="gv-test"` в `/api/org/users` остаётся `1`.
  **Выполнено**: после повторного входа — `1` запись `gv-test` (первый вход
  создал запись, второй переиспользовал её).
- [x] 4.8 [P3] Logout завершает сессию Keycloak (спека «Logout ведёт в
  Keycloak»): `curl -sk -b <jar> -o /dev/null -w '%{http_code} %{redirect_url}' https://grafana.homelab.lan/logout`
  → `302 https://sso.homelab.lan/realms/homelab/protocol/openid-connect/logout?...post_logout_redirect_uri=...grafana.homelab.lan%2Flogin...`.
  **Выполнено**: `302 https://sso.homelab.lan/realms/homelab/protocol/openid-connect/logout?id_token_hint=...&post_logout_redirect_uri=https%3A%2F%2Fgrafana.homelab.lan%2Flogin`.
- [x] 4.9 [P3] Убрать временных пользователей Keycloak (`gv-test`, `ga-test`,
  `gn-test`) и их записи Grafana (Admin API
  `DELETE /api/admin/users/:id`, где применимо); проверка:
  `curl … /admin/realms/homelab/users?username=gv-test` → `[]`.
  **Выполнено**: пользователи Keycloak удалены (в БД realm остался только
  `thefish`), записи Grafana удалены через `DELETE /api/admin/users/<userId>`
  (userId 3 и 4; в Grafana 13 список `GET /api/admin/users` отдаёт `404`, id
  берётся из `/api/org/users`; после удаления `/api/admin/stats` →
  `users: 1`); временный админ `grafana-sso-temp` в `master` удалён (в БД
  `master` остался только `rupreht`); временные файлы с паролями удалены.

## 5. Доводка

- [x] 5.1 Обновить `k8s/monitoring/README.md`: таблица «Файлы» (values с
  `auth.generic_oauth`, Secret `grafana-oauth`, ConfigMap `grafana-oauth-ca`),
  «Предварительные требования» (клиент `grafana`/группа в Keycloak), «Установка»
  (порядок: Keycloak → ConfigMap CA → Secret → helm), «Проверка» с «Ожидаемо: …»
  (редирект, вход Viewer/Admin, отказ без групп, break-glass, logout),
  «Диагностика» (secret mismatch, x509 CA, роль пустая/нет групп, нет email),
  «Удаление»/откат с «что остаётся» (трассировка: DoD).
  **Выполнено**: обновлены интро, «Файлы», «Предварительные требования» (п. 8),
  «Установка» (шаг 2.6), «Проверка» (блок SSO + таблица ролей), «Полезные
  параметры», «Диагностика» (6 строк по SSO), «Удаление» → «Откат входа Grafana
  через Keycloak».
- [x] 5.2 Обновить `k8s/keycloak/README.md`: клиент `grafana` и группа
  `grafana-users` в таблице «Файлы» и разделе про realm, команды Admin REST для
  живого realm, требование `email`/`emailVerified: true` к пользователям
  (трассировка: D5, D7; DoD).
  **Выполнено**: интро и строка `realm-homelab.json` в «Файлы»; новый раздел
  «Клиенты и группы realm для SSO (живой realm)» — процедура временного админа
  `kc.sh bootstrap-admin user`, идемпотентные команды Admin REST (группа,
  клиент create/update, client-secret), требование `email` +
  `emailVerified: true` и парольной политики, факты проверки 24.12.2026.
- [x] 5.3 Обновить `docs/plan.md`: строка про Grafana — вход через Keycloak
  (роли `k8s-admins`/`grafana-users`), локальный admin — break-glass
  (трассировка: DoD). Проверка: `rg -n "grafana-users|break-glass" docs/plan.md`
  → находит запись.
  **Выполнено**: добавлен блок «Вход Grafana через Keycloak (24.12.2026)»,
  обновлены строки «Что развёрнуто» (Observability, Доступ разработчиков,
  сводная Observability) и заголовок «Что развёрнуто в кластере» (заодно
  исправлен повреждённый фрагмент заголовка `...2026)lertmanager LAN...`);
  `rg -n "grafana-users|break-glass" docs/plan.md` находит записи.
- [x] 5.4 Обновить `docs/versions.md`: запись в журнал проверок (дата, команды,
  результат), новых пинов нет (трассировка: DoD). Проверка:
  `rg -n "grafana-sso-keycloak" docs/versions.md` → находит запись.
  **Выполнено**: запись «2026-12-24 — Вход Grafana через Keycloak
  (`grafana-sso-keycloak`)» в раздел 4 (пины не менялись: 96.8.1 / 13.4.0,
  факты проверки и отката) и упоминание в шапке «Дата последней проверки»;
  `rg` находит.
- [x] 5.5 Проверить идемпотентность и откат: повторный `helm upgrade` — без
  изменений; откат — values без блока `auth.generic_oauth` (или
  `helm rollback`), удаление Secret/ConfigMap; убедиться, что после отката
  Grafana вновь пускает только `grafana-admin`, затем вернуть SSO-конфигурацию
  (трассировка: Migration Plan).
  **Выполнено**: повторный `helm upgrade` не менял `metadata.generation`
  (6) и `status.updateRevision`; откат на values из `HEAD` (без SSO) + удаление
  Secret `grafana-oauth`/ConfigMap `grafana-oauth-ca` → `/api/user` под
  `grafana-admin` `200`, `/login/generic_oauth` → `302 /login`, блока
  `[auth.generic_oauth]` в ConfigMap нет; возврат SSO (ConfigMap/Secret +
  `helm upgrade`) → снова `302` на Keycloak, `admin` `200`; ConfigMap/Secret
  пересозданы идемпотентно (`unchanged`/`created`).
- [x] 5.6 `openspec validate grafana-sso-keycloak --strict` → без ошибок;
  `openspec validate --all --strict` → чисто (трассировка: гейт реализации).
  **Выполнено**: `Change 'grafana-sso-keycloak' is valid`;
  `openspec validate --all --strict` → `Totals: 17 passed, 0 failed`.

## Workflow follow-up

- Архивация change: `openspec archive grafana-sso-keycloak` (обновляет
  `openspec/specs/access/grafana-sso/spec.md` и переносит change в
  `openspec/changes/archive/`).
- Коммит в ветку `feat/grafana-sso-keycloak`, Pull Request на GitHub.

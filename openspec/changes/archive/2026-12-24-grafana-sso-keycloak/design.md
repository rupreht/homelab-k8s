# Design

## Context

См. proposal.md — Why. Текущее состояние (проверено по репозиторию и кластеру):

- **Grafana**: `monitoring/grafana` (StatefulSet `grafana-0`, 3 контейнера:
  grafana + sidecar'ы дашбордов/датасорсов; образ `grafana/grafana:13.4.0-distroless`
  по дайджесту), Helm-релиз `monitoring` — `kube-prometheus-stack` **96.8.1**
  (subchart `grafana` 15.4.1), `prometheus.enabled: false`, PVC 1Gi
  `topolvm-thin-retain` на `nuc2`. LAN-вход — `https://grafana.homelab.lan`
  через Cilium Gateway `monitoring-gateway` (LB-IP `192.168.88.212`, TLS
  `grafana-tls` от `homelab-ca`, только LAN). Аутентификация — только локальный
  admin из Secret `monitoring/grafana-admin` (`admin-user`/`admin-password`);
  блок `[auth.generic_oauth]` в ConfigMap `monitoring/grafana` отсутствует.
- **Keycloak**: `https://sso.homelab.lan` (LB-IP `.211`, Deployment, realm
  `homelab`, Keycloak 26.8.1). В `k8s/keycloak/realm-homelab.json`: клиенты
  `kubernetes` (public, PKCE) и `argocd` (confidential, redirect
  `https://argocd.homelab.lan/auth/callback`, `defaultClientScopes:
  profile,email,groups`, мапперы `preferred_username` и `audience-argocd`),
  клиентские scope `profile`/`email`/`groups` с мапперами (в `groups` маппере
  `claim.name=groups`, `full.path=false`, claim добавлен в id/access/userinfo
  токены), группы `k8s-admins`, `k8s-postgresql-cnpg-clients`; пользователей в
  импорте нет. Realm импортируется только при первом подъёме — живой realm
  правится через Admin REST/консоль. Администратор IdP — Secret
  `keycloak/keycloak-admin` (`KC_BOOTSTRAP_ADMIN_USERNAME`/`_PASSWORD`).
- **Прецедент Argo CD** (`k8s/argocd/values.yaml`): нативный OIDC, `clientSecret`
  вне git (оператор дописывает в Secret `argocd-secret`), в values — issuer,
  `clientID`, `rootCA` (публичный `homelab-ca`), маппинг группы `k8s-admins`.
- **График доступа**: CiliumNetworkPolicy закрывает `/admin` Keycloak для
  не-приватных сетей; `/realms/...` доступны из LAN.

Целевая среда — Kubernetes v1.36.8, Cilium 1.20.5; сетевые требования: новых
портов/LB-IP/HTTPRoute нет, используются существующие `grafana.homelab.lan` на
`.212` и `sso.homelab.lan` на `.211` (оба только LAN).

## Goals / Non-Goals

**Goals:**

- вход в Grafana через Keycloak с ролями по группам IdP;
- отказ пользователям IdP без групп; автосоздание учётной записи Grafana только
  для прошедших маппинг ролей;
- воспроизводимая конфигурация: realm JSON + Admin REST команды, values Grafana,
  Secret'ы вне git, CA из публичного сертификата;
- сохранение локального администратора Grafana (break-glass);
- выход из Grafana с завершением сессии Keycloak.

**Non-Goals:**

- SSO для Alertmanager UI/Hubble UI и других сервисов;
- отключение локального admin/basic auth;
- синхронизация списка пользователей Grafana с Keycloak скриптом;
- гранулярные права внутри Grafana (папки/датасорсы по группам) — только роли
  организации;
- изменение образов, чартов, версий, офлайн-набора, MikroTik/Gateway/LB-IP.

## Decisions

### D1. Отдельный confidential-клиент `grafana` в realm `homelab`

Клиент `grafana`: `publicClient: false`, `standardFlowEnabled: true`,
`implicitFlowEnabled: false`, `directAccessGrantsEnabled: false`,
`redirectUris: ["https://grafana.homelab.lan/login/generic_oauth"]`,
`webOrigins: ["https://grafana.homelab.lan"]`,
`attributes: {"post.logout.redirect.uris": "https://grafana.homelab.lan/*"}`,
`defaultClientScopes: ["profile", "email", "groups"]`,
`protocolMappers`: `preferred_username` (как у `argocd`) и `audience-grafana`
(`included.client.audience=grafana`, access token / introspection).
Почему отдельный клиент, а не переиспользование `argocd`/`kubernetes`: у
каждого приложения свой redirect URI, свой секрет и отдельная строка в журнале
событий Keycloak; клиент `grafana` добавлен в `k8s/keycloak/realm-homelab.json`
рядом с `argocd`. Альтернатива — public-клиент с PKCE (как `kubernetes`): не
выбрана, генерация/хранение секрета на стороне клиента не даёт выигрыша, а
confidential-поток для серверного приложения — стандартный и уже проверен на
Argo CD. Секрет клиента генерирует Keycloak (в git не попадает; в realm JSON
поле `secret` отсутствует).

Группа `grafana-users` добавляется в `realm-homelab.json` и в живой realm
(create-if-missing).

### D2. Конфигурация `[auth.generic_oauth]` в values Grafana + секрет через env

В `k8s/monitoring/kube-prometheus-stack-values.yaml` (subchart `grafana`,
values `grafana."grafana.ini"`) добавляется блок:

```yaml
grafana.ini:
  auth.generic_oauth:
    enabled: true
    name: Keycloak
    client_id: grafana
    scopes: openid profile email groups
    auth_url: https://sso.homelab.lan/realms/homelab/protocol/openid-connect/auth
    token_url: https://sso.homelab.lan/realms/homelab/protocol/openid-connect/token
    api_url: https://sso.homelab.lan/realms/homelab/protocol/openid-connect/userinfo
    login_attribute_path: preferred_username
    email_attribute_path: email
    name_attribute_path: name
    role_attribute_path: "contains(groups[*], 'k8s-admins') && 'Admin' || contains(groups[*], 'grafana-users') && 'Viewer' || ''"
    role_attribute_strict: true
    allow_sign_up: true
    allow_assign_grafana_admin: false
    skip_org_role_sync: false
    use_pkce: false
    signout_redirect_url: "https://sso.homelab.lan/realms/homelab/protocol/openid-connect/logout?post_logout_redirect_uri=https%3A%2F%2Fgrafana.homelab.lan%2Flogin"
    tls_client_ca: /etc/grafana/certs/homelab-ca.crt
```

`grafana.envFromSecret: grafana-oauth` — subchart монтирует все ключи Secret'а
как env-переменные; секрет подаётся ключом
`GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET` (env перекрывает `grafana.ini`), поэтому в
values и ConfigMap значения секрета нет. `auto_assign_org`/`auto_assign_org_role`
живут в секции `[users]` `defaults.ini` (дефолты `true`/`Viewer`) и не
переопределяются. Обязательная секция `[server] root_url:
https://grafana.homelab.lan/` — иначе Grafana строит `redirect_uri` как
`http://localhost:3000/login/generic_oauth` (дефолт, т.к. ingress выключен) и
Keycloak отклоняет вход (`invalid_redirect_uri`); проверено в ходе реализации.
Альтернатива — `existingSecret`/`envValueFrom` с одним ключом: сложнее,
выигрыша нет.

Пины: чарт `kube-prometheus-stack` **96.8.1** (subchart `grafana` 15.4.1,
Grafana **13.4.0-distroless**), источник — `docs/versions.md` и
`helm -n monitoring list`; новые образы/чарты не требуются (generic_oauth —
встроенный провайдер, закрытый контур не затрагивается).

### D3. Доверие TLS к IdP через `tls_client_ca` и ConfigMap с публичным CA

В `defaults.ini` Grafana 13.4.0 (проверено по `conf/defaults.ini` тега
`v13.4.0`) опции `rootCA` у `[auth.generic_oauth]` нет; есть `tls_client_ca`
(путь к файлу CA). CA монтируется из ConfigMap `monitoring/grafana-oauth-ca`
(создаётся из публичного `k8s/keycloak/tls/homelab-ca.crt`, ключ
`homelab-ca.crt`) через `grafana.extraConfigmapMounts` в
`/etc/grafana/certs` (readOnly, `subPath: homelab-ca.crt`), в конфиге —
`tls_client_ca: /etc/grafana/certs/homelab-ca.crt`. Альтернативы:
`tls_skip_verify_insecure: true` — отклонено (отключает проверку TLS);
`SSL_CERT_FILE`/дошивание CA в образ — меняет образ/поставку, лишнее.
При смене CA `homelab-ca` обновить ConfigMap (команда в README) и values.

### D4. Маппинг групп в роли и запрет доступа без групп

`role_attribute_path` (JMESPath по claim'ам id_token/userinfo, claim `groups`
приходит из клиентского scope `groups`): `k8s-admins` → `Admin`,
`grafana-users` → `Viewer`, порядок Admin раньше Viewer (обе группы → Admin),
иначе пустая строка. `role_attribute_strict: true` — пустая роль = отказ входа;
`allow_assign_grafana_admin: false` — группа не даёт server-admin;
`skip_org_role_sync: false` — роль перезаписывается из групп при каждом входе
(ручные правки в UI не сохраняются). Организация — дефолтная (одна, `Main Org.`).

### D5. Автосоздание учётной записи и требования к пользователям Keycloak

`allow_sign_up: true` + `role_attribute_strict: true`: при первом входе
пользователя, прошедшего маппинг ролей, Grafana создаёт запись (по
`login = preferred_username`, `email` из claim `email`); пользователь без групп
получает отказ и записи не получает. Отдельного списка пользователей Grafana не
ведём; при удалении пользователя из Keycloak его запись в Grafana остаётся
(вне области change). `oauth_allow_insecure_email_lookup` остаётся `false`
(дефолт). Требование к пользователям realm: заданы уникальные `email` и
`emailVerified: true` — без email вход в Grafana невозможен; фиксируется в
README Keycloak.

### D6. Выход с завершением сессии Keycloak

`signout_redirect_url` в `[auth.generic_oauth]` ведёт на
`https://sso.homelab.lan/realms/homelab/protocol/openid-connect/logout` с
`post_logout_redirect_uri=https://grafana.homelab.lan/login`; в клиенте
`grafana` разрешён `post.logout.redirect.uris: https://grafana.homelab.lan/*`.
Альтернатива — локальный выход без Keycloak-сессии — отклонена (повторный вход
требовал бы ручного выхода из IdP).

### D7. Живой realm: Admin REST по README, без скрипта

Realm JSON применяется только при первом импорте; для живого realm в
`k8s/keycloak/README.md` приводятся идемпотентные команды Admin REST
(получение токена из Secret `keycloak-admin`, create-if-missing группы
`grafana-users`, создание/обновление клиента `grafana` с мапперами и redirect
URI, получение client secret). Прецедент — клиент `argocd`; отдельный скрипт в
репозиторий не добавляется (меньше кода с кредами админов IdP). Секрет клиента
оператор переносит в Secret `monitoring/grafana-oauth` (команда в README
мониторинга).

### D8. Break-glass локального администратора сохраняется

`grafana.admin.existingSecret: grafana-admin` и `[auth.basic] enabled = true`
(дефолт) не меняются: вход `admin`/пароль и Admin API работают независимо от
Keycloak. Альтернатива — отключить basic auth после включения SSO — отклонена
(аварийный доступ при недоступности IdP, как в Argo CD и `developer-access`).

## Risks / Trade-offs

- **Пользователь Keycloak без `email`/`emailVerified`** → Grafana не сможет
  создать/сопоставить учётку → ошибка входа. Митигация: требование в README
  Keycloak; проверка сценария с тестовым пользователем.
- **Группы в claim'ах**: если keycloak-клиент `grafana` не включит scope
  `groups` (или маппер групп не отдаст claim в id_token/userinfo), `role_attribute_path`
  вернёт пустую роль и strict-режим отклонит всех. Митигация: `api_url`
  (userinfo) + `defaultClientScopes: profile,email,groups` + обязательная
  проверка claim'ов в задачах (декодирование id_token/вызов userinfo).
- **Ошибка в JMESPath/порядке групп** → Viewer получит Admin или наоборот.
  Митигация: сценарии спеки с тремя тестовыми пользователями (`grafana-users`,
  `k8s-admins`, без групп) и проверка ролей через Admin API.
- **Забытый `tls_client_ca`/ConfigMap** → Grafana не достучится до token/userinfo
  endpoint'ов IdP (`x509: certificate signed by unknown authority`). Митигация:
  mount CA + сценарий проверки входа; диагностика в README.
- **Учётка Grafana остаётся после удаления пользователя из Keycloak** —
  осознанный trade-off автосоздания (вне области change; при необходимости
  удаляется вручную в Grafana Admin API).
- **Секрет клиента в Secret кластера** — при пересоздании клиента в Keycloak
  секрет меняется; митигация: команда обновления Secret и
  `rollout restart sts/grafana` в README.
- **Кворум etcd / TopoLVM / `nuc3`**: change не перезапускает control-plane и
  не создаёт новых томов/подов; Grafana перезапускается на `nuc2` с
  существующим PVC 1Gi (`topolvm-thin-retain`) — данные (дашборды, пользователи)
  сохраняются; окно недоступности Grafana — секунды при `helm upgrade`.

## Migration Plan

Порядок применения (идемпотентный, повтор безопасен):

1. **Keycloak (живой realm)**: получить admin-токен из Secret `keycloak-admin`;
   создать группу `grafana-users`; создать/обновить клиент `grafana` (redirect
   URI, scopes `profile,email,groups`, мапперы `preferred_username` и
   `audience-grafana`, `post.logout.redirect.uris`); выписать client secret;
   проверить claim'ы (userinfo/id_token).
2. **Секреты и CA в `monitoring`**:
   `kubectl -n monitoring create configmap grafana-oauth-ca --from-file=homelab-ca.crt=k8s/keycloak/tls/homelab-ca.crt --dry-run=client -o yaml | kubectl apply -f -`;
   `kubectl -n monitoring create secret generic grafana-oauth --from-literal=GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET='<client-secret>' --dry-run=client -o yaml | kubectl apply -f -`.
3. **Релиз monitoring**: `helm upgrade --install monitoring <чарт kube-prometheus-stack 96.8.1> --version 96.8.1 --namespace monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml`
   (Grafana перезапускается, конфиг `[auth.generic_oauth]` и mount CA
   применяются).
4. **Проверка** (README мониторинга): редирект на Keycloak; вход трёх временных
   пользователей (`gv-test` в `grafana-users` → Viewer, `ga-test` в
   `k8s-admins` → Admin, `gn-test` без групп → отказ); повторный вход не
   дублирует запись; break-glass `admin`; logout ведёт в Keycloak; затем
   временные пользователи Keycloak удаляются.
5. **Документация**: README мониторинга и Keycloak, `docs/plan.md`,
   `docs/versions.md` (запись проверки, новых пинов нет).

Откат (в обратном порядке):

1. Вернуть values Grafana без блока `auth.generic_oauth`/`envFromSecret`/
   `extraConfigmapMounts` (или `helm rollback monitoring <revision>`):
   `helm upgrade --install monitoring … -f <values из git без SSO>`.
   Grafana перезапускается, вход снова только по `grafana-admin`.
2. Удалить `kubectl -n monitoring delete secret grafana-oauth configmap grafana-oauth-ca --ignore-not-found`.
3. В Keycloak клиент `grafana` и группу `grafana-users` можно удалить (или
   оставить — без конфигурации Grafana они не используются).
4. Заведённых пользователей Grafana можно удалить через Admin API
   (`DELETE /api/admin/users/<userId>`, `userId` из `GET /api/org/users`) или
   оставить.

Что остаётся после отката: PVC Grafana на `nuc2` с дашбордами и учётными
записями пользователей (данные не теряются), Secret `monitoring/grafana-admin`
(break-glass работает всегда), realm JSON в git (клиент/группа — чтобы
применить повторно), записи в журнале `docs/versions.md`. OIDC-клиент в
Keycloak, если не удалён, остаётся бездействующим.

## Проверка принципов проекта

| Гейт (.clinerules/SDD.md) | Статус |
| --- | --- |
| Идемпотентность | да: Admin REST create-if-missing/update, `create --dry-run=client -o yaml \| kubectl apply -f -`, `helm upgrade --install` |
| Секреты вне git | да: client secret только в Secret `monitoring/grafana-oauth`; в values/README — ссылка и команда с placeholder'ом; `grafana-admin` не меняется |
| Пины версий | новых пинов нет: `kube-prometheus-stack` 96.8.1 / Grafana 13.4.0-distroless из `docs/versions.md`; generic_oauth встроен |
| Закрытый контур | да: новых образов, чартов и плагинов нет |
| IP-план | да: без изменений — `grafana.homelab.lan` на `192.168.88.212`, `sso.homelab.lan` на `.211`, новых LB-IP/портов нет |
| Ёмкость nuc3 | ок: новых подов нет, Grafana остаётся на `nuc2` |
| Кворум etcd | ок: control-plane не перезапускается |
| Откат | да: описан выше (values без SSO + удаление Secret/ConfigMap; что остаётся — зафиксировано) |

## Open Questions

- Нужны ли в будущем групповые права на папки/дашборсы/datasource'ы внутри
  Grafana (Editor-роль или teams) — вне этого change, текущие роли Admin/Viewer
  достаточны для лаборатории.
- Стоит ли чистить учётки Grafana при удалении пользователя Keycloak — вне
  этого change (осознанный trade-off автосоздания).

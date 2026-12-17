# Keycloak — IdP лаборатории для OIDC-входа разработчиков

OIDC-провайдер лаборатории: `https://sso.homelab.lan` (LB-IP `192.168.88.211`),
realm `homelab`, клиент `kubernetes` (public, Authorization Code + PKCE),
группы `k8s-admins` и `k8s-dev-*` как источник RBAC. Решение, риски и порядок
применения — `openspec/changes/oidc-dev-namespaces/design.md` (решения 1–3, 8).

## Файлы

| Файл | Назначение |
| --- | --- |
| `values.yaml` | values Helm-чарта Keycloak: внешняя БД, TLS, Service LB `.211`, ресурсы (шаг 2.5) |
| `deployment.yaml` | `Deployment` IdP (одна реплика): замена StatefulSet из чарта — быстрый переезд пода на живую ноду при отказе ноды |
| `db-cluster.yaml` | `Cluster` CloudNativePG: 3 инстанса, `topolvm-thin`, анти-аффинити (шаг 2.4) |
| `realm-homelab.json` | импорт realm `homelab`: клиент `kubernetes`, маппер audience, группы (шаг 2.5) |
| `tls/homelab-ca.crt` | публичный сертификат лабораторного CA `homelab-ca` (в git) |
| `tls/issue-cert.sh` | выпуск серверного сертификата `sso.homelab.lan` от `homelab-ca` (ключи вне git) |
| `README.md` | этот документ |

## Предварительные требования

Проверено 15.12.2026 перед установкой (шаг 1.3 `tasks.md`):

1. Кластер поднят, 3 ноды `Ready`: `kubectl get nodes` →

   ```text
   NAME   STATUS   ROLES           AGE     VERSION   INTERNAL-IP
   nuc1   Ready    control-plane   7d17h   v1.36.7   192.168.88.11
   nuc2   Ready    control-plane   7d16h   v1.36.7   192.168.88.12
   nuc3   Ready    control-plane   7d16h   v1.36.7   192.168.88.13
   ```

2. StorageClass `topolvm-thin` есть: `kubectl get sc topolvm-thin` →
   `topolvm.io`, `WaitForFirstConsumer`.
3. Пул LB IPAM: `kubectl get ciliumloadbalancerippool` → `lab-pool`,
   `IPS AVAILABLE 40`.
4. Адрес `.211` свободен: `kubectl -n registry get svc` → `No resources found`
   (registry на момент проверки не развёрнут, `.210` тоже свободен; `.211` из
   пула `192.168.88.200–240`).
5. DNS: `mikrotik/dns-static.rsc` импортирован (`getent hosts sso.homelab.lan`
   → `192.168.88.211`), см. [`../../mikrotik/README.md`](../../mikrotik/README.md).
6. TLS: CA `homelab-ca` выпущен вне git, публичный сертификат — в
   `tls/homelab-ca.crt`, доверие CA — на нодах и ноутбуках, Secret
   `keycloak-tls` создан в namespace `keycloak` (шаг 2.2).
7. Оператор БД CloudNativePG установлен, кластер БД IdP поднят:
   [`../databases/README.md`](../databases/README.md) (шаги 2.3–2.4).
8. Пины из [`../../docs/versions.md`](../../docs/versions.md): чарт
   **keycloakx 7.4.0** / app **26.8.1**, образ
   `quay.io/keycloak/keycloak:26.8.1`, PostgreSQL `18.7-system-trixie`.

## Установка

Порядок важен: DNS → TLS и доверие CA → БД → IdP.

### 1. DNS и TLS (шаги 2.1–2.2 `tasks.md`)

```bash
# DNS: A-запись sso.homelab.lan -> 192.168.88.211 на MikroTik
scp mikrotik/dns-static.rsc 192.168.88.1:dns-static.rsc
ssh 192.168.88.1 '/import file=dns-static.rsc'

# CA homelab-ca и серверный сертификат sso.homelab.lan (365 дней);
# ключи — в ~/.homelab-ca (вне git), публичный CA — в k8s/keycloak/tls/homelab-ca.crt
k8s/keycloak/tls/issue-cert.sh

# доверие CA на нодах
for ip in 11 12 13; do
  scp k8s/keycloak/tls/homelab-ca.crt 192.168.88.$ip:/tmp/homelab-ca.crt
  ssh 192.168.88.$ip 'sudo install -m 0644 /tmp/homelab-ca.crt \
    /usr/local/share/ca-certificates/homelab-ca.crt && sudo update-ca-certificates'
done

# доверие CA на ноутбуке — требует пароля администратора (выполнить один раз)
sudo security add-trusted-cert -d -r trustRoot \
  -k /Library/Keychains/System.keychain k8s/keycloak/tls/homelab-ca.crt

# Secret TLS для IdP (namespace keycloak)
kubectl create namespace keycloak --dry-run=client -o yaml | kubectl apply -f -
kubectl -n keycloak create secret tls keycloak-tls \
  --cert="$HOME/.homelab-ca/server/tls.crt" \
  --key="$HOME/.homelab-ca/server/tls.key" \
  --dry-run=client -o yaml | kubectl apply -f -
```

Ожидаемо: `getent hosts sso.homelab.lan` с каждой ноды — `192.168.88.211`;
`git grep -l 'PRIVATE KEY' -- . ':!openspec'` пуст;
`openssl x509 -in k8s/keycloak/tls/homelab-ca.crt -noout -subject` → `CN = homelab-ca`.

### 2. БД и IdP (шаги 2.3–2.5 `tasks.md`)

Порядок: оператор CNPG → кластер БД → secrets/ConfigMap → Helm IdP.

```bash
# установка оператора CNPG (подробно — ../databases/README.md)
helm upgrade --install cnpg cnpg/cloudnative-pg \
  --namespace cnpg-system --create-namespace \
  --version 0.30.0 -f k8s/databases/cnpg/values.yaml

# учётные данные БД — вне git (CNPG читает username/password этого Secret при bootstrap)
kubectl -n keycloak create secret generic keycloak-db-credentials \
  --from-literal=username=keycloak \
  --from-literal=password="$(openssl rand -base64 24)" \
  --dry-run=client -o yaml | kubectl apply -f -

# кластер БД IdP: 3 инстанса, topolvm-thin, анти-аффинити
kubectl apply -f k8s/keycloak/db-cluster.yaml

# env-файл bootstrap-администратора IdP — вне git (~/.homelab-ca/keycloak-admin.env,
# имена переменных — в документации Keycloak: KC_BOOTSTRAP_ADMIN_*)
umask 077; printf 'KC_BOOTSTRAP_ADMIN_USERNAME=admin\nKC_BOOTSTRAP_ADMIN_PASSWORD=%s\n' \
  "$(openssl rand -base64 24)" > "$HOME/.homelab-ca/keycloak-admin.env"
kubectl -n keycloak create secret generic keycloak-admin \
  --from-env-file="$HOME/.homelab-ca/keycloak-admin.env" \
  --dry-run=client -o yaml | kubectl apply -f -

# realm homelab из git (JSON без комментариев: realm-homelab.json)
kubectl -n keycloak create configmap keycloak-realm \
  --from-file=realm-homelab.json=k8s/keycloak/realm-homelab.json \
  --dry-run=client -o yaml | kubectl apply -f -

# IdP: чарт codecentric/keycloakx 7.4.0 / app 26.8.1 (в закрытом контуре —
# /opt/offline/charts/keycloakx-7.4.0.tgz)
helm upgrade --install keycloak codecentric/keycloakx \
  --namespace keycloak --version 7.4.0 -f k8s/keycloak/values.yaml
```

Почему так (детали — в комментариях `values.yaml` и `realm-homelab.json`):

- Service `keycloak-http` — `LoadBalancer` с меткой `bgp: advertise` и аннотацией
  `lbipam.cilium.io/ips: "192.168.88.211"` (пул Cilium LB IPAM);
- Keycloak 26 слушает HTTPS 8443 (`--https-certificate-file` из Secret
  `keycloak-tls`), management-интерфейс (9000, probes) тоже HTTPS — поэтому в
  values `http.internalScheme: HTTPS`, а пути — от корня (`http.relativePath: "/"`);
- realm импортируется из ConfigMap `keycloak-realm` (`--import-realm`,
  существующий realm не перезаписывается); в `realm-homelab.json` — clientScopes
  `profile`, `email`, `groups`: kubelogin запрашивает `openid profile email groups`,
  и без них Keycloak отвечает `invalid_scope`;
- пользователей в git нет: `alice`, `bob`, администратор и членство в группах
  заводятся в консоли IdP (шаг 4.3 `tasks.md`).

### 3. Deployment IdP (замена StatefulSet)

IdP развёрнут через `Deployment` (`k8s/keycloak/deployment.yaml`), а не
StatefulSet из чарта `codecentric/keycloakx` (решение change
`keycloak-statefulset-to-deployment`). Причина: StatefulSet при отказе ноды
оставляет под в `Terminating` и не пересоздаёт его на живой ноде (инцидент
16.12.2026: `keycloak-0` на `nuc2` не переехал, потребовался `--force`); при
внешней БД CloudNativePG и отсутствии собственных PVC у пода Keycloak
стабильные идентификаторы и упорядоченный запуск не нужны — Deployment
пересоздаёт под на доступной ноде сам.

```bash
# одноразовая миграция (StatefulSet → Deployment)
kubectl -n keycloak delete statefulset keycloak
kubectl -n keycloak apply -f k8s/keycloak/deployment.yaml
kubectl -n keycloak wait --for=condition=Ready pod -l app.kubernetes.io/name=keycloakx --timeout=300s
```

Дальнейшие обновления IdP (realm, сертификаты, образ) выполняются правкой
`deployment.yaml` + `kubectl apply` / `kubectl -n keycloak rollout restart
deployment/keycloak`. Helm-релиз `keycloak` остаётся в кластере (сервисы,
Gateway, HTTPRoute, ServiceAccount), но его StatefulSet удалён — при
`helm upgrade` чарт снова создаст StatefulSet, поэтому релиз лучше пометить
как удалённый: `helm -n keycloak uninstall keycloak` после удаления
StatefulSet (Deployment и остальные ресурсы — в git, не в релизе).

### 4. Закрытие консоли администратора (`/admin`)

Публичный адрес IdP `https://sso.homelab.lan` не должен отдавать консоль
администратора и Admin REST API Keycloak (`/admin`, `/admin/...`). В
`k8s/keycloak/values.yaml` в `httpRoute.rules` добавлено правило для префикса
`/admin` с фильтром `URLRewrite` → `/__admin_disabled__`: Gateway API не имеет
фильтра `deny`, поэтому запрос попадает в Keycloak по несуществующему пути и
получает `404`. Правило `/admin` длиннее `/`, поэтому имеет приоритет;
OIDC-пути (`/realms/...`, форма входа) идут по правилу `/` и работают как
раньше.

Применяется только HTTPRoute (без `helm upgrade`, иначе чарт вернёт удалённый
StatefulSet):

```bash
helm template keycloak codecentric/keycloakx --version 7.4.0 \
  --namespace keycloak -f k8s/keycloak/values.yaml \
  --show-only templates/httproute.yaml | kubectl apply -f -
```

Администратор сохраняет доступ к Admin REST API через port-forward (с
заголовком `Host: sso.homelab.lan`):

```bash
kubectl -n keycloak port-forward svc/keycloak-http 18080:80
# в другом терминале:
curl -sS -H 'Host: sso.homelab.lan' \
  http://127.0.0.1:18080/admin/realms/homelab/events
```

Ожидаемо: без токена `401` (API доступен), а с токеном — `200` и список событий.
Публичная браузерная консоль по `https://sso.homelab.lan/admin/` закрыта
(`404`); для административных операций используйте port-forward/Admin REST API
или внутренний проброс в namespace `keycloak`.

## Проверка

```bash
# БД IdP: 3 инстанса на трёх разных нодах, есть primary
kubectl -n keycloak get pods -o wide
kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.status.currentPrimary}{"\n"}'

# IdP: под и Service с LB-IP
kubectl -n keycloak get pods
kubectl -n keycloak get svc keycloak-http

# discovery-документ (с ноутбука — если DNS/резолв смотрит на MikroTik)
curl -fsS -o /dev/null -w '%{http_code}\n' \
  https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration

# консоль администратора и Admin REST API с публичного адреса закрыты (404)
curl -sk -o /dev/null -w '%{http_code}\n' https://sso.homelab.lan/admin/
curl -sk -o /dev/null -w '%{http_code}\n' https://sso.homelab.lan/admin/realms/homelab/events

# TLS: сертификат от homelab-ca
openssl s_client -connect sso.homelab.lan:443 -servername sso.homelab.lan \
  </dev/null 2>/dev/null | openssl x509 -noout -issuer -subject -dates
```

Ожидаемо:

- БД: 3 пода `keycloak-db-N` `Running` на `nuc1`/`nuc2`/`nuc3` (по одному на
  ноду, анти-аффинити `required`), `currentPrimary` — имя одного из них;
- IdP: `keycloak-0` `1/1 Running`; `keycloak-http` — `EXTERNAL-IP
  192.168.88.211`, порты `9000`, `80`, `443`;
- discovery отвечает `200` с каждой ноды и из LAN;
- `https://sso.homelab.lan/admin/` и `/admin/realms/homelab/events` отвечают
  `404` (консоль и Admin REST API с публичного адреса закрыты);
- сертификат: `issuer=CN=homelab-ca`, `subject=CN=sso.homelab.lan`, SAN
  `DNS:sso.homelab.lan`, срок 365 дней.

Факт 15.12.2026:

- БД: `keycloak-db-1` на `nuc1`, `keycloak-db-2` на `nuc2`, `keycloak-db-3` на
  `nuc3` — все `1/1 Running`; `currentPrimary` = `keycloak-db-1`;
- IdP: `keycloak-0 1/1 Running` на `nuc2`; Service `keycloak-http` →
  `EXTERNAL-IP 192.168.88.211`;
- discovery: `200` с nuc1/nuc2/nuc3 и с ноутбука (`curl https://sso.homelab.lan/...` → `200`, DNS ноутбука резолвит `sso.homelab.lan` → `192.168.88.211`);
- realm `homelab`: `accessTokenLifespan=300`, `ssoSessionIdleTimeout=36000`,
  `ssoSessionMaxLifespan=43200`, события входа включены (`LOGIN`, `LOGIN_ERROR`);
  клиент `kubernetes` — public, standard flow, PKCE `S256`, redirect
  `http://localhost:8000/*`, password grant → `unauthorized_client`; группы:
  `k8s-admins`, `k8s-dev-alice`, `k8s-dev-bob`.

Факт 17.12.2026 (change `restrict-idp-admin-console`): HTTPRoute `keycloak`
обновлён правилом `/admin` с `URLRewrite` → `/__admin_disabled__`; с `nuc1`
`/admin/`, `/admin` и `/admin/realms/homelab/events` → `404`, discovery и
`/realms/homelab/account/` → `200`; через port-forward
`/admin/realms/homelab/events` без токена → `401`; поды Keycloak и БД не
перезапускались (`RESTARTS 0`).

> **Принятое ограничение (расхождение с design.md):** порт 80 отдаёт тот же контент
> по HTTP (200), а не редиректит на 443: Keycloak 26 (Quarkus) не умеет
> HTTP→HTTPS редирект без внешнего прокси. Браузер разработчика открывает
> `https://sso.homelab.lan` (issuer и `--hostname` — https), порт 80 не
> используется; решение — принять как ограничение без изменений (согласовано
> с оператором 15.12.2026).

## Перевыпуск сертификата

Плановый перевыпуск — **за неделю до истечения** `notAfter` (проверить:
`echo | openssl s_client -connect sso.homelab.lan:443 -servername sso.homelab.lan 2>/dev/null | openssl x509 -noout -enddate`).
Серверный сертификат `sso.homelab.lan` (365 дней) выпускается тем же CA
`homelab-ca`; **ключ CA — только вне git** (`~/.homelab-ca/homelab-ca.key`, на
нодах/ноутбуках его нет), публичный CA в git (`tls/homelab-ca.crt`) не меняется,
поэтому доверие на нодах, ноутбуках и в `authentication-config.yaml`
перенастраивать не нужно (перевыпуск воспроизводим без правки доверия).

```bash
# 1) перевыпустить сертификат (CA переиспользуется, ключ остаётся вне git)
k8s/keycloak/tls/issue-cert.sh

# 2) обновить Secret keycloak-tls
kubectl -n keycloak create secret tls keycloak-tls \
  --cert="$HOME/.homelab-ca/server/tls.crt" \
  --key="$HOME/.homelab-ca/server/tls.key" \
  --dry-run=client -o yaml | kubectl apply -f -

# 3) перезапустить под IdP (Secret монтируется в /etc/keycloak-tls)
kubectl -n keycloak delete pod keycloak-0
kubectl -n keycloak wait --for=condition=Ready pod/keycloak-0 --timeout=180s
```

Проверка (факт — шаг 7.1 `tasks.md`):

```bash
openssl s_client -connect sso.homelab.lan:443 -servername sso.homelab.lan \
  </dev/null 2>/dev/null | openssl x509 -noout -issuer -enddate
```

Ожидаемо: `issuer=CN=homelab-ca`, `notAfter` — в пределах 365 дней от выпуска;
`kubectl --kubeconfig <dev> get pods -n dev-alice` проходит без предупреждений о
сертификате (доверие на нодах/ноутбуках менять не нужно).

Факт 15.12.2026 (7.1): перевыпуск выполнен — новый serial
`6D768787D99E568995883591D82A0BA724483F29` (был `…F28`), `issuer=CN=homelab-ca`,
`notAfter=Dec 15 18:34:56 2027 GMT` (365 дней); Secret `keycloak-tls` обновлён,
под IdP перезапущен; `kubelogin` с dev-kubeconfig и discovery (`200`) работают
без предупреждений о сертификате.

## Обновление образа PostgreSQL (патч 18.0 → 18.7)

Патч внутри ветки 18 (каталог данных совместим, `pg_upgrade` не нужен). Порядок
для живого кластера:

```bash
# 0) дамп primary до эксперимента (страховка)
kubectl -n keycloak exec keycloak-db-1 -- pg_dump -U keycloak -Fc keycloak > /tmp/keycloak-db.dump

# 1) обновить пин и применить
kubectl apply -f k8s/keycloak/db-cluster.yaml

# 2) rolling-апгрейд реплик по одной: сначала реплики, затем переключение
kubectl -n keycloak rollout restart statefulset/keycloak-db
kubectl -n keycloak wait pod/keycloak-db-3 --for=jsonpath='{.status.phase}'=Running --timeout=300s
kubectl -n keycloak rollout status statefulset/keycloak-db --timeout=600s
```

Ожидаемо: `kubectl -n keycloak get pods -o wide` — все три пода `1/1 Running` с
образом `ghcr.io/cloudnative-pg/postgresql:18.7-system-trixie`; версия в
`keycloak-db`: `kubectl -n keycloak exec keycloak-db-1 -- postgres --version` →
`postgres (PostgreSQL) 18.7`. Откат: вернуть `imageName` на предыдущий пин
(`18.0-system-trixie`) и повторить `kubectl apply` + `rollout restart` —
каталог данных 18.x обратно совместим.

## Синхронная репликация БД IdP

Кластер `keycloak-db` использует кворумную синхронную репликацию
(`.spec.postgresql.synchronous` в `db-cluster.yaml`): commit ждёт подтверждения
**двух** синхронных standby при полном кластере (3 инстанса), а при потере
реплики число синхронных деградирует до доступного (`dataDurability: preferred`) —
кластер не блокирует записи. Это заменило устаревшие `minSyncReplicas: 1` /
`maxSyncReplicas: 2` (CloudNativePG объявил их deprecated в 1.31.0 и удалит в
1.33.0; warning оператора «legacy synchronous replication configuration is
deprecated» больше не появляется).

```bash
# конфигурация в живом кластере
kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.spec.postgresql.synchronous}'
# фактическое состояние синхронных реплик
kubectl -n keycloak exec keycloak-db-1 -- psql -U postgres -d keycloak \
  -tAc "SELECT application_name, state, sync_state FROM pg_stat_replication"
```

Ожидаемо: `synchronous` → `{"dataDurability":"preferred","method":"any","number":2}`;
`pg_stat_replication` → обе реплики `streaming` / `quorum`.

Факт 16.12.2026 (миграция `cnpg-sync-replication-migration`): применено
`kubectl apply -f k8s/keycloak/db-cluster.yaml` → `configured`; legacy-поля
отсутствуют (`min=0 max=0`); `synchronous_standby_names` →
`ANY 2 ("keycloak-db-2","keycloak-db-3")`; `pg_stat_replication` — `keycloak-db-2`
и `keycloak-db-3` в `streaming`/`quorum`; поды не перезапускались (RESTARTS 0).
Откат: вернуть `minSyncReplicas: 1` / `maxSyncReplicas: 2` и повторить apply
(оператор 1.31.0 поддерживает обе формы).

## Диагностика и ограничения

### Журнал событий входа IdP

Входы (успешные и неуспешные) видны администратору в консоли IdP: realm
`homelab` → Events. Публичный адрес `https://sso.homelab.lan/admin/` закрыт
(change `restrict-idp-admin-console`, ответ `404`), поэтому консоль и
Admin REST API доступны администратору через port-forward в namespace
`keycloak`:

```bash
kubectl -n keycloak port-forward svc/keycloak-http 18080:80
# в другом терминале — проверка событий по Admin REST API:
curl -fsS -H 'Host: sso.homelab.lan' -H "Authorization: Bearer $ADMIN_TOKEN" \
  "http://127.0.0.1:18080/admin/realms/homelab/events?type=LOGIN_ERROR&max=5"
```

Типы событий: `LOGIN`, `LOGIN_ERROR`, `CODE_TO_TOKEN`, `LOGOUT`
(`eventsEnabled: true` в `realm-homelab.json`, хранение 7 дней —
`eventsExpiration`).

Факт 15.12.2026 (5.1): в событиях есть `LOGIN` для `alice` (client
`kubernetes`, `details.username=alice`) и `LOGIN_ERROR` для `alice`
(`error=invalid_user_credentials`) — отдельные записи успешного входа и
ошибки входа.

### Ограничения (согласовано с design.md, «Риски / компромиссы»)

- **IdP в одной реплике.** Высокая доступность самой IdP не цель: при потере
  ноды под `keycloak-0` переезжает на живую ноду за единичные минуты; окно
  недоступности входа — единичные минуты. Уже выданные токены живут 5 минут,
  после переезда пода `kubelogin` обновит токен по сохранённой сессии IdP без
  повторного ввода пароля.
- **TopoLVM без репликации.** Том PVC живёт на одной ноде (для БД — по одному
  PVC на инстанс CNPG). Потеря ноды с primary — выборы нового primary до ~5 минут;
  потеря ноды с томом реплики — инстанс пересоздаётся на живой ноде с новым
  томом и догоняет из primary (нужен живой primary). Для тенантов потеря тома
  необратима (ограничение хранилища).
- **Полная потеря кластера.** Пользователи и пароли IdP не восстанавливаются:
  realm `homelab`, клиент `kubernetes`, мапперы и группы воспроизводятся из git
  (`realm-homelab.json`), пользователей пересоздаёт администратор в консоли
  (пароли — вне git).
- **Закрытый контур.** Образы и чарты фичи — в `images/common/images.list` и
  офлайн-наборе; без них установка/поды упадут в `ImagePullBackOff` (доступ в
  интернет на нодах не предполагается). На момент раскатки 15.12.2026 образы
  тянулись из сети (в офлайн-набор добавлены шагом 1.2; golden-образ ноды
  требуется пересобрать).
- **Порт 80 не редиректит на 443** (Keycloak 26 без внешнего прокси не умеет
  HTTP→HTTPS) — принято как ограничение: браузер разработчика открывает
  `https://sso.homelab.lan`, порт 80 не используется.
- **Консоль администратора закрыта с публичного адреса.** `/admin` и
  `/admin/...` на `https://sso.homelab.lan` отдают `404` (change
  `restrict-idp-admin-console`); администратор использует port-forward и
  Admin REST API. Root `/` Keycloak редиректит на закрытый `/admin/`, это
  ожидаемо; OIDC-вход идёт через `/realms/...`.

## Удаление

```bash
# Helm-релиз keycloak удалён при миграции на Deployment (см. «Deployment IdP»):
# StatefulSet чарта заменён на k8s/keycloak/deployment.yaml (в git).
helm uninstall keycloak -n keycloak   # если релиз ещё существует
kubectl delete -f k8s/keycloak/deployment.yaml
kubectl delete -f k8s/keycloak/db-cluster.yaml
kubectl -n keycloak delete pvc -l cnpg.io/cluster=keycloak-db
kubectl delete namespace keycloak --ignore-not-found
```

Данные IdP (пользователи, пароли) при удалении PVC теряются: realm, клиент,
мапперы и группы воспроизводятся из git, пользователей пересоздаёт
администратор. DNS-запись убирается на MikroTik
(`/ip dns static remove [find name=sso.homelab.lan]`).

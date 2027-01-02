# Keycloak — IdP лаборатории для OIDC-входа разработчиков

OIDC-провайдер лаборатории: канонический адрес (issuer) —
`https://sso.homelab.rupreht.ru` (публичный Gateway `public-gateway`, LB-IP
`192.168.88.214`, Let's Encrypt wildcard `*.homelab.rupreht.ru`, change
`open-external-grafana-sso`); LAN-алиас `https://sso.homelab.lan` (LB-IP
`192.168.88.211`, TLS `homelab-ca`) остаётся рабочим. realm `homelab`, клиент
`kubernetes` (public, Authorization Code + PKCE),
клиенты `argocd` (Argo CD) и `grafana` (Grafana, change
`grafana-sso-keycloak`) — confidential, группы `k8s-admins`, `grafana-users` и
`k8s-dev-*` как источник RBAC/ролей. Решение, риски и порядок
применения — `openspec/changes/oidc-dev-namespaces/design.md` (решения 1–3, 8),
для Grafana — `openspec/changes/grafana-sso-keycloak/`.

## Файлы

| Файл | Назначение |
| --- | --- |
| `values.yaml` | values Helm-чарта Keycloak: внешняя БД, TLS, Service LB `.211`, ресурсы (шаг 2.5) |
| `deployment.yaml` | `Deployment` IdP (одна реплика, `nodeAffinity` только `nuc1`/`nuc2`): замена StatefulSet из чарта — быстрый переезд пода на живую ноду при отказе ноды; ресурсы `requests 250m/512Mi`, `limits 4 CPU/2Gi`, `startupProbe` 30/15/5/3 (бюджет 75 с), `readinessProbe.timeoutSeconds: 5` (change `nuc3-node-memory-resilience`, design D8) |
| `db-objectstore.yaml` | **Шаблон** `ObjectStore` CloudNativePG (`barmancloud.cnpg.io/v1`, `keycloak-db-s3`) с placeholder'ами `${ENDPOINT_URL}`/`${DESTINATION_PATH}` (фактические значения — в Secret `keycloak-db-backup-s3`, ключи `DESTINATION_PATH`/`ENDPOINT_URL`; `s3AddressingStyle: path`, креды Secret `keycloak-db-backup-s3` — `ACCESS_KEY_ID`/`ACCESS_SECRET_KEY`/`REGION`, `data`/`wal` compression `gzip`, `retentionPolicy: "30d"`). **Не входит в include Argo CD Application `keycloak`** (иначе `argocd app sync keycloak` затрёт значения placeholder'ами — инцидент 01.01.2027, change `fix-keycloak-db-objectstore-storage`); применяется только `apply-db-cluster.sh` |
| `db-cluster.yaml` | `Cluster` CloudNativePG: 2 инстанса на `nuc1`/`nuc2`, `synchronous.number: 1`, `topolvm-thin-retain`, PVC **5Gi** (не 1Gi: `wal_keep_size 512MB` + запас WAL-сегментов; 01.01.2027 pg_rewind падал с `No space left on device` — change `fix-keycloak-db-objectstore-storage`), анти-аффинити, `nodeAffinity` `nuc1`/`nuc2` (change `nuc3-node-memory-resilience`); бэкапы через CNPG-I плагин Barman Cloud (change `keycloak-db-backup-plugin`) во внешний S3 (change `keycloak-db-backup-external-s3`): `spec.plugins` (`barman-cloud.cloudnative-pg.io`, `isWALArchiver: true`, `parameters: {barmanObjectName: keycloak-db-s3, serverName: keycloak-db}`) и `ScheduledBackup keycloak-db-daily` (cron `0 0 0 * * *`, `method: plugin`, `pluginConfiguration.name: barman-cloud.cloudnative-pg.io`, `backupOwnerReference: cluster`); нативный `spec.backup` удалён; placeholder'ов нет — файл синхронизируется Argo CD |
| `apply-db-cluster.sh` | применение `db-objectstore.yaml` + `db-cluster.yaml`: читает `DESTINATION_PATH`/`ENDPOINT_URL` из Secret `keycloak-db-backup-s3`, подставляет в шаблон ObjectStore и применяет потоком `ObjectStore → Cluster → ScheduledBackup` (значения не печатаются; поддерживает `--dry-run=server`) |
| `ciliumnetworkpolicy-admin-private.yaml` | `CiliumClusterwideNetworkPolicy`: `/admin` только из приватных сетей (RFC1918 + IPv6 private), публичным — `403` |
| `realm-homelab.json` | импорт realm `homelab`: клиенты `kubernetes`/`argocd`/`grafana`, мапперы audience/preferred_username, группы (шаг 2.5; `grafana`/`grafana-users` — change `grafana-sso-keycloak`); с change `open-external-grafana-sso`: `bruteForceProtected: true`, redirect/logout URI клиента `grafana` на `grafana.homelab.rupreht.ru` |
| `httproute-public.yaml` | HTTPRoute `keycloak-public`: `sso.homelab.rupreht.ru` → `keycloak-http:80` на Gateway `public-gateway` (`gateway-system`, TLS Let's Encrypt); `/admin` снаружи закрыт `ciliumnetworkpolicy-admin-private.yaml` (403) |
| `tls/homelab-ca.crt` | публичный сертификат лабораторного CA `homelab-ca` (в git); используется для внутреннего TLS пода (`keycloak-tls`) и LAN-гейтвея `.211` |
| `tls/letsencrypt-root-x1.crt` | публичный корневой сертификат Let's Encrypt ISRG Root X1 (в git); доверие TLS к публичному IdP у API-сервера, Argo CD и Grafana (change `open-external-grafana-sso`) |
| `tls/issue-cert.sh` | выпуск серверного сертификата `sso.homelab.lan` от `homelab-ca` (ключи вне git) |
| `README.md` | этот документ |

## Предварительные требования

Проверено 19.12.2026 после патч-апгрейда Kubernetes до v1.36.8:

1. Кластер поднят, 3 ноды `Ready`: `kubectl get nodes` →

   ```text
   NAME   STATUS   ROLES           AGE     VERSION   INTERNAL-IP
   nuc1   Ready    control-plane   11d     v1.36.8   192.168.88.11
   nuc2   Ready    control-plane   11d     v1.36.8   192.168.88.12
   nuc3   Ready    control-plane   11d     v1.36.8   192.168.88.13
   ```

2. StorageClass `topolvm-thin-retain` есть: `kubectl get sc topolvm-thin-retain` →
   `topolvm.io`, `WaitForFirstConsumer`, `Retain`.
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
   `quay.io/keycloak/keycloak:26.8.1`, PostgreSQL `18.7-system-trixie`,
   MinIO `RELEASE.2026-08-04T00-00-00Z` (community fork `pgsty/minio`).
9. Для бэкапов БД: CNPG-I плагин Barman Cloud установлен в `cnpg-system`
   ([`../databases/README.md`](../databases/README.md), чарт
   `cnpg/plugin-barman-cloud` 0.9.0 / app v0.16.0); внешний S3-совместимое
   хранилище (адрес и бакет/префикс — значения ключей `ENDPOINT_URL` и
   `DESTINATION_PATH` Secret `keycloak-db-backup-s3`, в git не хранятся;
   path-style) доступно с нод — то же, что у `dev-raspisatr/raspisatr-db`
   (change `keycloak-db-backup-external-s3`); Secret `keycloak-db-backup-s3`
   (ns `keycloak`, ключи `ACCESS_KEY_ID`/`ACCESS_SECRET_KEY`/`REGION` — те же
   значения, что в `dev-raspisatr/raspisatr-db-backup-s3`, плюс
   `DESTINATION_PATH`/`ENDPOINT_URL`) создан вручную (в git секрета нет,
   команда — ниже, create-if-missing). MinIO развёрнут по
   [`../backup/README.md`](../backup/README.md) (namespace `backup`, Service
   `minio` → `http://minio.backup.svc.cluster.local:9000`, LB-IP
   `192.168.88.215`), бакет `keycloak-db` и Secret `keycloak-db-backup`
   (ключи `ACCESS_KEY`/`SECRET_KEY`) остаются — в них старые копии до
   `20270101T033655`. Без плагина/секрета `keycloak-db-backup-s3` бэкапы
   `keycloak-db` будут падать. MinIO Client `mc` (пин
   `RELEASE.2025-08-13T08-35-41Z`, путь/установка — `../backup/README.md`,
   «Предварительные требования», п. 4; в Homebrew `mc` — Midnight Commander).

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

# CNPG-I плагин Barman Cloud (бэкапы через ObjectStore; подробно ../databases/README.md)
helm upgrade --install plugin-barman-cloud cnpg/plugin-barman-cloud \
  --namespace cnpg-system --version 0.9.0 \
  -f k8s/databases/plugin-barman-cloud/values.yaml

# учётные данные БД — вне git (CNPG читает username/password этого Secret при bootstrap)
kubectl -n keycloak create secret generic keycloak-db-credentials \
  --from-literal=username=keycloak \
  --from-literal=password="$(openssl rand -base64 24)" \
  --dry-run=client -o yaml | kubectl apply -f -

# кластер БД IdP: 2 инстанса (nuc1/nuc2), topolvm-thin-retain, анти-аффинити
# (параметры внешнего S3 подставляются из Secret скриптом apply-db-cluster.sh)
k8s/keycloak/apply-db-cluster.sh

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

### Бэкапы БД IdP (внешний S3 + CNPG-I плагин Barman Cloud)

С change `keycloak-db-backup-external-s3` новые базовые бэкапы и WAL-архив
`keycloak-db` пишутся во внешний S3-совместимый бакет (параметры —
`endpointURL`/`destinationPath` — хранятся в Secret, не в git):
`s3AddressingStyle: path` (RGW отдаёт бакет только path-style), сжатие
`data`/`wal` — `gzip`, retention `30d`. Это тот же бакет и те же учётные
данные, что у `dev-raspisatr/raspisatr-db`; barman кладёт объекты под
`destinationPath/<serverName>/`, поэтому бэкапы `keycloak-db` лежат в
`backups/keycloak-db/{base,wals}/...` и не пересекаются с
`backups/raspisatr-db/...`. Креды и параметры S3 — Secret
`keycloak-db-backup-s3` в namespace `keycloak` (ключи
`ACCESS_KEY_ID`/`ACCESS_SECRET_KEY`/`REGION`/`DESTINATION_PATH`/`ENDPOINT_URL`;
в git только placeholders). Старые копии `keycloak-db` (без сжатия, до
`20270101T033655`) остаются в MinIO (бакет `keycloak-db`, Secret
`keycloak-db-backup`): MinIO пока развёрнут, но новые бэкапы в него не
пишутся.

Порядок важен: CNPG-I плагин Barman Cloud (`k8s/databases/README.md`,
`cnpg-system`) → Secret `keycloak-db-backup-s3` (ns `keycloak`) →
`k8s/keycloak/apply-db-cluster.sh` (подставляет `DESTINATION_PATH`/
`ENDPOINT_URL` из Secret в шаблон `db-objectstore.yaml` и применяет
`ObjectStore keycloak-db-s3`, `spec.plugins` и `ScheduledBackup
keycloak-db-daily` с
`method: plugin`: ежедневный базовый бэкап в 00:00 + непрерывные бар-роллы
WAL во внешний S3, retention 30d). С change `keycloak-db-backup-plugin` нативный
`spec.backup.barmanObjectStore` удалён (deprecated в CNPG 1.31.0, удаляется в
1.32.0). В CNPG 1.31.0 расписание задаётся отдельным CRD `ScheduledBackup` —
поля `spec.backup.schedule` в CRD нет. `serverName: keycloak-db` передаётся
через `spec.plugins[0].parameters` (webhook плагина v0.16.0 запрещает его в
`ObjectStore.spec.configuration`) и даёт префикс `backups/keycloak-db/`.

```bash
# 1) CNPG-I плагин Barman Cloud (подробно ../databases/README.md; в закрытом
# контуре — /opt/offline/charts/plugin-barman-cloud-0.9.0.tgz)
helm upgrade --install plugin-barman-cloud cnpg/plugin-barman-cloud \
  --namespace cnpg-system --version 0.9.0 \
  -f k8s/databases/plugin-barman-cloud/values.yaml

# 2) Secret keycloak-db-backup-s3 — те же креды, что у dev-raspisatr/raspisatr-db
# (create-if-missing: существующий секрет не перезаписывается, значения не печатать)
if ! kubectl -n keycloak get secret keycloak-db-backup-s3 >/dev/null 2>&1; then
  kubectl -n dev-raspisatr get secret raspisatr-db-backup-s3 -o json \
    | jq '{apiVersion:"v1",kind:"Secret",metadata:{name:"keycloak-db-backup-s3",namespace:"keycloak"},type:"Opaque",data:.data}' \
    | kubectl apply -f -
else
  echo "secret keycloak/keycloak-db-backup-s3 уже существует — не перезаписывается"
fi
# Дополнить/обновить параметры внешнего S3 (значения задаются из менеджера
# паролей/текущего ObjectStore, в git не писать и не печатать):
: "${DESTINATION_PATH:?задайте значение из менеджера паролей}"
: "${ENDPOINT_URL:?задайте значение из менеджера паролей}"
kubectl -n keycloak patch secret keycloak-db-backup-s3 --type=merge \
  -p "$(jq -n --arg d "$DESTINATION_PATH" --arg e "$ENDPOINT_URL" \
    '{stringData:{DESTINATION_PATH:$d,ENDPOINT_URL:$e}}')"
unset DESTINATION_PATH ENDPOINT_URL
# Альтернатива — значения из env/placeholders (в git не писать):
#   kubectl -n keycloak create secret generic keycloak-db-backup-s3 \
#     --from-literal=ACCESS_KEY_ID="$ACCESS_KEY_ID" \
#     --from-literal=ACCESS_SECRET_KEY="$ACCESS_SECRET_KEY" \
#     --from-literal=REGION=default \
#     --from-literal=DESTINATION_PATH="$DESTINATION_PATH" \
#     --from-literal=ENDPOINT_URL="$ENDPOINT_URL" \
#     --dry-run=client -o yaml | kubectl apply -f -

# 3) кластер БД: ObjectStore + spec.plugins + расписание ScheduledBackup (method plugin)
k8s/keycloak/apply-db-cluster.sh --dry-run=server
k8s/keycloak/apply-db-cluster.sh
```

**Важно (change `fix-keycloak-db-objectstore-storage`):** `ObjectStore` вынесен
в `k8s/keycloak/db-objectstore.yaml` и исключён из include Argo CD Application
`keycloak` (`apps/keycloak/application.yaml` — только `db-cluster.yaml`,
`deployment.yaml`, `ciliumnetworkpolicy-admin-private.yaml`,
`httproute-public.yaml`): `argocd app sync keycloak` не трогает ObjectStore.
01.01.2027 ручной sync применил placeholder'ы `${DESTINATION_PATH}`/
`${ENDPOINT_URL}` → `ContinuousArchiving=False` (`Invalid s3 URL address`),
на `keycloak-db-2` накопилось 58 WAL-сегментов, а PVC 1Gi переполнился
(`pg_wal` 929M, `pg_rewind`: `No space left on device`). Лечение: ObjectStore →
`k8s/keycloak/apply-db-cluster.sh`, `Cluster.spec.storage.size: 5Gi` (PVC
расширены topolvm.io online; на `nuc2` освобождён orphan-LV
`pvc-45052334-4bb1-…` 1Gi), `pg_rewind` завершился, `keycloak-db-2` —
`streaming`-реплика, условия `Ready=True`/`ContinuousArchiving=True`.
Восстановление из бэкапа `20270101T035501` не требовалось: `keycloak-db-1`
остался primary со всеми данными. **Обновлять ObjectStore — только через
`apply-db-cluster.sh`**, не `kubectl apply -f db-objectstore.yaml` (placeholder'ы)
и не Argo CD.

Миграция/откат (change `keycloak-db-backup-external-s3`): смена `ObjectStore`
`keycloak-db-s3` не меняет PodSpec инстансов — поды БД не пересоздаются
(сайдкар перечитывает `ObjectStore` на лету). Откат на MinIO: вернуть в
`k8s/keycloak/db-objectstore.yaml` `ObjectStore` из истории (release-коммиты
`d58552d`/`c5de11d`, change `keycloak-db-backup-plugin`: `destinationPath:
s3://keycloak-db/`, `endpointURL: http://minio.backup.svc.cluster.local:9000`,
креды `keycloak-db-backup` `ACCESS_KEY`/`SECRET_KEY`, без сжатия) и
`kubectl apply`; новые копии во внешнем S3 остаются, старые — в MinIO;
Secret `keycloak-db-backup-s3` можно оставить/удалить вручную. MinIO и
`keycloak-db-backup` при этом должны оставаться развёрнутыми.

Исторически (change `keycloak-db-backup-plugin`): включение `spec.plugins`
меняло PodSpec инстансов (в поды добавлялся init-контейнер/сайдкар
`plugin-barman-cloud`), поэтому CNPG пересоздал поды `keycloak-db-*`; primary
оператор пересоздал in-place (`Primary is missing the WAL-archiver sidecar;
recreating it in place instead of switching over`, ~20 с), `currentPrimary`
сохранился. `primaryUpdateMethod: switchover` в манифесте остаётся для
последующих роллаутов.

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
deployment/keycloak`. Под IdP закреплён на `nuc1`/`nuc2` (`nodeAffinity`,
change `nuc3-node-memory-resilience`): на `nuc3` (4 CPU / ~3.9 GiB) под с
лимитом памяти `2Gi` не планируется. Лимит CPU `4` снимает троттлинг холодного
старта (`start` без `--optimized` пересобирает Quarkus-образ: при `limits.cpu 1`
старт занимал ~184 с и `startupProbe` с бюджетом 165 с убивал под →
`CrashLoopBackOff`; с 4 CPU старт ~45 с и укладывается в бюджет
`30 + 15×3 = 75` с). Helm-релиз `keycloak` остаётся в кластере (сервисы,
Gateway, HTTPRoute, ServiceAccount), но его StatefulSet удалён — при
`helm upgrade` чарт снова создаст StatefulSet, поэтому релиз лучше пометить
как удалённый: `helm -n keycloak uninstall keycloak` после удаления
StatefulSet (Deployment и остальные ресурсы — в git, не в релизе).

### 4. Доступ к консоли администратора (`/admin`) только из приватных сетей

Адрес `https://sso.homelab.lan/admin` (консоль и Admin REST API Keycloak)
должен быть доступен только источникам из приватных диапазонов:
`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `127.0.0.0/8`,
`fc00::/7`, `fe80::/10`, `::1/128`. Остальным источникам `/admin` и
`/admin/...` закрыты (Envoy отвечает `403`), а OIDC-пути (`/realms/...`,
`/resources/...`, `/realms/homelab/account/`) доступны всем.

Ограничение делает `CiliumClusterwideNetworkPolicy keycloak-admin-private-only`
(`ciliumnetworkpolicy-admin-private.yaml`) на `reserved:ingress`: Gateway API
не умеет матчить source IP в `HTTPRoute`, а Cilium Ingress/Gateway API
применяет L7-политику по исходному IP клиента. В `values.yaml` правило
`/admin` с `URLRewrite` удалено — HTTPRoute снова обслуживает `/` в Keycloak.

Применение (без `helm upgrade`, иначе чарт вернёт удалённый StatefulSet):

```bash
# HTTPRoute: только правило /
helm template keycloak codecentric/keycloakx --version 7.4.0 \
  --namespace keycloak -f k8s/keycloak/values.yaml \
  --show-only templates/httproute.yaml | kubectl apply -f -

# L7-политика: /admin только из приватных сетей
kubectl apply -f k8s/keycloak/ciliumnetworkpolicy-admin-private.yaml
```

Особенности политики (проверено на Cilium 1.20.5):

- `fromCIDRSet` и `fromEntities` в одном `ingress`-правиле смешивать нельзя
  (policy становится `Invalid`), поэтому правила разделены; `cluster`/`host`/
  `ingress` разрешают запросы с нод и из подов (их IP приватные, но Cilium
  различает их по identity);
- политика на `reserved:ingress` включает default-deny на egress, поэтому явно
  разрешены `egress` к `cluster`/`host` и loopback (`127.0.0.0/8`, `::1/128`);
- в `toPorts` кроме `80`/`443` указан диапазон `10000-20000`: локальные
  запросы с нод Cilium TPROXY перенаправляет в cilium-envoy на loopback-порт
  из этого диапазона (`cilium-dbg status`: `10000 redirects active on ports
  10000-20000`), иначе они получают `403`.

Проверка из LAN (`192.168.88.0/24`): `/admin/` → `302` на вход, `/admin/realms/
homelab/events` без токена → `401`. Отказ публичному источнику проверяется
временным исключением LAN-CIDR из политики: `/admin` → `403`, discovery →
`200`, после чего применяется финальный манифест. Резервный доступ
администратора — `kubectl -n keycloak port-forward svc/keycloak-http 18080:80`
с заголовком `Host: sso.homelab.lan`.

## Проверка

```bash
# БД IdP: 2 инстанса на nuc1/nuc2, есть primary
kubectl -n keycloak get pods -o wide
kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.status.currentPrimary}{"\n"}'

# IdP: под и Service с LB-IP
kubectl -n keycloak get pods
kubectl -n keycloak get svc keycloak-http

# discovery-документ (с ноутбука — если DNS/резолв смотрит на MikroTik)
curl -fsS -o /dev/null -w '%{http_code}\n' \
  https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration

# из LAN консоль и Admin REST API доступны (302 на вход, 401 без токена)
curl -sk -o /dev/null -w '%{http_code}\n' https://sso.homelab.lan/admin/
curl -sk -o /dev/null -w '%{http_code}\n' https://sso.homelab.lan/admin/realms/homelab/events

# TLS: сертификат от homelab-ca
openssl s_client -connect sso.homelab.lan:443 -servername sso.homelab.lan \
  </dev/null 2>/dev/null | openssl x509 -noout -issuer -subject -dates

# Бэкапы БД IdP: плагин/ObjectStore, расписание, объекты Backup, условия, бакет
kubectl -n keycloak get objectstore keycloak-db-s3
kubectl -n keycloak get cluster keycloak-db \
  -o jsonpath='{.spec.plugins[0].name}{" "}{.spec.plugins[0].isWALArchiver}{" "}{.spec.plugins[0].parameters.barmanObjectName}{" "}{.spec.plugins[0].parameters.serverName}{"\n"}'
kubectl -n keycloak get scheduledbackup keycloak-db-daily
kubectl -n keycloak get backups
kubectl -n keycloak get cluster keycloak-db \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status} ({.reason}: {.message}){"\n"}{end}'
kubectl -n cnpg-system get deploy plugin-barman-cloud
MC=/tmp/mc-minio-bin/mc.darwin-arm64.RELEASE.2025-08-13T08-35-41Z
# внешний S3 (endpoint/бакет и креды — из Secret, в вывод/файлы не печатать)
EP="$(kubectl -n keycloak get secret keycloak-db-backup-s3 -o jsonpath='{.data.ENDPOINT_URL}' | base64 -d)"
DP="$(kubectl -n keycloak get secret keycloak-db-backup-s3 -o jsonpath='{.data.DESTINATION_PATH}' | base64 -d)"
BUCKET="$(printf '%s' "$DP" | sed -E 's#^s3://([^/]+)/.*#\1#')"
EP_HOST="${EP#https://}"
AK="$(kubectl -n keycloak get secret keycloak-db-backup-s3 -o jsonpath='{.data.ACCESS_KEY_ID}' | base64 -d)"
SK="$(kubectl -n keycloak get secret keycloak-db-backup-s3 -o jsonpath='{.data.ACCESS_SECRET_KEY}' | base64 -d)"
MC_HOST_clo="https://${AK}:${SK}@${EP_HOST}" \
  $MC ls --recursive clo/${BUCKET}/backups/keycloak-db
unset AK SK EP DP BUCKET EP_HOST
# старые копии (до смены хранилища) остаются в MinIO:
$MC --config-dir /tmp/mc-minio ls --recursive local/keycloak-db
```

Ожидаемо:

- БД: 2 пода `keycloak-db-N` `Running` (`2/2`: `postgres` + init-сайдкар
  `plugin-barman-cloud`) на `nuc1`/`nuc2` (по одному на
  ноду, анти-аффинити `required`, `nodeAffinity` `nuc1`/`nuc2`,
  `synchronous.number: 1`), `currentPrimary` — имя одного из них;
- IdP: `keycloak-*` `1/1 Running` на `nuc1` или `nuc2` (не `nuc3`), 
  `resources` — `limits cpu 4 / memory 2Gi`, `startupProbe` 30/15/5/3
  (бюджет 75 с), `restartCount` 0 после холодного старта; `keycloak-http` —
  `EXTERNAL-IP 192.168.88.211`, порты `9000`, `80`, `443`;
- discovery отвечает `200` с каждой ноды и из LAN;
- из LAN `https://sso.homelab.lan/admin/` отвечает `302` (редирект на вход),
  `/admin/realms/homelab/events` — `401` (Admin REST API доступен); с
  неприватного IP эти пути отдают `403` (`CiliumClusterwideNetworkPolicy`);
- сертификат: `issuer=CN=homelab-ca`, `subject=CN=sso.homelab.lan`, SAN
  `DNS:sso.homelab.lan`, срок 365 дней;
- бэкапы: `ObjectStore keycloak-db-s3` есть; `spec.plugins[0]` —
  `barman-cloud.cloudnative-pg.io true keycloak-db-s3 keycloak-db`;
  `ScheduledBackup keycloak-db-daily` (`schedule: 0 0 0 * * *`, `method:
  plugin`, `pluginConfiguration.name: barman-cloud.cloudnative-pg.io`),
  `kubectl -n keycloak get backups` — есть `Backup` в `phase: completed`
  (`method: plugin`), условия кластера — `Ready=True`,
  `ContinuousArchiving=True`, `LastBackupSucceeded=True`; во внешнем S3 —
  `backups/keycloak-db/base/<backupId>/{backup.info,data.tar.gz}` и
  `backups/keycloak-db/wals/<timeline>/<segment>.gz` (gzip); старые копии —
  в MinIO (`keycloak-db/{base,wals}/...`, без сжатия; проверка —
  [`../backup/README.md`](../backup/README.md)).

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

Факт 17.12.2026 (changes `restrict-idp-admin-console` и
`idp-admin-console-private-ips`): правило `/admin` с `URLRewrite` из HTTPRoute
удалено, HTTPRoute снова обслуживает `/`. Добавлена `CiliumClusterwideNetworkPolicy
keycloak-admin-private-only` (`Valid: True`): с ноутбука LAN (`192.168.88.109`)
`/admin/` → `302`, `/admin/realms/homelab/events` → `401`, discovery и
`/realms/homelab/account/` → `200`; с `nuc1`/`nuc3` `/admin/` → `302`, discovery
→ `200`; при временном исключении LAN-CIDR из политики `/admin` и
`/admin/realms/...` → `403`, discovery/account → `200`; поды Keycloak и БД не
перезапускались (`RESTARTS 0`).

> **Принятое ограничение (расхождение с design.md):** порт 80 отдаёт тот же контент
> по HTTP (200), а не редиректит на 443: Keycloak 26 (Quarkus) не умеет
> HTTP→HTTPS редирект без внешнего прокси. Браузер разработчика открывает
> `https://sso.homelab.lan` (issuer и `--hostname` — https), порт 80 не
> используется; решение — принять как ограничение без изменений (согласовано
> с оператором 15.12.2026).

> **Публичный вход и hostname (24.12.2026, change `open-external-grafana-sso`):**
> `k8s/keycloak/deployment.yaml` запускает Keycloak с
> `--hostname=https://sso.homelab.rupreht.ru`. Публичный вход — Gateway
> `public-gateway` (ns `gateway-system`, LB-IP `192.168.88.214`, wildcard
> `*.homelab.rupreht.ru`, TLS Let's Encrypt) через `httproute-public.yaml`
> (из ns `keycloak`, `allowedRoutes` пускает `keycloak`). LAN-алиас
> `https://sso.homelab.lan` (`.211`, `keycloak-gateway`, TLS `homelab-ca`)
> сохранён; редиректы ведут на публичный issuer. Discovery на обоих именах
> отдаёт `issuer=https://sso.homelab.rupreht.ru/realms/homelab`. В LAN публичное
> имя резолвится в `.214` (MikroTik `mikrotik/dns-static-sso.rsc`), поэтому ноды,
> поды (CoreDNS), API-сервер, Argo CD и Grafana ходят на него без WAN-hairpin.
> `/admin` с публичных адресов — `403` (политика `keycloak-admin-private-only`
> действует и на `.214`), из LAN — `302`/`401`. Доверие TLS к публичному IdP —
> Let's Encrypt ISRG Root X1 (`tls/letsencrypt-root-x1.crt`), не `homelab-ca`.
> Realm: включён `bruteForceProtected`, клиент `grafana` — redirect URI
> `https://grafana.homelab.rupreht.ru/login/generic_oauth` и post-logout
> `https://grafana.homelab.rupreht.ru/*` (LAN-URI сохранены).
>
> Факт 24.12.2026: Keycloak под перезапущен, discovery — `200` (`issuer`
> публичный) из LAN и снаружи (внешний хост), `sso.homelab.lan` — `200`,
> `/admin/` снаружи — `403`, из LAN — `302`/`401`; OIDC-вход `kubelogin`
> (issuer публичный) и Grafana SSO проверены.

Факт 01.01.2027 (change `keycloak-db-backup-s3`, бэкапы БД IdP): MinIO
развёрнут (`minio-9859bcd68-nw6s8` `1/1 Running` на `nuc2`, PVC `minio-data`
10Gi `topolvm-thin`, LB-IP `192.168.88.215`, health `200`), секреты
`minio-root`/`keycloak-db-backup` созданы, бакет `keycloak-db` есть;
`Cluster keycloak-db` применён с `spec.backup` и `ScheduledBackup
keycloak-db-daily`, поды `keycloak-db-1`/`keycloak-db-2` не перезапускались
(`restarts=0`, `startTime` прежние), `currentPrimary=keycloak-db-2`; тестовые
`Backup` `keycloak-db-test-1`/`keycloak-db-test-2` — `phase: completed`,
`keycloak-db-test-bad` (временно испорченный `SECRET_KEY`) — `phase: failed`,
`error: exit status 1`, после восстановления секрета снова `completed`;
`pg_switch_wal()` → `11/F0000880`, в бакете — basebackup и WAL-сегмент
`keycloak-db/wals/0000000900000011/0000000900000011000000F0`; условия кластера
`LastBackupSucceeded=True`, логи Keycloak без ошибок соединений.

Факт 01.01.2027 (change `keycloak-db-backup-plugin`, переход на CNPG-I плагин
Barman Cloud): в `cnpg-system` обновлён релиз `plugin-barman-cloud` 0.9.0 /
app v0.16.0 (образы контроллера и sidecar — из приватного registry
`192.168.88.210:5000/cloudnative-pg/` с тегами/дайджестами); применены
`ObjectStore keycloak-db-s3`, `Cluster keycloak-db` (`spec.plugins`
`barman-cloud.cloudnative-pg.io true keycloak-db-s3 keycloak-db`, `spec.backup`
пуст, `primaryUpdateMethod: switchover`) и `ScheduledBackup keycloak-db-daily`
(`0 0 0 * * * plugin barman-cloud.cloudnative-pg.io`). Поды `keycloak-db-1`/
`keycloak-db-2` пересозданы с init-сайдкаром `plugin-barman-cloud` (оба `2/2
Running`, `restarts=0`); primary `keycloak-db-2` пересоздан оператором in-place
(без switchover: `Primary is missing the WAL-archiver sidecar; recreating it in
place instead of switching over`), `currentPrimary=keycloak-db-2`; условия
`Ready=True`, `ContinuousArchiving=True`, `LastBackupSucceeded=True`.
`Backup keycloak-db-plugin-test` (`method: plugin`) → `phase: completed`
(`backupId: 20270101T032648`), в бакете появились
`keycloak-db/base/20270101T032648/{backup.info,data.tar}` и WAL
`keycloak-db/wals/0000000900000012/000000090000001200000003`; `pg_switch_wal()`
→ `12/40030D0`, архивирован `…0004`; старые объекты в бакете на месте; IdP
discovery — `200`, `SELECT count(*) FROM user_entity` → `2`.

Факт 01.01.2027 (change `keycloak-db-backup-external-s3`, перевод бэкапов на
внешний S3): Secret `keycloak/keycloak-db-backup-s3` создан
create-if-missing копированием значений из `dev-raspisatr/raspisatr-db-backup-s3`
(ключи `ACCESS_KEY_ID ACCESS_SECRET_KEY REGION`, sha256 значений совпадает,
`git grep -F` по значениям пуст). `k8s/keycloak/apply-db-cluster.sh --dry-run=server` и
`k8s/keycloak/apply-db-cluster.sh` — `configured`;
`ObjectStore keycloak-db-s3` → `${DESTINATION_PATH} ${ENDPOINT_URL} path 30d`
(значения совпадают с ключами Secret `DESTINATION_PATH`/`ENDPOINT_URL`;
`s3Credentials` — `keycloak-db-backup-s3/{ACCESS_KEY_ID,ACCESS_SECRET_KEY,REGION}`,
`data=gzip wal=gzip`); `spec.plugins[0]` — `barman-cloud.cloudnative-pg.io true
keycloak-db-s3 keycloak-db`; `ScheduledBackup` — `0 0 0 * * * plugin
barman-cloud.cloudnative-pg.io`. Поды `keycloak-db-1`/`keycloak-db-2` не
пересоздавались (`2/2 Running`, `restarts=0`, `startTime`
`2027-01-01T03:25:22Z`/`2027-01-01T03:25:55Z` те же;
`keycloak-67fb9fd967-dz47l` — `2026-12-26T19:37:33Z`), `currentPrimary=keycloak-db-2`,
условия `Ready=True`, `ContinuousArchiving=True`, `LastBackupSucceeded=True`,
IdP discovery — `200`, `SELECT count(*) FROM user_entity` → `2`.
`Backup keycloak-db-s3-test` (`method: plugin`) → `phase: completed`
(`backupId: 20270101T035304`); во внешнем S3 появились
`backups/keycloak-db/base/20270101T035304/{backup.info,data.tar.gz}`
(1.4KiB/4.5MiB), объекты `backups/raspisatr-db/` не тронуты (последний base
`raspisatr-db/base/20270101T030001/` на месте, ни один из 53 базовых объектов
в бакете не исчез), старые объекты в MinIO на месте (в MinIO после смены
появился только один WAL-сегмент `…0009`, заархивированный в момент
переключения конфигурации). `pg_switch_wal()` на primary → `12/A000880`, во
внешнем S3 — `backups/keycloak-db/wals/0000000900000012/00000009000000120000000A.gz`;
`ContinuousArchiving=True`, логи CNPG/сайдкара без ошибок бэкапа/архива.
Негативный тест: временно испорчен `ACCESS_SECRET_KEY` в
`keycloak-db-backup-s3` → `Backup keycloak-db-s3-bad` → `failed`, `error: rpc
error: code = Unknown desc = exit status 1`, `LastBackupSucceeded=False
LastBackupFailed`; во время окна IdP discovery — `200`, поды `Running`,
`RESTARTS 0`; секрет восстановлен побайтово (sha256 значений совпадают),
`Backup keycloak-db-s3-ok` → `completed` (`backupId: 20270101T035501`),
`LastBackupSucceeded=True`. Откат на MinIO (revert `ObjectStore` из истории
change `keycloak-db-backup-plugin` + `kubectl apply`) не выполнялся — MinIO и
`keycloak-db-backup` остаются развёрнутыми, старые копии на месте.

Факт 01.01.2027 (change `keycloak-db-backup-external-s3-secrets`): значения
`destinationPath`/`endpointURL` убраны из git-файлов в Secret
`keycloak/keycloak-db-backup-s3` (добавлены ключи `DESTINATION_PATH`/`ENDPOINT_URL`,
ключи теперь `ACCESS_KEY_ID ACCESS_SECRET_KEY DESTINATION_PATH ENDPOINT_URL
REGION`; значения не выводились). Манифест `db-cluster.yaml` — с placeholders,
применён `k8s/keycloak/apply-db-cluster.sh --dry-run=server` → `objectstore ...
unchanged (server dry run)`, `cluster ... configured (server dry run)`,
`scheduledbackup ... unchanged (server dry run)`, затем `apply-db-cluster.sh` →
`unchanged`/`configured`/`unchanged` (повторный запуск — тот же вывод).
`ObjectStore` совпадает со значениями Secret (`path 30d`) → `objectstore
matches Secret: ok`; поды `keycloak-db-1`/`keycloak-db-2` — `Running`, `RESTARTS
0`; условия `Ready=True`, `ContinuousArchiving=True`, `LastBackupSucceeded=True`;
`Backup keycloak-db-s3-test` — `completed (method: plugin)`.

## Клиенты и группы realm для SSO (живой realm)

`k8s/keycloak/realm-homelab.json` импортируется только при первом подъёме;
живой realm `homelab` приводится к нему командами Admin REST (или консолью).
Для `grafana` (change `grafana-sso-keycloak`) нужны: группа `grafana-users`,
клиент `grafana` (confidential, redirect
`https://grafana.homelab.lan/login/generic_oauth`, scopes
`profile,email,groups`, мапперы `preferred_username` и `audience-grafana`,
`post.logout.redirect.uris: https://grafana.homelab.lan/*`) и его client
secret — в git секрет не попадает, переносится в Secret
`monitoring/grafana-oauth` (ключ `GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET`, команда —
[`../monitoring/README.md`](../monitoring/README.md), «Установка», шаг 2.6).

Доступ к Admin REST — только из приватных сетей
(`CiliumClusterwideNetworkPolicy`); токен — из realm `master` (учётная запись
постоянного администратора оператора). Если постоянного администратора под
рукой нет, используется штатная процедура Keycloak 26 — временный админ в
`master` (удалить после работ):

```bash
# временный админ в master (в поде Keycloak; health/metrics/http выключены,
# чтобы не конфликтовать с портом 9000 уже запущенного сервера)
kubectl -n keycloak exec deploy/keycloak -- env KC_TMP_ADMIN_PASSWORD='<temp-password>' \
  KC_HEALTH_ENABLED=false KC_METRICS_ENABLED=false KC_HTTP_ENABLED=false \
  /opt/keycloak/bin/kc.sh bootstrap-admin user \
  --username grafana-sso-temp --password:env KC_TMP_ADMIN_PASSWORD --no-prompt
```

```bash
# токен администратора (master realm)
ADMIN_TOKEN=$(curl -fsS -X POST https://sso.homelab.lan/realms/master/protocol/openid-connect/token \
  -d client_id=admin-cli --data-urlencode username="$KC_ADMIN_USER" \
  --data-urlencode password="$KC_ADMIN_PASSWORD" -d grant_type=password | jq -r .access_token)

# группа grafana-users (create-if-missing)
curl -fsS -H "Authorization: Bearer $ADMIN_TOKEN" \
  'https://sso.homelab.lan/admin/realms/homelab/groups?search=grafana-users' \
  | jq -e 'any(.[]; .name=="grafana-users")' >/dev/null \
  || curl -fsS -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
    -d '{"name":"grafana-users"}' https://sso.homelab.lan/admin/realms/homelab/groups

# клиент grafana (create-if-missing / update): payload — объект из realm-homelab.json
python3 - <<'PY' > /tmp/grafana-client.json
import json; d=json.load(open('k8s/keycloak/realm-homelab.json'))
print(json.dumps(next(c for c in d['clients'] if c['clientId']=='grafana'), ensure_ascii=False))
PY
CID=$(curl -fsS -H "Authorization: Bearer $ADMIN_TOKEN" \
  'https://sso.homelab.lan/admin/realms/homelab/clients?clientId=grafana' | jq -r '.[0].id // empty')
if [ -z "$CID" ]; then
  curl -fsS -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
    --data @/tmp/grafana-client.json https://sso.homelab.lan/admin/realms/homelab/clients
  CID=$(curl -fsS -H "Authorization: Bearer $ADMIN_TOKEN" \
    'https://sso.homelab.lan/admin/realms/homelab/clients?clientId=grafana' | jq -r '.[0].id')
else
  curl -fsS -X PUT -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
    --data @/tmp/grafana-client.json "https://sso.homelab.lan/admin/realms/homelab/clients/$CID"
fi
rm -f /tmp/grafana-client.json

# client secret (в git не печатать; перенести в Secret monitoring/grafana-oauth)
curl -fsS -H "Authorization: Bearer $ADMIN_TOKEN" \
  "https://sso.homelab.lan/admin/realms/homelab/clients/$CID/client-secret" | jq -r .value
```

**Требования к пользователям realm (SSO-клиенты: Grafana и др.):** у
пользователя должны быть уникальный `email` (например `<логин>@homelab.lan`) и
`emailVerified: true` — Grafana generic_oauth без claim `email` не создаёт
учётную запись (вход отклоняется); `email` задаётся при создании/правке
пользователя в консоли или Admin REST. Пароли — вне git, не менее 12 символов
с 1 спецсимволом (действующая `passwordPolicy` живого realm).

Проверка (факт `24.12.2026`, после change `open-external-grafana-sso`): клиент
`grafana` — `publicClient: false`,
`redirectUris: [https://grafana.homelab.rupreht.ru/login/generic_oauth, https://grafana.homelab.lan/login/generic_oauth]`,
`post.logout.redirect.uris: https://grafana.homelab.rupreht.ru/*##https://grafana.homelab.lan/*`,
`defaultClientScopes: [profile, groups, email]`, мапперы `preferred_username`,
`audience-grafana`; группа `grafana-users` есть; в id_token/userinfo приходит
claim `groups` (`["grafana-users"]` у тестового пользователя); временный
админ `grafana-sso-temp` после работ удалён.

## Перевыпуск сертификата

Публичный сертификат `*.homelab.rupreht.ru` (для `sso.homelab.rupreht.ru`,
`grafana.homelab.rupreht.ru`, `raspisatr.homelab.rupreht.ru`) продлевается
автоматически cert-manager (`Certificate raspisatr-tls`,
`k8s/gateway-api/tls/letsencrypt.yaml`, `renewBefore: 720h`), доверие — системный
ISRG Root X1 и `tls/letsencrypt-root-x1.crt`; ручных действий нет.

Ниже — про внутренний сертификат LAN-алиаса `sso.homelab.lan` (`.211`,
`keycloak-tls`, `homelab-ca`): плановый перевыпуск — **за неделю до истечения**
`notAfter` (проверить:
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
k8s/keycloak/apply-db-cluster.sh

# 2) rolling-апгрейд реплик по одной: сначала реплики, затем переключение
kubectl -n keycloak rollout restart statefulset/keycloak-db
kubectl -n keycloak wait pod/keycloak-db-3 --for=jsonpath='{.status.phase}'=Running --timeout=300s
kubectl -n keycloak rollout status statefulset/keycloak-db --timeout=600s
```

Ожидаемо (после change `nuc3-node-memory-resilience`):
`kubectl -n keycloak get pods -o wide` — два пода БД `1/1 Running` на
`nuc1`/`nuc2` с образом
`ghcr.io/cloudnative-pg/postgresql:18.7-system-trixie`; версия в
`keycloak-db`: `kubectl -n keycloak exec keycloak-db-1 -- postgres --version` →
`postgres (PostgreSQL) 18.7`. Откат: вернуть `imageName` на предыдущий пин
(`18.0-system-trixie`) и повторить `kubectl apply` + `rollout restart` —
каталог данных 18.x обратно совместим.

## Синхронная репликация БД IdP

Кластер `keycloak-db` использует кворумную синхронную репликацию
(`.spec.postgresql.synchronous` в `db-cluster.yaml`): commit ждёт подтверждения
**одного** синхронного standby (при 2 инстансах — primary + 1 standby,
`number: 1`; change `nuc3-node-memory-resilience`; раньше было 2 standby при 3
инстансах), а при потере реплики число синхронных деградирует до доступного
(`dataDurability: preferred`) — кластер не блокирует записи. Это заменило
устаревшие `minSyncReplicas: 1` /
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
`homelab` → Events. Адрес `https://sso.homelab.lan/admin/` доступен только из
приватных сетей (change `idp-admin-console-private-ips`); из LAN консоль и
Admin REST API открываются напрямую, резервный путь — port-forward:

```bash
# из LAN (192.168.88.0/24): консоль и Admin REST API
curl -sk -o /dev/null -w '%{http_code}\n' https://sso.homelab.lan/admin/
curl -fsS -H "Authorization: Bearer $ADMIN_TOKEN" \
  "https://sso.homelab.lan/admin/realms/homelab/events?type=LOGIN_ERROR&max=5"

# резервно — через port-forward:
kubectl -n keycloak port-forward svc/keycloak-http 18080:80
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
- **Полная потеря кластера.** Пользователи и пароли IdP не восстанавливаются
  из git: realm `homelab`, клиент `kubernetes`, мапперы и группы
  воспроизводятся из git (`realm-homelab.json`), пользователей пересоздаёт
  администратор в консоли (пароли — вне git). С 01.01.2027 (change
  `keycloak-db-backup-external-s3`) данные БД IdP восстанавливаются из бэкапов
  внешнего S3 (endpoint и бакет/префикс — из Secret `keycloak-db-backup-s3`,
  ключи `ENDPOINT_URL`/`DESTINATION_PATH`; префикс `backups/keycloak-db/`;
  CNPG-I плагин Barman Cloud,
  `externalClusters[].plugin`) по процедуре
  [`../backup/README.md`](../backup/README.md); старые копии до
  `20270101T033655` остаются в MinIO (бакет `keycloak-db`). Риски: внешняя
  зависимость от внешнего S3, общие с `raspisatr-db` ключи доступа к S3,
  данные IdP — во внешнем S3 в РФ, без шифрования бэкапов; MinIO — один том
  TopoLVM на `nuc2`, community fork `pgsty/minio`.
- **Закрытый контур.** Образы и чарты фичи — в `images/common/images.list` и
  офлайн-наборе; без них установка/поды упадут в `ImagePullBackOff` (доступ в
  интернет на нодах не предполагается). На момент раскатки 15.12.2026 образы
  тянулись из сети (в офлайн-набор добавлены шагом 1.2; golden-образ ноды
  требуется пересобрать).
- **Порт 80 не редиректит на 443** (Keycloak 26 без внешнего прокси не умеет
  HTTP→HTTPS) — принято как ограничение: браузер разработчика открывает
  `https://sso.homelab.lan`, порт 80 не используется.
- **Консоль администратора только из приватных сетей.** `/admin` и
  `/admin/...` на `https://sso.homelab.lan` доступны с `10.0.0.0/8`,
  `172.16.0.0/12`, `192.168.0.0/16`, `127.0.0.0/8`, `fc00::/7`, `fe80::/10`,
  `::1/128`; остальным источникам — `403` (change
  `idp-admin-console-private-ips`). Если WAN-трафик на MikroTik SNAT-ится в
  приватный адрес, он будет выглядеть приватным — это ограничение IP-allowlist;
  политика глобальна для `reserved:ingress` и разрешает порты
  `80`/`443`/`10000-20000` (диапазон proxy-портов Cilium).

## Удаление

```bash
# Helm-релиз keycloak удалён при миграции на Deployment (см. «Deployment IdP»):
# StatefulSet чарта заменён на k8s/keycloak/deployment.yaml (в git).
helm uninstall keycloak -n keycloak   # если релиз ещё существует
kubectl delete -f k8s/keycloak/deployment.yaml
kubectl delete -f k8s/keycloak/db-cluster.yaml
kubectl -n keycloak delete pvc -l cnpg.io/cluster=keycloak-db
kubectl delete ciliumclusterwidenetworkpolicy keycloak-admin-private-only --ignore-not-found
kubectl delete namespace keycloak --ignore-not-found
```

Секрет `keycloak-db-backup-s3` удаляется вместе с namespace `keycloak` (или
`kubectl -n keycloak delete secret keycloak-db-backup-s3 --ignore-not-found`).
MinIO и старые копии в бакете `keycloak-db` удаляются отдельно —
[`../backup/README.md`](../backup/README.md), «Удаление».

Данные IdP (пользователи, пароли) при удалении PVC теряются: realm, клиент,
мапперы и группы воспроизводятся из git, пользователей пересоздаёт
администратор. DNS-запись убирается на MikroTik
(`/ip dns static remove [find name=sso.homelab.lan]`).

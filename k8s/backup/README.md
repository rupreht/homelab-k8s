# backup (MinIO) — S3-совместимое хранилище для бэкапов CNPG (keycloak-db)

MinIO в namespace `backup` — S3-совместимый object store, в который кластер
CloudNativePG `keycloak-db` (`k8s/keycloak/db-cluster.yaml`) складывает
базовые бэкапы (`base/`) и бар-роллы WAL (`wals/`) через CNPG-I плагин
Barman Cloud (`barman-cloud.cloudnative-pg.io`, ObjectStore `keycloak-db-s3`
и `spec.plugins`; change `keycloak-db-backup-plugin` — взамен deprecated
`spec.backup.barmanObjectStore`). Доступ из LAN — по LB-IP `192.168.88.215`
(порт `9000` S3 API, `9001` консоль) и внутри кластера — по
`http://minio.backup.svc.cluster.local:9000`.

## Файлы

| Файл | Назначение |
| --- | --- |
| `minio.yaml` | Namespace `backup`; PVC `minio-data` (10Gi, `topolvm-thin`, RWO); Deployment `minio` (1 реплика, `Recreate`, `nodeSelector: nuc2`, образ `192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z` по дайджесту, env из Secret `minio-root`); Service `minio` (ClusterIP + LB-IP `192.168.88.215`, `bgp: advertise`, порты `9000`/`9001`) |
| `README.md` | этот документ |

Связанные файлы вне каталога: `k8s/keycloak/db-cluster.yaml` (`ObjectStore
keycloak-db-s3` с `retentionPolicy: "30d"`, `Cluster` с `spec.plugins`
(в параметрах `barmanObjectName: keycloak-db-s3`, `serverName: keycloak-db`) и
`ScheduledBackup keycloak-db-daily` с cron `0 0 0 * * *` и `method: plugin`),
`k8s/databases/README.md` (CNPG-I плагин Barman Cloud в `cnpg-system`),
`images/common/images.list` (пин образа MinIO), `docs/plan.md` (LB-IP `.215`),
`docs/versions.md` (пин и журнал), [`../keycloak/README.md`](../keycloak/README.md)
(бэкапы БД IdP).

## Схема

```text
  keycloak-db (CNPG 1.31.0, ns keycloak)
    ├─ ObjectStore keycloak-db-s3 ──┐  (секрет keycloak-db-backup: ACCESS_KEY/SECRET_KEY)
    ├─ spec.plugins: barman-cloud.cloudnative-pg.io (isWALArchiver: true,
    │    barmanObjectName: keycloak-db-s3, serverName: keycloak-db)
    └─ ScheduledBackup keycloak-db-daily (cron 0 0 0 * * *, method: plugin)
                                       ▼
        http://minio.backup.svc.cluster.local:9000  (Service minio:9000)
                                       │
                          Deployment minio (1 реплика, nuc2)
                                       │  PVC minio-data 10Gi (topolvm-thin, RWO)
                                       ▼  /data (том TopoLVM на nuc2)
                              бакет keycloak-db
                                keycloak-db/base/<backupId>/backup.info, data.tar
                                keycloak-db/wals/<timeline-16>/<wal-segment>
                                       ▲
  LAN-клиент (mc): http://192.168.88.215:9000 ──┘ (LB-IP Cilium LB IPAM + BGP)
```

## Предварительные требования

1. Кластер Kubernetes v1.36.x, Cilium 1.20.5 с LB IPAM и BGP-анонсами
   (`k8s/cilium/README.md`), пул `192.168.88.200–240`; адрес `192.168.88.215`
   свободен (на 01.01.2027 заняты `.210`–`.214`: registry, keycloak-gateway,
   monitoring-gateway, argocd-gateway, public-gateway).
2. TopoLVM установлен, StorageClass `topolvm-thin` есть
   (`kubectl get sc topolvm-thin`; `k8s/storage/topolvm/README.md`).
3. Образ MinIO есть в приватном registry:
   `192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z` (дайджест
   manifest list `sha256:b6bfe7239bfc83fb90d31612d9704d86039dd714f7904b3f1ad68f211e602372`),
   см. `images/common/images.list`; на нодах — `/opt/offline/images/
   minio-RELEASE.2026-08-04T00-00-00Z.tar` (команды в «Установке», шаг 1).
4. Для работы с бакетом с рабочей машины — MinIO Client `mc` (в кластер не
   ставится). Использован официальный релиз **RELEASE.2025-08-13T08-35-41Z**
   (бинарник `mc.darwin-arm64.RELEASE.2025-08-13T08-35-41Z` из GitHub release
   `minio/mc`, sha256 `a877fd0c183409da9f20f9d6e1811987298bbbca1aa03428eebdffba79fb9445`);
   в Homebrew `mc` может оказаться Midnight Commander — проверяйте `mc --version`.
   Конфиг — временный каталог `/tmp/mc-minio`.
5. Оператор CNPG 1.31.0 и CNPG-I плагин Barman Cloud 0.9.0 / v0.16.0
   установлены (`k8s/databases/README.md`, namespace `cnpg-system`), кластер
   `keycloak-db` работает (`k8s/keycloak/README.md`). Без плагина CRD
   `objectstores.barmancloud.cnpg.io` и `spec.plugins` в кластере не работают.
6. Созданы вручную (в git только placeholders и команды): Secret `minio-root`
   (ns `backup`: `MINIO_ROOT_USER`/`MINIO_ROOT_PASSWORD`) и Secret
   `keycloak-db-backup` (ns `keycloak`: `ACCESS_KEY`/`SECRET_KEY` — те же
   root-креды MinIO), бакет `keycloak-db`.

## Установка

Порядок важен: образ в registry/на нодах → `minio.yaml` → секреты → бакет →
CNPG-I плагин Barman Cloud (`k8s/databases/README.md`) → `ObjectStore` +
`spec.plugins` в `k8s/keycloak/db-cluster.yaml` (без бакета/секрета бэкапы
падают; без MinIO кластер БД работает, но бэкапы не идут).

### 1. Образ: приватный registry и `/opt/offline/images/`

Официальные образы MinIO недоступны (quay.io → `401`, docker.io → not found),
используется community fork `docker.io/pgsty/minio`. Копия в registry (без
`--platform`, чтобы сохранить manifest list):

```bash
crane copy --insecure docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z \
  192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z
crane digest --insecure 192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z
```

Ожидаемо: `sha256:b6bfe7239bfc83fb90d31612d9704d86039dd714f7904b3f1ad68f211e602372`
(совпадает с `crane digest docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z`).

Офлайн-путь для нод (`/opt/offline/images/`, как у остальных компонентов):

```bash
crane pull --platform linux/amd64 docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z \
  /tmp/minio-RELEASE.2026-08-04T00-00-00Z.tar
for ip in 11 12 13; do
  scp /tmp/minio-RELEASE.2026-08-04T00-00-00Z.tar 192.168.88.$ip:/tmp/
  ssh 192.168.88.$ip 'sudo install -d -m 0755 /opt/offline/images \
    && sudo mv /tmp/minio-RELEASE.2026-08-04T00-00-00Z.tar /opt/offline/images/ \
    && sudo ctr -n k8s.io images import /opt/offline/images/minio-RELEASE.2026-08-04T00-00-00Z.tar \
    && sudo ctr -n k8s.io images ls -q | grep minio'
done
```

Проверка:

```bash
for ip in 11 12 13; do
  ssh 192.168.88.$ip 'ls -l /opt/offline/images/minio-RELEASE.2026-08-04T00-00-00Z.tar \
    && sudo -n ctr -n k8s.io images ls -q | grep minio'
done
```

Ожидаемо: на каждой ноде tar 54 526 464 Б и строка
`docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z` в containerd.

### 2. Применить `minio.yaml`

```bash
kubectl apply --dry-run=client -f k8s/backup/minio.yaml
kubectl apply -f k8s/backup/minio.yaml
```

### 3. Секреты MinIO (вне git, только shell-переменные)

Root-креды генерируются случайно и не записываются в файлы/репозиторий;
`keycloak-db-backup` получает те же значения из существующего `minio-root`
(design D3). Блоки ниже — **create-if-missing**: существующие секреты не
перезаписываются, повторный запуск безопасен (ничего не меняет):

```bash
if ! kubectl -n backup get secret minio-root >/dev/null 2>&1; then
  MINIO_ROOT_USER="$(openssl rand -hex 16)"
  MINIO_ROOT_PASSWORD="$(openssl rand -hex 24)"
  kubectl -n backup create secret generic minio-root \
    --from-literal=MINIO_ROOT_USER="$MINIO_ROOT_USER" \
    --from-literal=MINIO_ROOT_PASSWORD="$MINIO_ROOT_PASSWORD" \
    --dry-run=client -o yaml | kubectl apply -f -
  unset MINIO_ROOT_USER MINIO_ROOT_PASSWORD
else
  echo "secret backup/minio-root уже существует — не перезаписывается"
fi

if ! kubectl -n keycloak get secret keycloak-db-backup >/dev/null 2>&1; then
  MINIO_ROOT_USER="$(kubectl -n backup get secret minio-root \
    -o jsonpath='{.data.MINIO_ROOT_USER}' | base64 -d)"
  MINIO_ROOT_PASSWORD="$(kubectl -n backup get secret minio-root \
    -o jsonpath='{.data.MINIO_ROOT_PASSWORD}' | base64 -d)"
  kubectl -n keycloak create secret generic keycloak-db-backup \
    --from-literal=ACCESS_KEY="$MINIO_ROOT_USER" \
    --from-literal=SECRET_KEY="$MINIO_ROOT_PASSWORD" \
    --dry-run=client -o yaml | kubectl apply -f -
  unset MINIO_ROOT_USER MINIO_ROOT_PASSWORD
else
  echo "secret keycloak/keycloak-db-backup уже существует — не перезаписывается"
fi
```

Секрет `minio-root` должен существовать до старта пода MinIO (иначе
`CreateContainerConfigError`). **Ротация кредов (только осознанно):**
`MINIO_ROOT_USER`/`MINIO_ROOT_PASSWORD` передаются в под MinIO как env и не
перечитываются на лету — после смены кредов выполните
`kubectl -n backup rollout restart deploy/minio` и обновите значения в
`keycloak-db-backup`, иначе бэкапы начнут падать с `SignatureDoesNotMatch`.

### 4. Создать бакет `keycloak-db`

```bash
export MINIO_ROOT_USER="$(kubectl -n backup get secret minio-root \
  -o jsonpath='{.data.MINIO_ROOT_USER}' | base64 -d)"
export MINIO_ROOT_PASSWORD="$(kubectl -n backup get secret minio-root \
  -o jsonpath='{.data.MINIO_ROOT_PASSWORD}' | base64 -d)"

MC=/tmp/mc-minio-bin/mc.darwin-arm64.RELEASE.2025-08-13T08-35-41Z  # путь к MinIO Client
$MC --config-dir /tmp/mc-minio alias set local http://192.168.88.215:9000 \
  "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD"
$MC --config-dir /tmp/mc-minio mb --ignore-existing local/keycloak-db
$MC --config-dir /tmp/mc-minio ls local/keycloak-db
unset MINIO_ROOT_USER MINIO_ROOT_PASSWORD
```

Ожидаемо: `Bucket created successfully` (или без изменений при повторе),
`ls local/keycloak-db` — пусто/объекты бэкапов.

### 5. Включить бэкапы в `k8s/keycloak/db-cluster.yaml` (CNPG-I плагин)

```bash
kubectl apply --dry-run=server -f k8s/keycloak/db-cluster.yaml
kubectl apply -f k8s/keycloak/db-cluster.yaml
```

Применяются `ObjectStore keycloak-db-s3` (`endpointURL:
http://minio.backup.svc.cluster.local:9000`, `destinationPath:
s3://keycloak-db/`, `retentionPolicy: "30d"`, креды из `keycloak-db-backup`,
sidecar-ресурсы `10m/64Mi … 200m/256Mi`, compression не задан — без сжатия,
как прежние data.tar/WAL), `Cluster keycloak-db` с `spec.plugins`
(`barman-cloud.cloudnative-pg.io`, `isWALArchiver: true`, `parameters:
{barmanObjectName: keycloak-db-s3, serverName: keycloak-db}`;
`spec.backup.barmanObjectStore` удалён) и `ScheduledBackup keycloak-db-daily`
(`schedule: "0 0 0 * * *"`, `method: plugin`, `pluginConfiguration.name:
barman-cloud.cloudnative-pg.io`, `backupOwnerReference: cluster`) — в CNPG
1.31.0 поле `spec.backup.schedule` отсутствует в CRD. `serverName` задан в
параметрах плагина: webhook плагина v0.16.0 запрещает его в
`ObjectStore.spec.configuration`.

В отличие от бывшего `spec.backup`, включение `spec.plugins` меняет PodSpec
инстансов (в поды добавляется init-контейнер/сайдкар `plugin-barman-cloud` с
образом из ConfigMap `cnpg-system/plugin-barman-cloud-config`): CNPG
пересоздаёт поды. Факт 01.01.2027: реплика пересоздалась первой, primary
`keycloak-db-2` пересоздан оператором in-place
(`Primary is missing the WAL-archiver sidecar; recreating it in place instead
of switching over`, ~20 с) — `currentPrimary` сохранился.

## Проверка

```bash
# MinIO: под, PVC, LB-IP и health
kubectl -n backup get pods -o wide
kubectl -n backup get pvc minio-data
kubectl -n backup get svc minio -o jsonpath='{.status.loadBalancer.ingress[0].ip}{"\n"}'
curl -s -o /dev/null -w '%{http_code}\n' http://192.168.88.215:9000/minio/health/live

# секреты (только имена/ключи, не значения)
kubectl -n backup get secret minio-root
kubectl -n keycloak get secret keycloak-db-backup

# бакет и объекты
MC=/tmp/mc-minio-bin/mc.darwin-arm64.RELEASE.2025-08-13T08-35-41Z
$MC --config-dir /tmp/mc-minio ls local/keycloak-db
$MC --config-dir /tmp/mc-minio ls --recursive local/keycloak-db

# кластер БД: ObjectStore, plugins, backup, расписание, условия, тестовый Backup
kubectl -n keycloak get objectstore keycloak-db-s3
kubectl -n keycloak get cluster keycloak-db \
  -o jsonpath='{.spec.plugins[0].name}{" "}{.spec.plugins[0].isWALArchiver}{" "}{.spec.plugins[0].parameters.barmanObjectName}{" "}{.spec.plugins[0].parameters.serverName}{"\n"}{.spec.backup}{"\n"}'
kubectl -n keycloak get cluster keycloak-db
kubectl -n keycloak get scheduledbackup keycloak-db-daily \
  -o jsonpath='{.spec.schedule}{" "}{.spec.method}{" "}{.spec.pluginConfiguration.name}{"\n"}'
kubectl -n keycloak get backups
kubectl -n keycloak get cluster keycloak-db \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status} ({.reason}: {.message}){"\n"}{end}'

# тестовый Backup вручную (идемпотентно: apply с фиксированным именем;
# повторный запуск → unchanged, уже завершённый Backup не перезапускается)
kubectl -n keycloak apply -f - <<'EOF'
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata:
  name: keycloak-db-plugin-test
  namespace: keycloak
spec:
  cluster:
    name: keycloak-db
  method: plugin
  pluginConfiguration:
    name: barman-cloud.cloudnative-pg.io
EOF

# WAL: переключение сегмента на primary и появление объекта в бакете
PRIMARY="$(kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.status.currentPrimary}')"
echo "$PRIMARY"
kubectl -n keycloak exec "$PRIMARY" -c postgres -- \
  psql -U postgres -d keycloak -tAc "SELECT pg_switch_wal();"
$MC --config-dir /tmp/mc-minio ls --recursive local/keycloak-db
```

Ожидаемо:

- под `minio-*` — `1/1 Running` на `nuc2`; PVC `minio-data` — `Bound`, 10Gi,
  `topolvm-thin`; Service `minio` — `EXTERNAL-IP 192.168.88.215`; health —
  `200`; повторный `kubectl apply -f k8s/backup/minio.yaml` — все объекты
  `unchanged`;
- секреты `minio-root` (ключи `MINIO_ROOT_USER`/`MINIO_ROOT_PASSWORD`) и
  `keycloak-db-backup` (ключи `ACCESS_KEY`/`SECRET_KEY`) существуют, реальных
  значений в git нет (`git grep` по сгенерированным значениям пуст);
- `mc ls local/keycloak-db` — бакет есть; `ls --recursive` показывает
  `keycloak-db/base/<backupId>/backup.info` и `.../data.tar`, а после
  `pg_switch_wal()` — объект `keycloak-db/wals/<timeline>/<segment>`;
- `kubectl -n keycloak get objectstore keycloak-db-s3` — объект есть;
  `spec.plugins` — `barman-cloud.cloudnative-pg.io true keycloak-db-s3
  keycloak-db`, `spec.backup` пуст; `kubectl -n keycloak get backups` —
  `keycloak-db-plugin-test` в `phase: completed` (`method: plugin`, ERROR пуст);
  `ScheduledBackup keycloak-db-daily` — `0 0 0 * * * plugin
  barman-cloud.cloudnative-pg.io`; условия кластера — `Ready=True`,
  `ContinuousArchiving=True`, `LastBackupSucceeded=True`; в подах БД —
  init-контейнер/сайдкар `plugin-barman-cloud`; после `pg_switch_wal()` в
  бакете появляется новый WAL-сегмент в `keycloak-db/wals/…` (прежние объекты
  на месте).

Факт 01.01.2027 (живой кластер, change `keycloak-db-backup-s3`):

- `crane digest --insecure 192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z`
  → `sha256:b6bfe7239bfc83fb90d31612d9704d86039dd714f7904b3f1ad68f211e602372`
  (совпадает с источником `docker.io/pgsty/minio`);
- tar `minio-RELEASE.2026-08-04T00-00-00Z.tar` (54 526 464 Б) лежит в
  `/opt/offline/images/` на `nuc1`/`nuc2`/`nuc3`, образ импортирован в
  containerd на всех трёх нодах (`docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z`);
- `kubectl apply --dry-run=client -f k8s/backup/minio.yaml` → 4 объекта без
  ошибок; повторный apply → `namespace/backup unchanged`,
  `persistentvolumeclaim/minio-data unchanged`, `deployment.apps/minio unchanged`,
  `service/minio unchanged`;
- под `minio-9859bcd68-nw6s8` — `1/1 Running` на `nuc2`, `restarts=0`; PVC
  `minio-data` — `Bound` (10Gi, `topolvm-thin`); Service `minio` —
  `EXTERNAL-IP 192.168.88.215`; `curl http://192.168.88.215:9000/minio/health/live`
  → `200`;
- секреты `minio-root` (2 ключа) и `keycloak-db-backup` (2 ключа) созданы;
  `mc --config-dir /tmp/mc-minio mb --ignore-existing local/keycloak-db` →
  `Bucket created successfully`; `mc ls local` → `keycloak-db/`;
- `kubectl apply --dry-run=server -f k8s/keycloak/db-cluster.yaml` → `cluster
  keycloak-db configured`, `scheduledbackup keycloak-db-daily created` (с
  warning о deprecation `barmanObjectStore` до CNPG 1.32.0); `kubectl apply`
  применён, `ScheduledBackup keycloak-db-daily` — `status.lastCheckTime:
  2027-01-01T01:53:09Z`;
- тестовый `Backup keycloak-db-test-1` → `phase: completed` (`backupId:
  20270101T015332`, `startedAt: 2027-01-01T01:53:32Z`, `stoppedAt:
  2027-01-01T01:53:36Z`); в бакете — `keycloak-db/base/20270101T015332/backup.info`
  (1.4KiB) и `data.tar` (40MiB); условия кластера — `Ready=True`,
  `ContinuousArchiving=True`, `LastBackupSucceeded=True (Backup was successful)`;
- `SELECT pg_switch_wal()` на primary `keycloak-db-2` → `11/F0000880`;
  в бакете появился `keycloak-db/wals/0000000900000011/0000000900000011000000F0`
  (16MiB);
- проверка ошибки (см. «Диагностика»): с временно испорченным `SECRET_KEY`
  `Backup keycloak-db-test-bad` → `phase: failed`, `error: exit status 1`,
  условие кластера `LastBackupSucceeded=False (LastBackupFailed: exit status 1)`;
  после восстановления секрета `Backup keycloak-db-test-2` → `phase: completed`,
  `LastBackupSucceeded=True`; поды `keycloak-*`/`keycloak-db-*` — `restarts=0`,
  `startTime` не изменились (`keycloak-db-2` `2026-12-26T18:00:07Z`,
  `keycloak-db-1` `2026-12-26T19:41:35Z`, `keycloak-67fb9fd967-dz47l`
  `2026-12-26T19:37:33Z`), `currentPrimary=keycloak-db-2`, логи Keycloak за
  10 минут без ошибок соединений с БД;
- плановый запуск по расписанию ещё не наступал (первый — 02.01.2027 00:00
  UTC): `kubectl -n cnpg-system logs deploy/cnpg-cloudnative-pg | grep 'Next
  backup schedule'` → `next: 2027-01-02T00:00:00Z`; создание расписания
  подтверждено `kubectl -n keycloak get scheduledbackup keycloak-db-daily`
  (`schedule: 0 0 0 * * *`, `status.lastCheckTime: 2027-01-01T01:53:09Z`), а
  работоспособность бэкапа — ручными `Backup` → `completed`; логи оператора
  CNPG за период проверки (`kubectl -n cnpg-system logs deploy/cnpg-cloudnative-pg
  --since=30m | grep -iE 'error|fail|warn'`) — пусто;
- повтор окна «хранилище недоступно» (02:05 UTC, временно испорченный
  `SECRET_KEY`): во время окна IdP отвечал
  (`curl -sk -o /dev/null -w '%{http_code}' --resolve
  sso.homelab.lan:443:192.168.88.211
  https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration` →
  `200`), поды `keycloak-*`/`keycloak-db-*` `Running`, `restarts=0`,
  `startTime` те же, `currentPrimary=keycloak-db-2`, `SELECT 1` → `1`;
  `Backup keycloak-db-test-outage` → `failed` (`error: exit status 1`),
  `LastBackupSucceeded=False`; после восстановления секрета
  `Backup keycloak-db-test-3` → `completed`, `LastBackupSucceeded=True`;
  `minio-root` не изменялся (sha256/resourceVersion те же), данные
  `keycloak-db-backup` восстановлены побайтово (sha256 совпадает);
- шаблон манифеста восстановления (`keycloak-db-restore`, см. ниже) проверен
  `kubectl apply --dry-run=server -f -` (01.01.2027) → `cluster.postgresql.cnpg.io/keycloak-db-restore
  created (server dry run)`.

Факт 01.01.2027 (живой кластер, change `keycloak-db-backup-plugin`, переход
на CNPG-I плагин Barman Cloud):

- плагин `plugin-barman-cloud` 0.9.0 / app v0.16.0 в `cnpg-system` обновлён
  на образы из приватного registry (`192.168.88.210:5000/cloudnative-pg/
  plugin-barman-cloud:v0.16.0@sha256:6404a416…`, sidecar
  `…-sidecar:v0.16.0@sha256:c669259e…`); смена sidecar-образа пересоздала
  поды `dev-raspisatr/raspisatr-db` (sidecar в init-контейнере), роллаут
  завершился — `Cluster in healthy state`;
- применены `ObjectStore keycloak-db-s3` (destinationPath `s3://keycloak-db/`,
  retentionPolicy `30d`, serverName — в `Cluster.spec.plugins[0].parameters`:
  `barmanObjectName: keycloak-db-s3`, `serverName: keycloak-db`),
  `Cluster keycloak-db` (без `spec.backup`, `primaryUpdateMethod: switchover`)
  и `ScheduledBackup keycloak-db-daily` (`0 0 0 * * * plugin
  barman-cloud.cloudnative-pg.io`); поды `keycloak-db-1`/`keycloak-db-2`
  пересозданы с init-контейнером/сайдкаром `plugin-barman-cloud` (образ из
  приватного registry), оба `2/2 Running`, `restarts=0`; оператор пересоздал
  primary in-place (`Primary is missing the WAL-archiver sidecar; recreating it
  in place instead of switching over`), `currentPrimary=keycloak-db-2`;
- `Backup keycloak-db-plugin-test` (`method: plugin`) → `phase: completed`
  (`backupId: 20270101T032648`); в бакете — `keycloak-db/base/20270101T032648/
  {backup.info,data.tar}` и архивированный плагином WAL
  `keycloak-db/wals/0000000900000012/000000090000001200000003`; после
  `pg_switch_wal()` → `12/40030D0` — новый WAL-сегмент `…0004` в том же
  префиксе `keycloak-db/wals/`; прежние объекты в бакете на месте; условия
  кластера — `Ready=True`, `ContinuousArchiving=True`,
  `LastBackupSucceeded=True`; логи CNPG/плагина без ошибок бэкапа/архива;
- шаблон манифеста восстановления `keycloak-db-restore` (плагин,
  `externalClusters[].plugin`, см. ниже) проверен `kubectl apply
  --dry-run=server -f -` → `cluster.postgresql.cnpg.io/keycloak-db-restore
  created (server dry run)`.

## Восстановление keycloak-db из бэкапа

Бэкапы хранятся в бакете `keycloak-db` (basebackup + WAL). Процедура —
ручная, выполняется оператором (тестовое восстановление в рамках change не
выполнялось — проверен только синтаксис манифеста `--dry-run=server`).

### Обычное восстановление (в новый кластер keycloak-db-restore)

1. Убедиться, что MinIO и бэкапы доступны:

   ```bash
   kubectl -n backup get pods -o wide
   curl -s -o /dev/null -w '%{http_code}\n' http://192.168.88.215:9000/minio/health/live
   MC=/tmp/mc-minio-bin/mc.darwin-arm64.RELEASE.2025-08-13T08-35-41Z
   $MC --config-dir /tmp/mc-minio ls --recursive local/keycloak-db
   ```

   Ожидаемо: под MinIO `1/1 Running`, health `200`, в бакете есть
   `keycloak-db/base/<backupId>/...` и `keycloak-db/wals/...`.

2. Остановить IdP, чтобы он не писал в восстанавливаемую БД:

   ```bash
   kubectl -n keycloak scale deployment/keycloak --replicas=0
   ```

3. Восстановить БД в **новый** кластер `keycloak-db-restore` (существующий
   повреждённый `keycloak-db` и его PVC не трогаем — остаются для разбора и
   отката). Манифест ниже читает бэкап из каталога `keycloak-db` через
   CNPG-I плагин Barman Cloud (`externalClusters[].plugin` с
   `barman-cloud.cloudnative-pg.io`, `parameters: {barmanObjectName:
   keycloak-db-s3, serverName: keycloak-db}`), а новые бэкапы/ WAL
   восстановленного кластера пишет в отдельный префикс
   (`spec.plugins[0].parameters.serverName: keycloak-db-restore`), чтобы не
   конфликтовать со старым кластером. Нативный `barmanObjectStore` не
   используется (deprecated, удаляется в CNPG 1.32.0). Манифест проверен
   `kubectl apply --dry-run=server` (01.01.2027):
   `cluster.postgresql.cnpg.io/keycloak-db-restore created (server dry run)`:

   ```bash
   cat <<'EOF' > /tmp/keycloak-db-recovery.yaml
   apiVersion: postgresql.cnpg.io/v1
   kind: Cluster
   metadata:
     name: keycloak-db-restore
     namespace: keycloak
     labels:
       app.kubernetes.io/name: keycloak-db-restore
       app.kubernetes.io/part-of: homelab
   spec:
     instances: 2
     imageName: ghcr.io/cloudnative-pg/postgresql:18.7-system-trixie@sha256:aa612272d7842711011a266d763111ff0ada3a61b7c040d1e6905654fdd5b0f5
     imagePullPolicy: IfNotPresent
     storage:
       storageClass: topolvm-thin-retain
       size: 1Gi
     affinity:
       enablePodAntiAffinity: true
       topologyKey: kubernetes.io/hostname
       podAntiAffinityType: required
       nodeAffinity:
         requiredDuringSchedulingIgnoredDuringExecution:
           nodeSelectorTerms:
             - matchExpressions:
                 - key: kubernetes.io/hostname
                   operator: In
                   values: [nuc1, nuc2]
     resources:
       requests: {cpu: 100m, memory: 256Mi}
       limits: {cpu: 500m, memory: 512Mi}
     postgresql:
       synchronous:
         method: any
         number: 1
         dataDurability: preferred
       parameters:
         max_connections: "100"
         shared_buffers: "128MB"
     plugins:
       - name: barman-cloud.cloudnative-pg.io
         isWALArchiver: true
         parameters:
           barmanObjectName: keycloak-db-s3
           serverName: keycloak-db-restore
     bootstrap:
       recovery:
         source: keycloak-db-backup
     externalClusters:
       - name: keycloak-db-backup
         plugin:
           name: barman-cloud.cloudnative-pg.io
           parameters:
             barmanObjectName: keycloak-db-s3
             serverName: keycloak-db
   EOF
   kubectl apply --dry-run=server -f /tmp/keycloak-db-recovery.yaml
   kubectl apply -f /tmp/keycloak-db-recovery.yaml
   kubectl -n keycloak wait --for=condition=Ready cluster/keycloak-db-restore --timeout=600s
   kubectl -n keycloak get pods -o wide
   ```

   Ожидаемо: оба пода `keycloak-db-restore-*` `2/2 Running` (по одному на
   `nuc1`/`nuc2`, init-контейнер/сайдкар `plugin-barman-cloud`), `Cluster in
   healthy state`, `currentPrimary` выбран; CNPG восстановил basebackup и
   догнал WAL из бакета (через `externalClusters[].plugin`), новые бэкапы
   пишутся в префикс `keycloak-db-restore/`. Точный момент восстановления
   (PITR) задаётся `spec.bootstrap.recovery.recoveryTarget` (см.
   `kubectl explain cluster.spec.bootstrap.recovery.recoveryTarget`).

4. Проверить восстановленные данные:

   ```bash
   kubectl -n keycloak get cluster keycloak-db-restore
   kubectl -n keycloak exec keycloak-db-restore-1 -c postgres -- \
     psql -U postgres -d keycloak -tAc 'SELECT count(*) FROM user_entity'
   ```

   Ожидаемо: `Cluster in healthy state`, поды `keycloak-db-restore-*`
   `Running`; `user_entity` возвращает число пользователей (на 01.01.2027 —
   `2`).

5. Переключить IdP на восстановленный кластер (`keycloak-db-restore-rw`) и
   вернуть под:

   ```bash
   kubectl -n keycloak set env deployment/keycloak KC_DB_URL_HOST=keycloak-db-restore-rw
   kubectl -n keycloak scale deployment/keycloak --replicas=1
   kubectl -n keycloak rollout status deployment/keycloak --timeout=180s
   curl -fsS -o /dev/null -w '%{http_code}\n' \
     --resolve sso.homelab.lan:443:192.168.88.211 \
     https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration
   ```

   Ожидаемо: под IdP `1/1 Running`; discovery — `200`. `kubectl set env`
   меняет живой Deployment; для постоянной работы обновите `KC_DB_URL_HOST` в
   `k8s/keycloak/deployment.yaml` и `database.hostname` в
   `k8s/keycloak/values.yaml` (или выполните восстановление под каноническим
   именем `keycloak-db`, удалив повреждённый кластер и заменив
   `metadata.name` в манифесте выше). `ScheduledBackup keycloak-db-daily`
   относится к имени `keycloak-db`: для `keycloak-db-restore` обновите
   `spec.cluster.name` или создайте отдельный `ScheduledBackup`.

6. После проверки удалить повреждённый `keycloak-db` и его PVC (данные старого
   тома не нужны; `topolvm-thin-retain` сохраняет LV до ручной очистки):

   ```bash
   kubectl -n keycloak delete cluster keycloak-db
   kubectl -n keycloak delete pvc -l cnpg.io/cluster=keycloak-db
   ```

   Восстановленный кластер создан с `bootstrap.recovery`; дальнейшие правки —
   через `kubectl apply` (bootstrap применяется только при создании
   кластера) — перед возвратом к штатному `k8s/keycloak/db-cluster.yaml`
   проверьте `kubectl apply --dry-run=server` и статус кластера.

### Потеря кворума нод (2 из 3)

Топология: 3 control-plane ноды, etcd-кворум 2/3; инстансы БД — на
`nuc1`/`nuc2`, MinIO (том бэкапов) — на `nuc2`. При потере двух нод
одновременно API-сервер недоступен (нет кворума etcd), поэтому сначала
восстанавливается управляющий контур:

1. Вернуть в строй минимум одну из потерянных нод (предпочтительно `nuc2` —
   на ней том MinIO; вернуть `nuc2`, затем `nuc1`/`nuc3`). Если ноды не
   возвращаются, восстановить etcd из snapshot по
   [`../../docs/upgrade-k8s-patch.md`](../../docs/upgrade-k8s-patch.md)
   («Восстановление etcd из snapshot») и убедиться, что кворум есть:
   `etcdctl member list` → 3× `started` (или `kubectl get nodes` → 2+ `Ready`).
2. Проверить MinIO: `kubectl -n backup get pods` — под на `nuc2` `1/1 Running`
   (после возврата ноды PVC `minio-data` подхватывается на `nuc2`), health
   `200`, в бакете есть basebackup и WAL.
3. Выполнить «Обычное восстановление» (шаги 2–5 выше: остановка IdP,
   восстановление в `keycloak-db-restore` с переключением IdP).
4. **Важно:** если `nuc2` потеряна безвозвратно (или повреждён её LV
   `minio-data`), бэкапы в этом хранилище потеряны — восстановление из них
   невозможно (см. «Ограничения и риски»). Если потеряна только одна нода
   (кворум 2/3 сохранён), CNPG сам восстанавливает реплику с primary, MinIO
   при потере `nuc2` временно недоступен до её возврата, а primary на `nuc1`
   (на 01.01.2027 — `keycloak-db-2`) продолжает обслуживать IdP.

## Ограничения и риски

- **Один том TopoLVM на одной ноде.** PVC `minio-data` (10Gi, `topolvm-thin`,
  `reclaimPolicy: Delete`) живёт на `nuc2` без репликации: потеря/повреждение
  `nuc2` или её диска = потеря всех бэкапов. Перенос на распределённый MinIO
  или внешний S3 — отдельный change.
- **Один кластер.** MinIO и БД — в одном кластере Kubernetes: потеря
  кластера/кворума etcd означает недоступность и БД, и хранилища бэкапов.
  После восстановления кворума бэкапы снова доступны; off-site копия —
  отдельный change.
- **Без шифрования.** S3 API и консоль MinIO — HTTP без TLS, бэкапы не
  шифруются (`encryption` barman не включён): доступ к сети/секрету = доступ к
  данным. LAN — доверенная сеть; шифрование — отдельный change.
- **Community fork `pgsty/minio`.** Официальные образы MinIO недоступны;
  обновления зависят от мейнтейнера форка. API S3 проверен живым
  бэкапом/тестовым восстановлением (dry-run); при возврате официальных
  образов — перепин отдельным change.
- **Режим бэкапов — CNPG-I плагин Barman Cloud.** С change
  `keycloak-db-backup-plugin` `keycloak-db` использует `ObjectStore
  keycloak-db-s3` + `spec.plugins` (`barman-cloud.cloudnative-pg.io`);
  нативный `spec.backup.barmanObjectStore` из манифеста удалён (deprecated в
  CNPG 1.31.0, удаляется в CNPG 1.32.0; апгрейд оператора — отдельный change).
  Каталог/формат в бакете прежние (`serverName: keycloak-db` в параметрах
  плагина, без сжатия) — старые бэкапы остаются пригодными.
- **Смена образов плагина пересоздаёт поды всех его кластеров.** Образ sidecar
  (`SIDECAR_IMAGE` в ConfigMap `cnpg-system/plugin-barman-cloud-config`)
  входит в init-контейнер подов БД: после `helm upgrade` плагина с новыми
  образами CNPG пересоздаёт поды всех кластеров с `barman-cloud.cloudnative-pg.io`
  (в т.ч. `dev-raspisatr/raspisatr-db` — зона raspisatr). Делать осознанно.
- **Root-креды MinIO для бэкапов.** `keycloak-db-backup` использует те же
  root-креды, что и `minio-root` (design D3); отдельный S3 service account —
  возможное улучшение.
- **Ёмкость.** PVC 10Gi, retention `30d`; бэкапы Keycloak небольшие (<1Gi),
  но при росте объёма следить за заполнением
  (`$MC --config-dir /tmp/mc-minio du local/keycloak-db`, `MC` — из раздела
  «Проверка»).

## Диагностика

```bash
# под MinIO не стартует: секрет, события, логи
kubectl -n backup describe pod -l app.kubernetes.io/name=minio
kubectl -n backup logs -l app.kubernetes.io/name=minio --tail=50

# бэкап упал: статус Backup, объекты/плагин и условие кластера
kubectl -n keycloak get backups
kubectl -n keycloak describe backup <имя>
kubectl -n keycloak get objectstore keycloak-db-s3
kubectl -n cnpg-system get pods -l app.kubernetes.io/name=plugin-barman-cloud
kubectl -n keycloak get cluster keycloak-db \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status} ({.reason}: {.message}){"\n"}{end}'

# плагин в поде БД (логи сайдкара/init-контейнера)
PRIMARY="$(kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.status.currentPrimary}')"
kubectl -n keycloak logs "$PRIMARY" -c plugin-barman-cloud --tail=50

# секрет бэкапа существует и содержит оба ключа (без вывода значений)
kubectl -n keycloak get secret keycloak-db-backup \
  -o go-template='{{range $k,$v := .data}}{{$k}} {{end}}{{"\n"}}'
```

Проверка наблюдаемости ошибки (выполнена 01.01.2027): временно заменить
`SECRET_KEY` в `keycloak-db-backup` на неверный (сохранив исходное значение в
shell-переменной), создать `Backup` → `phase: failed`, `error: exit status 1`,
условие `LastBackupSucceeded=False`; восстановить секрет исходным значением и
создать новый `Backup` → `phase: completed`, `LastBackupSucceeded=True`.

Частые причины: `CreateContainerConfigError` — нет Secret `minio-root`;
`Backup failed exit status 1` — неверные креды в `keycloak-db-backup` или
нет бакета/сети до MinIO; `ContinuousArchiving=False` с
`wal archive plugin is not available` — плагин `plugin-barman-cloud` не
готов (поды `Running`? ошибки в логах CNPG `connection refused` — короткий
простой при пересоздании контроллера); `ImagePullBackOff` — нет образа в
registry `192.168.88.210:5000` или в containerd нод.

## Удаление

```bash
# отключить бэкапы у кластера (убрать spec.plugins/ObjectStore из db-cluster.yaml) и расписание
kubectl -n keycloak delete scheduledbackup keycloak-db-daily --ignore-not-found
# удалить MinIO: Namespace backup, PVC (данные бакета теряются — reclaimPolicy Delete), Service
kubectl delete -f k8s/backup/minio.yaml --ignore-not-found
# секреты (minio-root удаляется вместе с Namespace backup)
kubectl -n keycloak delete secret keycloak-db-backup --ignore-not-found
```

`helm uninstall plugin-barman-cloud -n cnpg-system` — только если плагин не
нужен и `raspisatr-db`; иначе `keycloak-db`/`raspisatr-db` останутся без
WAL-архиватора и бэкапов. CRD `objectstores.barmancloud.cnpg.io` удаляется
вручную; `ObjectStore keycloak-db-s3` удаляется вместе с namespace или
`kubectl -n keycloak delete objectstore keycloak-db-s3`.

LB-IP `192.168.88.215` освобождается после удаления Service `minio` (убрать
из `docs/plan.md` при отказе от компонента). Образ MinIO остаётся в
приватном registry и `/opt/offline/images/` на нодах.
# backup (MinIO) — S3-совместимое хранилище для бэкапов CNPG (keycloak-db)

MinIO в namespace `backup` — S3-совместимый object store, в который кластер
CloudNativePG `keycloak-db` (`k8s/keycloak/db-cluster.yaml`) складывает
базовые бэкапы (`base/`) и бар-роллы WAL (`wals/`) через
`barmanObjectStore`. Доступ из LAN — по LB-IP `192.168.88.215` (порт `9000`
S3 API, `9001` консоль) и внутри кластера — по
`http://minio.backup.svc.cluster.local:9000`.

## Файлы

| Файл | Назначение |
| --- | --- |
| `minio.yaml` | Namespace `backup`; PVC `minio-data` (10Gi, `topolvm-thin`, RWO); Deployment `minio` (1 реплика, `Recreate`, `nodeSelector: nuc2`, образ `192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z` по дайджесту, env из Secret `minio-root`); Service `minio` (ClusterIP + LB-IP `192.168.88.215`, `bgp: advertise`, порты `9000`/`9001`) |
| `README.md` | этот документ |

Связанные файлы вне каталога: `k8s/keycloak/db-cluster.yaml` (`spec.backup.
barmanObjectStore`, `retentionPolicy: "30d"` и `ScheduledBackup
keycloak-db-daily` с cron `0 0 0 * * *`), `images/common/images.list` (пин
образа), `docs/plan.md` (LB-IP `.215`), `docs/versions.md` (пин и журнал),
[`../keycloak/README.md`](../keycloak/README.md) (бэкапы БД IdP).

## Схема

```text
  keycloak-db (CNPG 1.31.0, ns keycloak)
    ├─ spec.backup.barmanObjectStore ──┐  (секрет keycloak-db-backup: ACCESS_KEY/SECRET_KEY)
    └─ ScheduledBackup keycloak-db-daily (cron 0 0 0 * * *) — ежедневно 00:00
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
5. Оператор CNPG 1.31.0 установлен, кластер `keycloak-db` работает
   (`k8s/databases/README.md`, `k8s/keycloak/README.md`).
6. Созданы вручную (в git только placeholders и команды): Secret `minio-root`
   (ns `backup`: `MINIO_ROOT_USER`/`MINIO_ROOT_PASSWORD`) и Secret
   `keycloak-db-backup` (ns `keycloak`: `ACCESS_KEY`/`SECRET_KEY` — те же
   root-креды MinIO), бакет `keycloak-db`.

## Установка

Порядок важен: образ в registry/на нодах → `minio.yaml` → секреты → бакет →
`spec.backup` в `k8s/keycloak/db-cluster.yaml` (без бакета/секрета бэкапы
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

### 5. Включить бэкапы в `k8s/keycloak/db-cluster.yaml`

```bash
kubectl apply --dry-run=server -f k8s/keycloak/db-cluster.yaml
kubectl apply -f k8s/keycloak/db-cluster.yaml
```

Применяется `spec.backup.barmanObjectStore` (`endpointURL:
http://minio.backup.svc.cluster.local:9000`, `destinationPath:
s3://keycloak-db/`, `serverName: keycloak-db`, `retentionPolicy: "30d"`,
креды из `keycloak-db-backup`) и отдельный документ `ScheduledBackup
keycloak-db-daily` (`schedule: "0 0 0 * * *"`, `method: barmanObjectStore`,
`backupOwnerReference: cluster`) — в CNPG 1.31.0 поле `spec.backup.schedule`
отсутствует в CRD (расписание задаётся `ScheduledBackup`; формат cron —
robfig с секундами, 6 полей). CNPG применяет `backup` динамически: поды
`keycloak-db-*` не перезапускаются.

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

# кластер БД: backup, расписание, условия, тестовый Backup
kubectl -n keycloak get cluster keycloak-db
kubectl -n keycloak get scheduledbackup keycloak-db-daily
kubectl -n keycloak get backups
kubectl -n keycloak get cluster keycloak-db \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status} ({.reason}: {.message}){"\n"}{end}'

# тестовый Backup вручную (идемпотентно: apply с фиксированным именем;
# повторный запуск → unchanged, уже завершённый Backup не перезапускается)
kubectl -n keycloak apply -f - <<'EOF'
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata:
  name: keycloak-db-test-1
  namespace: keycloak
spec:
  cluster:
    name: keycloak-db
  method: barmanObjectStore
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
- `kubectl -n keycloak get backups` — `keycloak-db-test-1` в `phase:
  completed` (ERROR пуст); `ScheduledBackup keycloak-db-daily` создан
  (`schedule: 0 0 0 * * *`); условия кластера — `Ready=True`,
  `ContinuousArchiving=True`, `LastBackupSucceeded=True`; поды
  `keycloak-db-*` не перезапускались (`RESTARTS 0`, `startTime` прежние),
  `currentPrimary` не менялся.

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
   отката). Манифест ниже читает бэкап из старого barman-каталога
   (`externalClusters.serverName: keycloak-db`), а новые бэкапы восстановленного
   кластера пишет в отдельный префикс
   (`spec.backup.barmanObjectStore.serverName: keycloak-db-restore`), чтобы не
   конфликтовать со старым кластером. Манифест проверен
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
     backup:
       barmanObjectStore:
         destinationPath: s3://keycloak-db/
         endpointURL: http://minio.backup.svc.cluster.local:9000
         serverName: keycloak-db-restore
         s3Credentials:
           accessKeyId:
             name: keycloak-db-backup
             key: ACCESS_KEY
           secretAccessKey:
             name: keycloak-db-backup
             key: SECRET_KEY
       retentionPolicy: "30d"
     bootstrap:
       recovery:
         source: keycloak-db-backup
     externalClusters:
       - name: keycloak-db-backup
         barmanObjectStore:
           destinationPath: s3://keycloak-db/
           endpointURL: http://minio.backup.svc.cluster.local:9000
           serverName: keycloak-db
           s3Credentials:
             accessKeyId:
               name: keycloak-db-backup
               key: ACCESS_KEY
             secretAccessKey:
               name: keycloak-db-backup
               key: SECRET_KEY
   EOF
   kubectl apply --dry-run=server -f /tmp/keycloak-db-recovery.yaml
   kubectl apply -f /tmp/keycloak-db-recovery.yaml
   kubectl -n keycloak wait --for=condition=Ready cluster/keycloak-db-restore --timeout=600s
   kubectl -n keycloak get pods -o wide
   ```

   Ожидаемо: оба пода `keycloak-db-restore-*` `1/1 Running` (по одному на
   `nuc1`/`nuc2`), `Cluster in healthy state`, `currentPrimary` выбран; CNPG
   восстановил basebackup и догнал WAL из бакета (из `externalClusters`),
   новые бэкапы пишутся в префикс `keycloak-db-restore/`. Точный момент
   восстановления (PITR) задаётся `spec.bootstrap.recovery.recoveryTarget` (см.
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
- **`barmanObjectStore` deprecated в CNPG 1.32.0.** Оператор CNPG 1.31.0
  выдаёт warning: нативная поддержка Barman Cloud удаляется в 1.32.0
  (миграция на `plugin-barman-cloud` — отдельный change).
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

# бэкап упал: статус Backup и условие кластера
kubectl -n keycloak get backups
kubectl -n keycloak describe backup <имя>
kubectl -n keycloak get cluster keycloak-db \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status} ({.reason}: {.message}){"\n"}{end}'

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
нет бакета/сети до MinIO; `ImagePullBackOff` — нет образа в registry
`192.168.88.210:5000` или в containerd нод.

## Удаление

```bash
# отключить бэкапы у кластера (убрать spec.backup из db-cluster.yaml) и расписание
kubectl -n keycloak delete scheduledbackup keycloak-db-daily --ignore-not-found
# удалить MinIO: Namespace backup, PVC (данные бакета теряются — reclaimPolicy Delete), Service
kubectl delete -f k8s/backup/minio.yaml --ignore-not-found
# секреты (minio-root удаляется вместе с Namespace backup)
kubectl -n keycloak delete secret keycloak-db-backup --ignore-not-found
```

LB-IP `192.168.88.215` освобождается после удаления Service `minio` (убрать
из `docs/plan.md` при отказе от компонента). Образ MinIO остаётся в
приватном registry и `/opt/offline/images/` на нодах.
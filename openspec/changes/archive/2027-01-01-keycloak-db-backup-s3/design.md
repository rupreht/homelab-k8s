# Design

## Context

См. proposal.md — мотивация. Текущее состояние (сверено 01.01.2027):

- Кластер `keycloak-db` (CNPG 1.31.0, PostgreSQL 18.7) работает в штатном
  режиме: 2 инстанса (`keycloak-db-1`, `keycloak-db-2`) на `nuc1`/`nuc2`
  (синхронная репликация `number: 1`), storage — локальные тома TopoLVM
  (`topolvm-thin-retain`), без репликации.
- `spec.backup` в `k8s/keycloak/db-cluster.yaml` отсутствует; объектов `Backup`
  в namespace `keycloak` нет. CRD CNPG 1.31 поддерживает
  `spec.backup.barmanObjectStore`; в `cnpg-system` установлен и
  `plugin-barman-cloud` v0.16.0.
- В кластере нет ни одного S3-совместимого хранилища. Есть приватный registry
  (`k8s/registry/registry.yaml`, LB 192.168.88.210:5000) — единственный путь
  поставки новых образов в закрытый контур (containerd на нодах имеет
  `hosts.toml` для 192.168.88.210:5000 и quay.io).
- **Официальные образы MinIO больше не публичны** (проверено 01.01.2027):
  `quay.io/minio/minio` → `401 Unauthorized`, `docker.io/minio/minio` →
  `object not found`, `ghcr.io/minio/minio` → denied. Доступен community fork
  `docker.io/pgsty/minio` (label образа «MinIO community fork, build by pgsty»,
  UBI9 micro, тот же сервер MinIO).
- Ограничения проекта: пины версий явно (чарт+--version, тег/дайджест образа);
  секреты не в git; критерий успеха — команда + ожидаемый вывод; ёмкость nuc3
  4 CPU / ~3.9 GiB; TopoLVM без репликации — риск фиксируется явно.

## Goals / Non-Goals

**Goals:**
- Включить CNPG managed backups (barman-object-store) для `keycloak-db`.
- Развернуть S3-совместимое хранилище (MinIO) в кластере, поставка образов —
  через закрытый контур.
- Документировать создание секрета, применение, проверку и восстановление.

**Non-Goals:**
- Резервное копирование других БД (единственная БД сейчас — keycloak-db).
- Off-site/внешний S3 (бэкапы живут в LAN; вынос наружу — отдельный change).
- Шифрование бэкапов (CNPG barman-object-store поддерживает `encryption`, но
  включение сгенерирует ключи — вопрос на отдельный change; фиксируем как риск).
- Автоматическое тестовое восстановление (только документированная процедура +
  разовая ручная проверка оператором).

## Decisions

### 1. Object store: MinIO в кластере (Deployment + PVC topolvm-thin)

CNPG поддерживает только S3-compatible (barman-object-store, в т.ч. minio,
s3, azure). Внешнего S3 в LAN нет; MinIO — де-факто стандарт для homelab.
Развёртывание: **Deployment (1 реплика, `strategy: Recreate` — том RWO)**
+ PVC `topolvm-thin` (10Gi, RWO), без distributed-режима (homelab, один том на
одной ноде; риск фиксируется). Том TopoLVM локальный, поэтому под жёстко
привязан к ноде `nodeSelector: kubernetes.io/hostname: nuc2` (наименее
загруженная по памяти нода с запасом; `nuc3` для stateful-нагрузок не
используется). Ресурсы под минимальную ноду: requests `cpu 50m`/`memory 128Mi`,
limits `cpu 250m`/`memory 512Mi`.

Service: ClusterIP + Cilium LB IPAM — адрес **`192.168.88.215`** из пула
`.200–240`, закрепляется аннотацией `lbipam.cilium.io/ips` (+ метка
`bgp: advertise`, как у registry). На 01.01.2027 адрес свободен (заняты `.210`
registry, `.211` keycloak-gateway, `.212` monitoring-gateway, `.213`
argocd-gateway, `.214` public-gateway). Порты Service: `9000` (S3 API) и `9001`
(консоль, опционально). Доступ только из LAN (ClusterIP/LB), TLS не
используется (LAN — доверенная сеть, как registry).

Альтернативы: внешнее NAS/S3 — нет в контуре; NFS-backed PVC — нет NFS-сервера.

### 2. Пин MinIO: community fork `pgsty/minio` + приватный registry и `/opt/offline`

Официальные образы MinIO недоступны (см. Context), поэтому источник —
`docker.io/pgsty/minio` (community fork того же MinIO, UBI9 micro; API
S3-совместим с barman-object-store). Пин (проверено 01.01.2027):

- тег `RELEASE.2026-08-04T00-00-00Z` (последний на 01.01.2027);
- manifest list digest: `sha256:b6bfe7239bfc83fb90d31612d9704d86039dd714f7904b3f1ad68f211e602372`
  (linux/amd64 digest `sha256:2b36182f3479c58b5cba920f20479738ee85ce218de0596a244f9a1368268db9`);
- копия в приватном registry: `192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z`
  (`crane copy --insecure` без `--platform`, чтобы сохранить manifest list);
  манифест ссылается на `192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z@sha256:b6bfe723…`,
  `imagePullPolicy: IfNotPresent`;
- офлайн-путь: `crane pull --platform linux/amd64` → tar
  `/opt/offline/images/minio-RELEASE.2026-08-04T00-00-00Z.tar` на всех трёх
  нодах + импорт в containerd (`sudo ctr -n k8s.io images import`); команда
  импорта — в README компонента;
- пин добавляется в `images/common/images.list`, `docs/versions.md` и шапку
  `k8s/backup/minio.yaml`.

Альтернативы отклонены: Bitnami legacy `bitnamilegacy/minio:2025.7.23` —
замороженный архивный каталог (не для новых развёртываний); смена хранилища
на Garage/SeaweedFS — лишний риск несовместимости с barman-object-store и
больше объёма работ. `mc`-клиент нужен только на рабочей машине (в кластер не
ставится): проверки бакета — `mc` с LAN-адреса `http://192.168.88.215:9000`.

### 3. Секреты object store: `minio-root` (namespace `backup`) и `keycloak-db-backup` (namespace `keycloak`)

- Секрет `minio-root` (ns `backup`): ключи `MINIO_ROOT_USER` и
  `MINIO_ROOT_PASSWORD` — передаются в pod как env; создаётся вручную (в git —
  только placeholder и команда создания из README).
- Секрет `keycloak-db-backup` (ns `keycloak`): ключи `ACCESS_KEY`/`SECRET_KEY`
  — те же root-креды MinIO (для homelab допустимо, design D3; отдельный
  service account — возможное улучшение) — в git только placeholder.
- Бакет `keycloak-db` создаётся до включения `spec.backup` (`mc mb
  local/keycloak-db` с LAN-адреса MinIO).

### 4. Конфигурация бэкапа в `k8s/keycloak/db-cluster.yaml`

Добавляется `spec.backup`:

```yaml
backup:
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
  retentionPolicy: "30d"
```

**Причина отсутствия `schedule` в `spec.backup`:** в CRD CNPG 1.31.0
(`clusters.postgresql.cnpg.io`) поле `spec.backup.schedule` отсутствует —
`kubectl apply` падает с `strict decoding error: unknown field
"spec.backup.schedule"` (фактически в `spec.backup` только `barmanObjectStore`,
`retentionPolicy`, `target`, `volumeSnapshot`). Расписание базовых бэкапов
задаётся отдельным CRD `ScheduledBackup` (`postgresql.cnpg.io/v1`), документ
добавляется в тот же `k8s/keycloak/db-cluster.yaml`:

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: ScheduledBackup
metadata:
  name: keycloak-db-daily
  namespace: keycloak
spec:
  schedule: "0 0 0 * * *"   # robfig cron с обязательными секундами: ежедневно 00:00
  cluster:
    name: keycloak-db
  method: barmanObjectStore
  backupOwnerReference: cluster
```

CNPG применяет `backup` динамически — рестарт postgres-подов не требуется
(проверить: поды `keycloak-db-*` не пересоздавались, `currentPrimary` не
менялся). `serverName` обязателен для barman-каталога в S3. Оператор CNPG
1.31.0 выдаёт warning о deprecation нативного `barmanObjectStore` (удаление в
1.32.0); миграция на `plugin-barman-cloud` — отдельный change.

### 5. Проверка (критерий успеха)

- `kubectl -n keycloak get scheduledbackup keycloak-db-daily -o yaml` —
  расписание создано (`schedule: 0 0 0 * * *`, `method: barmanObjectStore`,
  `backupOwnerReference: cluster`, есть `status.lastCheckTime`), оператор
  запланировал первый запуск (`Next backup schedule`).
- `kubectl -n keycloak get backups` — объект `Backup` в `phase: completed`
  (тестовый `Backup` CR; плановый Backup должен появиться после первого
  запуска `ScheduledBackup` в 00:00).
- `kubectl -n keycloak get cluster keycloak-db -o yaml` — условие `Backup`
  без ошибок (`LastBackupSucceeded=True`, `ContinuousArchiving=True`).
- Логи оператора CNPG (`kubectl -n cnpg-system logs deploy/cnpg-cloudnative-pg`)
  — без ошибок бэкапа/архивирования (`Next backup schedule` показывает
  ближайший запуск).
- Объекты в бакете: `mc ls local/keycloak-db` (LAN-адрес MinIO) — префикс
  `keycloak-db/` с basebackup и `wals/`.
- WAL: `SELECT pg_switch_wal()` на primary → сегмент появляется в бакете.
- Ошибка: при неверных учётных данных (временная порча секрета
  `keycloak-db-backup`) `Backup` в `phase: failed` / условие с ошибкой, при
  этом IdP и БД работают; после восстановления секрета новый `Backup` —
  `completed`.
- Тестовое восстановление: процедура документируется в `k8s/backup/README.md`
  (включая «потеря кворума нод»), манифест восстановления в новый кластер
  `keycloak-db-restore` проверен `kubectl apply --dry-run=server`, само
  восстановление выполняется оператором вручную.

## Risks / Trade-offs

- [MinIO: один том TopoLVM на одной ноде → потеря тома = потеря бэкапов] →
  фиксировать риск в README; при появлении второго пула/ноды — перенос на
  distributed MinIO или внешний S3 (отдельный change).
- [Бэкапы и БД в одном кластере → отказ кластера = отказ и бэкапов] →
  принять для homelab; зафиксировать в README (вариант: вынести MinIO на
  отдельную ноду/VPS позже).
- [Нет шифрования → доступ к секрету = доступ к данным] → LAN-доверенная
  сеть, фиксировать риск; шифрование — отдельный change.
- [Образы в закрытом контуре] → пин через images.list + registry
  `192.168.88.210:5000` + `/opt/offline`, как все компоненты; без этого MinIO
  не стартует на нодах.
- [Community fork `pgsty/minio` вместо официального MinIO] → API MinIO
  совместим (barman-object-store проверяется на живом бэкапе/восстановлении);
  обновления зависят от мейнтейнера; при возврате официальных образов — перепин
  отдельным change.
- [Ёмкость: бэкапы Keycloak малы (<1Gi), 10Gi PVC достаточно] → проверить
  объём после первых бэкапов.
- [Временная порча секрета при проверке наблюдаемости ошибки (3.4)] →
  секрет восстанавливается сразу после проверки; на БД не влияет.

## Migration Plan

Порядок применения:
1. Пины образов: `images/common/images.list` + `docs/versions.md` + копия в
   `192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z` + tar в
   `/opt/offline/images/` на нодах.
2. `kubectl apply -f k8s/backup/minio.yaml` (namespace `backup`, PVC,
   Deployment, Service LB `.215`).
3. Создать секреты `minio-root` (ns `backup`) и `keycloak-db-backup`
   (ns `keycloak`) по инструкции README; создать бакет `keycloak-db`.
4. `kubectl apply -f k8s/keycloak/db-cluster.yaml` (добавляются `spec.backup`
   и `ScheduledBackup keycloak-db-daily`).
5. Проверка: `ScheduledBackup` создан (первый плановый запуск — 00:00),
   тестовый `Backup` → `phase: completed`, WAL-сегмент в бакете, ошибка доступа
   наблюдаема (IdP при этом отвечает) и восстановление секрета возвращает
   `completed`.
6. Документация: `k8s/backup/README.md`, `k8s/keycloak/README.md`,
   `docs/plan.md`, `docs/versions.md`.

Откат: убрать `spec.backup` из кластера (apply) → удалить `k8s/backup/`
(Deployment/Service/PVC/namespace) и LB-IP из `docs/plan.md`; остаётся: PVC с
данными бэкапов (удаляется вручную, если не нужен; Postgres-поды не
перезапускаются). Секреты `minio-root`, `keycloak-db-backup` удаляются вручную;
образ MinIO остаётся в registry/`/opt/offline`.

## Open Questions

- Шифрование бэкапов (ключи) — вынести в отдельный change (не блокирует).
- MinIO: root-креды vs отдельный service account для бэкапов — решено: root-креды
  (D3); отдельный service account — возможное улучшение отдельным change.
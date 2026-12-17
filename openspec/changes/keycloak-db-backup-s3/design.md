# Design

## Context

См. proposal.md — мотивация. Текущее состояние:

- Кластер `keycloak-db` (CNPG 1.31.0, PostgreSQL 18.7) работает в штатном
  режиме: primary `keycloak-db-3` (nuc3), две синхронные реплики (quorum),
  storage — локальные тома TopoLVM (`topolvm-thin`), без репликации.
- `spec.backup` в `k8s/keycloak/db-cluster.yaml` отсутствует; объектов `Backup`
  в namespace `keycloak` нет.
- В кластере нет ни одного S3-совместимого хранилища. Есть приватный registry
  (`k8s/registry/registry.yaml`, LB 192.168.88.210:5000) — единственный путь
  поставки новых образов в закрытый контур.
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
- Резервное копирование other БД (единственная БД сейчас — keycloak-db).
- Off-site/внешний S3 (бэкапы живут в LAN; вынос наружу — отдельный change).
- Шифрование бэкапов (CNPG barman-object-store поддерживает `encryption`, но
  включение сгенерирует ключи — вопрос на отдельный change; фиксируем как риск).
- Автоматическое тестовое восстановление (только документированная процедура +
  разовая ручная проверка оператором).

## Decisions

### 1. Object store: MinIO в кластере (Deployment + PVC topolvm-thin)

CNPG поддерживает только S3-compatible (barman-object-store, в т.ч. minio,
s3, azure). Внешнего S3 в LAN нет; MinIO — де-факто стандарт для homelab.
Развёртывание: **Deployment (1 реплика)** + PVC `topolvm-thin` (10Gi, RWO),
без distributed-режима (homelab, один том на одной ноде; риск фиксируется).
Service: ClusterIP + Cilium LB IPAM (адрес из пула .200–240, закрепляется
аннотацией, как у registry). Доступ только из LAN (ClusterIP/LB), TLS не
используется (LAN — доверенная сеть, как registry).

Альтернативы: внешнее NAS/S3 — нет в контуре; NFS-backed PVC — нет NFS-сервера.

### 2. Пин MinIO: chart + образ

Образ `quay.io/minio/minio` (актуальный stable, пин с дайджестом фиксируется в
`docs/versions.md` при реализации — версия НЕ выдумывается заранее; на этапе
реализации выбирается последний stable-тег, проверяется, и его дайджест
добавляется в `images/common/images.list` + `/opt/offline`). Путь поставки:
образы добавляются в golden-образы нод (`images/common/images.list`,
`scripts/04-images.sh`) или подтягиваются из приватного registry
192.168.88.210:5000. `imagePullPolicy: IfNotPresent`.

### 3. Секрет object store: `keycloak-db-backup` в namespace `keycloak`

Секрет с `ACCESS_KEY`/`SECRET_KEY` создаётся вручную оператором
(`kubectl create secret generic ... --from-literal=...`), в git — только
placeholder. МинIO-доступ настраивается через его же root-креды или отдельный
service account (решение реализации; в README — команда создания).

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
  schedule: "0 0 * * *"   # ежедневный базовый бэкап в 00:00
```

CNPG применяет `backup` динамически — рестарт postgres-подов не требуется.
`serverName` обязателен для barman-каталога в S3.

### 5. Проверка (критерий успеха)

- `kubectl -n keycloak get backups` — объект `Backup` в `phase: completed`.
- `kubectl -n keycloak get cluster keycloak-db -o jsonpath` — условие
  `Backup: True` / отсутствие ошибок.
-对象 в бакете: `mc ls` или проверка через MinIO console.
- Тестовое восстановление: `kubectl cnpg` restore procedure (документируется,
  выполняется оператором вручную, не в CI).

## Risks / Trade-offs

- [MinIO: один том TopoLVM на одной ноде → потеря тома = потеря бэкапов] →
  фиксировать риск в README; при появлении второго пула/ноды — перенос на
  distributed MinIO или внешний S3 (отдельный change).
- [Бэкапы и БД в одном кластере → отказ кластера = отказ и бэкапов] →
  принять для homelab; зафиксировать в README (вариант: вынести MinIO на
  отдельную ноду/VPS позже).
- [Нет шифрования → доступ к секрету = доступ к данным] → LAN-доверенная
  сеть, фиксировать риск; шифрование — отдельный change.
- [Образы в закрытом контуре] → пин через images.list + /opt/offline, как все
  компоненты; без этого MinIO не стартует на нодах.
- [Ёмкость: бэкапы Keycloak малы (<1Gi), 10Gi PVC достаточно] → проверить
  объём после первых бэкапов.

## Migration Plan

Порядок применения:
1. Пины образов: `images/common/images.list` + `docs/versions.md` (+ /opt/offline).
2. `kubectl apply -f k8s/backup/` (namespace, PVC, Deployment, Service).
3. Оператор создаёт секрет `keycloak-db-backup` (по инструкции README).
4. `kubectl apply -f k8s/keycloak/db-cluster.yaml` (добавляется `spec.backup`).
5. Проверка: `Backup` в `phase: completed`, WAL архивируются.

Откат: убрать `spec.backup` из кластера (apply) → удалить `k8s/backup/`
(Deployment/Service/PVC/namespace); остаётся: PVC с данными бэкапов (удаляется
вручную, если не нужен). Секрет удаляется вручную.

## Open Questions

- Шифрование бэкапов (ключи) — вынести в отдельный change (не блокирует).
- MinIO: root-креды vs отдельный service account для бэкапов — решить при
  реализации, на спеку не влияет.
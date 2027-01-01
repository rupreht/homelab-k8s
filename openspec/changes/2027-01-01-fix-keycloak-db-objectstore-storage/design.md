# Design

## Context

Сверено 01.01.2027:

- `ObjectStore.barmancloud.cnpg.io/v1` не поддерживает `secretKeyRef` для
  `destinationPath`/`endpointURL`, поэтому в git — placeholder'ы
  `${DESTINATION_PATH}`/`${ENDPOINT_URL}`, а значения хранятся в Secret
  `keycloak/keycloak-db-backup-s3` (change `keycloak-db-backup-external-s3`,
  `keycloak-db-backup-external-s3-secrets`) и подставляются
  `k8s/keycloak/apply-db-cluster.sh`.
- Argo CD Application `keycloak` (`apps/keycloak/application.yaml`) — ручная
  синхронизация (`argocd app sync keycloak`, без `selfHeal`/`prune`) каталога
  `k8s/keycloak` с `directory.include: {db-cluster.yaml,deployment.yaml,
  ciliumnetworkpolicy-admin-private.yaml,httproute-public.yaml}`. Синк 04:34 UTC
  01.01.2027 применил `db-cluster.yaml` с placeholder'ами → ObjectStore в
  кластере получил `${DESTINATION_PATH}`/`${ENDPOINT_URL}`.
- `Cluster keycloak-db`: `storage.size: 1Gi`, `wal_keep_size 512MB`. При сбое
  архивирования на `keycloak-db-2` накопилось 58 WAL-сегментов; PVC 1Gi
  заполнился (`pg_wal` 929M), `pg_rewind` не смог записать `pg_wal/xlogtemp`.
- TopoLVM `topolvm-thin-retain`: `allowVolumeExpansion: true`; на `nuc2`
  свободная ёмкость была 3.8G (`capacity.topolvm.io/lvm-thin`), а orphan
  `LogicalVolume` `pvc-45052334-4542-4bb1-b5c8-8e2f67cf51e4` (1Gi, без PV/PVC)
  занимал место.

## Goals / Non-Goals

**Goals:**
- Исключить повторное затирание `ObjectStore` placeholder'ами при ручном sync
  Argo CD.
- Вернуть `ContinuousArchiving=True`, догнать `keycloak-db-2` без потери данных
  и без восстановления из бэкапа.
- Дать PVC запас, достаточный для PostgreSQL + `wal_keep_size` + сегментов WAL.

**Non-Goals:**
- Восстановление из S3-бэкапа `20270101T035501` (данные не утрачены).
- Изменение схемы секретов/креда, ретенции/расписания, удаление MinIO.
- Включение автоматической синхронизации/`prune` Argo CD.

## Decisions

### 1. ObjectStore — отдельный шаблон вне include Argo CD

`k8s/keycloak/db-objectstore.yaml` содержит только `ObjectStore
keycloak-db-s3` с placeholder'ами и комментарием, почему файл нельзя включать в
include Argo CD. `k8s/keycloak/db-cluster.yaml` содержит `Cluster` и
`ScheduledBackup` без placeholder'ов. `apps/keycloak/application.yaml` include
не меняется (новый файл в него не входит) — в комментарии Application
зафиксировано предупреждение и причина.

Почему не `ignoreDifferences` в Argo CD: Argo CD всё равно применяет манифест
целиком при синке других ресурсов и оставляет в `last-applied-configuration`
placeholder'ы; вынос файла даёт однозначное разделение ответственности —
ObjectStore управляется только `apply-db-cluster.sh`, остальное — Argo CD.

### 2. `apply-db-cluster.sh`: рендер ObjectStore + применение потоком

Скрипт читает `DESTINATION_PATH`/`ENDPOINT_URL` из Secret (значения не
печатаются, рендер в памяти), подставляет их в `db-objectstore.yaml` и подаёт
`kubectl apply "$@" -f -` поток `ObjectStore → \n---\n → db-cluster.yaml`
(порядок важен: Cluster ссылается на ObjectStore по имени). Поддерживается
`--dry-run=server`.

### 3. `storage.size: 5Gi` и online-расширение PVC

`Cluster.spec.storage.size: 5Gi` в `db-cluster.yaml`. Оператор CNPG расширяет
PVC по одному через CSI `topolvm.io` (`resizeInUseVolumes: true`), файловая
система расширяется на ноде без рестарта пода (`MountVolume.NodeExpandVolume`).
На `nuc2` для расширения `keycloak-db-1` с 1Gi до 5Gi освобождён orphan
`LogicalVolume` `pvc-45052334-4542-4bb1-b5c8-8e2f67cf51e4` (1Gi; PV/PVC с этим
volumeHandle отсутствуют — проверено `kubectl get pv`/`get pvc -A`), ёмкость
`nuc2` стала 4.87G, расширение прошло.

### 4. Порядок восстановления (не restore, а rewind)

1. `apply-db-cluster.sh` возвращает фактические endpoint/бакет → сайдкар
   архивирует накопленные 58 WAL, `ContinuousArchiving=True`.
2. `spec.storage.size: 5Gi` → PVC `keycloak-db-2` 5Gi → `pg_rewind` на
   `keycloak-db-2` завершается, под становится `2/2`, репликация `streaming`.
3. После освобождения orphan-LV PVC `keycloak-db-1` расширяется до 5Gi.

Восстановление из бэкапа `20270101T035501` (Point-in-time на 03:55 UTC)
означало бы потерю ~7 часов записей Keycloak и не требовалось.

## Risks / Trade-offs

- `ObjectStore` больше не виден в Argo CD — изменения только через
  `apply-db-cluster.sh` и `--dry-run=server` (риск: `kubectl apply -f
  db-objectstore.yaml` напрямую применит placeholder'ы — предупреждение в
  шапке файла и README).
- Ручной `argocd app sync --prune` после выноса файла может удалить
  ранее отслеживаемый ObjectStore (как и Cluster/PVC — синк без `--prune`
  описан в `apps/keycloak/application.yaml` и README).
- Топология TopoLVM: 5Gi на каждом инстансе исчерпывают значительную часть VG
  `nuc1`/`nuc2` (~4.4Gi свободно на каждом после расширения); дальнейшее
  расширение и новые PVC на `nuc1`/`nuc2` требуют запаса.

## Rollback

- Вернуть `ObjectStore` в `db-cluster.yaml` и в include Argo CD нельзя без
  возврата инцидента (placeholder'ы); частичный откат — только
  `storage.size` обратно уменьшить нельзя (PVC не сжимаются), остаётся 5Gi.
- Откат применения `apply-db-cluster.sh` — применить предыдущий ObjectStore
  вручную из Secret (файлы `k8s/keycloak/apply-db-cluster.sh` из коммита до
  change); после отката остаются: PVC 5Gi, освобождённый orphan-LV утрачен
  (он не был связан с PV/PVC), `keycloak-db-2` — здоровая реплика.
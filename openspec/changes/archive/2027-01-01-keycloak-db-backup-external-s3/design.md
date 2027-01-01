# Design

## Context

Сверено 01.01.2027:

- Бэкапы `keycloak-db` идут через CNPG-I плагин Barman Cloud
  (`barman-cloud.cloudnative-pg.io`, релиз `plugin-barman-cloud` 0.9.0 /
  v0.16.0 в `cnpg-system`, change `keycloak-db-backup-plugin`) в локальный MinIO
  (`k8s/backup/minio.yaml`, `ObjectStore keycloak-db-s3`:
  `destinationPath: s3://keycloak-db/`, `endpointURL:
  http://minio.backup.svc.cluster.local:9000`, креды Secret
  `keycloak/keycloak-db-backup`). MinIO — один под на `nuc2` с PVC TopoLVM
  `topolvm-thin` 10Gi на одной ноде: потеря ноды/тома = потеря БД и её копий.
- `dev-raspisatr/raspisatr-db` уже бэкапится во внешний S3-совместимый бакет
  (ObjectStore `raspisatr-db-s3`, change raspisatr `82a0df88`):
  `endpointURL: https://storage.clo.ru`, `destinationPath:
  s3://s3-user-2938f4-default-bucket/backups`, `s3AddressingStyle: path`,
  `s3Credentials` — Secret `dev-raspisatr/raspisatr-db-backup-s3` (ключи
  `ACCESS_KEY_ID`/`ACCESS_SECRET_KEY`/`REGION` = `default`), `retentionPolicy:
  14d`, `data`/`wal` compression `gzip`. Объекты лежат под
  `backups/raspisatr-db/{base,wals}/…` (barman добавляет `<serverName>/`).
  Бэкапы работают (последний успешный 2027-01-01T03:00 UTC).
- Оператор просит хранить бэкапы `keycloak-db` на том же S3 и с теми же
  учётными данными.

## Goals / Non-Goals

**Goals:**
- Перевести `ObjectStore keycloak-db-s3` на внешний S3 `storage.clo.ru` (тот же
  бакет и креды, что у `raspisatr-db`), сохранив расписание, ретенцию и
  процедуру восстановления.
- Изолировать бэкапы двух БД в общем бакете по `serverName`
  (`backups/keycloak-db/` vs `backups/raspisatr-db/`).
- Обновить документацию (секрет, проверки, восстановление, MinIO).

**Non-Goals:**
- Удаление MinIO/его PVC/секретов и перенос старых бэкапов из MinIO во внешний
  S3 — отдельный change/решение оператора.
- Отдельные S3-ключи для `keycloak-db`, изменение ретенции (остаётся `30d`) или
  расписания (`0 0 0 * * *`).
- Апгрейд CNPG до 1.32 (не выпущен на 01.01.2027).

## Decisions

### 1. Целевое хранилище: внешний S3 `storage.clo.ru`, тот же бакет, что у `raspisatr-db`

`ObjectStore keycloak-db-s3` (ns `keycloak`, `k8s/keycloak/db-cluster.yaml`):

```yaml
spec:
  retentionPolicy: "30d"
  configuration:
    destinationPath: s3://s3-user-2938f4-default-bucket/backups
    endpointURL: https://storage.clo.ru
    # Ceph/RGW отдаёт бакет только path-style (https://storage.clo.ru/<bucket>/...).
    s3AddressingStyle: path
    s3Credentials:
      accessKeyId:
        name: keycloak-db-backup-s3
        key: ACCESS_KEY_ID
      secretAccessKey:
        name: keycloak-db-backup-s3
        key: ACCESS_SECRET_KEY
      region:
        name: keycloak-db-backup-s3
        key: REGION
    data:
      compression: gzip
    wal:
      compression: gzip
  instanceSidecarConfiguration:
    resources: {requests: {cpu: 10m, memory: 64Mi}, limits: {cpu: 200m, memory: 256Mi}}
```

- `serverName: keycloak-db` остаётся в `Cluster.spec.plugins[0].parameters`
  (webhook плагина v0.16.0 запрещает его в `ObjectStore.spec.configuration`).
  Barman кладёт объекты под `destinationPath/<serverName>/`:
  `backups/keycloak-db/{base,wals}/…` — с префиксом `raspisatr-db`
  (`backups/raspisatr-db/…`) не пересекается.
- `s3AddressingStyle: path` обязателен (как у `raspisatr-db`): RGW на
  `storage.clo.ru` не принимает виртуальный хост бакета как поддомен.
- **Сжатие `gzip` для `data`/`wal`** (как у `raspisatr-db` в этом же бакете):
  история `keycloak-db` во внешнем S3 начинается с нуля (прежние копии — в
  MinIO), несовместимости с прежним форматом нет; gzip уменьшает объём и
  трафик внешнего S3. Старые бэкапы в MinIO остаются как есть (без сжатия).
- `retentionPolicy: "30d"` сохраняется (у `raspisatr-db` — `14d`; ретенция
  barman применяется к своему `serverName`, префикс `raspisatr-db` не
  затрагивается).

### 2. Креды: Secret `keycloak-db-backup-s3` в namespace `keycloak`

- Значения — те же, что в `dev-raspisatr/raspisatr-db-backup-s3` (оператор
  копирует их вручную: `ACCESS_KEY_ID`, `ACCESS_SECRET_KEY`, `REGION=default`);
  в git — только placeholders и команда создания (create-if-missing, как в
  `k8s/backup/README.md`).
- Secret обязателен в namespace `keycloak`: `ObjectStore.s3Credentials`
  ссылается на Secret только в своём namespace (восстановленный кластер
  `keycloak-db-restore` в ns `keycloak` тоже его увидит).
- Прежний Secret `keycloak/keycloak-db-backup` (креды MinIO) и
  `backup/minio-root` остаются — MinIO пока развёрнут.
- Риск: общие ключи дают доступ к бэкапам обеих БД (`raspisatr-db` и
  `keycloak-db`) — принято по решению оператора; отдельные ключи/S3-политики —
  возможное улучшение отдельным change.

### 3. MinIO и старые бэкапы

- Новые бэкапы/ WAL `keycloak-db` пишутся только во внешний S3 (barman sidecar
  берёт конфигурацию из `ObjectStore`, смена применяется без пересоздания подов
  БД — PodSpec не меняется).
- Старые копии остаются в MinIO (бакет `keycloak-db`, до `20270101T033655`):
  они больше не связаны с действующим `ObjectStore`, но не удаляются; при
  необходимости восстановления из них — временно вернуть `ObjectStore` на MinIO
  (манифест — в истории change `keycloak-db-backup-plugin`, релиз-коммит
  `d58552d`/`c5de11d`). MinIO остаётся развёрнутым до отдельного решения об
  удалении (тогда же — судьба старых копий и секретов `minio-root`/
  `keycloak-db-backup`).

### 4. Восстановление

- Процедура в `k8s/backup/README.md` не меняется по сути: манифест
  `keycloak-db-restore` с `externalClusters[].plugin` (`barmanObjectName:
  keycloak-db-s3`, `serverName: keycloak-db`) и `bootstrap.recovery.source:
  keycloak-db-backup` (ссылка на `externalClusters[*].name` — имя остаётся).
  Источник данных — теперь объекты `backups/keycloak-db/…` во внешнем S3;
  sidecar восстановленного кластера читает Secret `keycloak-db-backup-s3` в
  ns `keycloak`.
- Проверка: тот же `kubectl apply --dry-run=server -f -` манифеста из README →
  `cluster.postgresql.cnpg.io/keycloak-db-restore created (server dry run)`.

### 5. Сеть и закрытый контур

- Внешний S3 `storage.clo.ru` — существующая зависимость кластера (работает для
  `dev-raspisatr/raspisatr-db`): egress с нод/подов к `https://storage.clo.ru`
  есть. Закрытый контур касается поставки образов/чартов; внешний бэкап-стока
  выбран оператором осознанно (данные — в РФ).
- Новых образов/чартов/пинов нет (`docs/versions.md`: «новые пины не
  требуются»).

## Risks / Trade-offs

- [Общие с `raspisatr-db` ключи доступа к S3] → принято оператором; риск: ключ
  даёт доступ к обеим БД-бэкапам; отдельные ключи/S3-политики — отдельным
  change.
- [Общий бакет: ошибка в `destinationPath`/`serverName` может задеть чужой
  префикс] → `serverName` остаётся `keycloak-db`, `destinationPath` общий
  (`…/backups`), barman пишет только под `backups/keycloak-db/`; проверка после
  применения: новые объекты только в `backups/keycloak-db/`, объекты
  `backups/raspisatr-db/` не изменены (spot-check списка/даты последнего
  raspisatr-бэкапа).
- [Внешняя зависимость: недоступность `storage.clo.ru` → ошибки архивирования
  WAL/бэкапов] → БД продолжает работать (сценарий «Хранилище недоступно»
  проверяется негативным тестом), ошибка видна в статусе `Backup`/
  `LastBackupSucceeded`; повторить попытку/починить доступ — оператору.
- [Данные IdP (пользователи, группы, клиенты) теперь хранятся во внешнем S3
  (RU)] → принято оператором; шифрование бэкапов — вне области (отдельный
  change).
- [Ретенция в общем бакете] → ретенция применяется barman к своему
  `serverName`-префиксу; проверить, что `backups/raspisatr-db/` не удаляются
  (список до/после изменения/удаления тестовых Backup — в задачах).
- [Старые бэкапы остаются только в MinIO] → зафиксировано в README и design;
  перенос/удаление — отдельным change; до удаления MinIO старые копии доступны.
- [Граница переключения хранилища: WAL `…0009` заархивирован ещё в MinIO] →
  один пограничный WAL-сегмент `000000090000001200000009` остался в MinIO
  (заархивирован до переключения), новые WAL/бэкапы — во внешнем S3. После
  первого планового бэкапа (02.01.2027) проверить, что во внешнем S3 есть WAL,
  покрывающий start LSN каждого base backup, либо выполнить тестовое
  восстановление — до удаления MinIO; тестовое восстановление сейчас не
  выполнялось (только dry-run манифеста).

## Migration Plan

Порядок применения:
1. Создать Secret `keycloak/keycloak-db-backup-s3` (значения из
   `dev-raspisatr/raspisatr-db-backup-s3`; в git только placeholders).
2. Обновить `k8s/keycloak/db-cluster.yaml` (`ObjectStore keycloak-db-s3`:
   внешний S3, path-style, gzip, секрет `keycloak-db-backup-s3`); комментарии;
   `kubectl apply --dry-run=server` → `kubectl apply -f k8s/keycloak/db-cluster.yaml`.
3. Проверить: ObjectStore/Cluster/ScheduledBackup, поды БД не пересоздавались,
   `ContinuousArchiving=True`, IdP discovery `200`, `SELECT count(*) FROM
   user_entity` → `2`.
4. Ручной `Backup keycloak-db-s3-test` (`method: plugin`) → `completed`;
   объекты во внешнем S3: `backups/keycloak-db/base/<id>/{backup.info,data.tar.gz}`;
   `backups/raspisatr-db/` не тронут.
5. WAL: `pg_switch_wal()` → объект `backups/keycloak-db/wals/…/*.gz`;
   условие `ContinuousArchiving=True`; логи CNPG/плагина без ошибок.
6. Негативный тест: испортить `ACCESS_SECRET_KEY` в `keycloak-db-backup-s3` →
   `Backup keycloak-db-s3-bad` → `failed` (зафиксировать фактический
   `status.error`/условие; IdP отвечает, поды без рестартов), восстановить
   секрет побайтово → `Backup keycloak-db-s3-ok` → `completed`.
7. Документация: `k8s/keycloak/README.md`, `k8s/backup/README.md`,
   `k8s/databases/README.md`, `docs/plan.md`, `docs/versions.md`; validate;
   архивация change; PR.

Откат: вернуть `ObjectStore keycloak-db-s3` на MinIO (revert манифеста из
истории change `keycloak-db-backup-plugin`) + `kubectl apply`; новые бэкапы во
внешнем S3 остаются, старые — в MinIO. Секрет `keycloak-db-backup-s3` можно
оставить/удалить вручную.

## Open Questions

- Удаление MinIO и перенос старых копий — отдельным change/решением оператора.
- Отдельные S3-ключи для `keycloak-db` — возможное улучшение.
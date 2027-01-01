# Proposal

## Why

Бэкапы `keycloak-db` сейчас пишутся в локальный MinIO внутри кластера
(`k8s/backup/minio.yaml`, PVC TopoLVM на одной ноде `nuc2`): потеря этой ноды
или тома означает потерю и БД, и её резервных копий. У `raspisatr-db`
(`dev-raspisatr`) бэкапы уже вынесены во внешний S3-совместимый бакет
(`https://storage.clo.ru`, бакет `s3-user-2938f4-default-bucket`, префикс
`backups/raspisatr-db/`). Оператор просит хранить бэкапы `keycloak-db` на том же
S3-бакете и с теми же учётными данными — единая точка хранения резервных копий
вне кластера.

## What Changes

- `ObjectStore keycloak-db-s3` (ns `keycloak`, `k8s/keycloak/db-cluster.yaml`)
  переводится на внешний S3: `endpointURL: https://storage.clo.ru`,
  `destinationPath: s3://s3-user-2938f4-default-bucket/backups`,
  `s3AddressingStyle: path`; креды — новый Secret `keycloak-db-backup-s3`
  (ключи `ACCESS_KEY_ID`/`ACCESS_SECRET_KEY`/`REGION`, те же значения, что у
  `dev-raspisatr/raspisatr-db-backup-s3`; в git — только placeholders);
  включается сжатие `data`/`wal` `gzip` (как у `raspisatr-db`); ретенция
  `30d` и `serverName: keycloak-db` (в `Cluster.spec.plugins[0].parameters`)
  сохраняются → объекты ложатся в `backups/keycloak-db/` без пересечения с
  `backups/raspisatr-db/`.
- Secret `keycloak-db-backup-s3` создаётся оператором вручную (копия кредов из
  `dev-raspisatr/raspisatr-db-backup-s3`, без хранения в git).
- Документация: `k8s/keycloak/README.md` (бэкапы во внешний S3, секрет,
  проверки), `k8s/backup/README.md` (MinIO остаётся развёрнутым, но новые
  бэкапы `keycloak-db` — во внешнем S3; восстановление — через
  `ObjectStore keycloak-db-s3`), `docs/plan.md`, `docs/versions.md`.

## Capabilities

### Modified Capabilities

- `database-backup`: бэкапы и WAL-архив `keycloak-db` хранятся во внешнем
  S3-совместимом хранилище `storage.clo.ru` (бакет `s3-user-2938f4-default-bucket`,
  префикс `backups/keycloak-db/`) с теми же учётными данными, что у
  `raspisatr-db`; расписание, ретенция и процедура восстановления сохраняются.

## Impact

- `k8s/keycloak/db-cluster.yaml` (`ObjectStore keycloak-db-s3`), `k8s/keycloak/README.md`;
- `k8s/backup/README.md`, `k8s/databases/README.md`, `docs/plan.md`, `docs/versions.md`;
- живой кластер: новый Secret `keycloak/keycloak-db-backup-s3` (ручное создание),
  обновление `ObjectStore` (поды БД не пересоздаются — PodSpec не меняется);
  старые бэкапы остаются в MinIO (`keycloak-db` бакет), новые — во внешнем S3;
  `dev-raspisatr/raspisatr-db` и его префикс `backups/raspisatr-db/` не
  затрагиваются.

## Вне области

- Удаление MinIO (`k8s/backup/minio.yaml`, namespace `backup`) и его PVC/
  секретов `minio-root`/`keycloak-db-backup` — отдельным change/решением
  оператора (сейчас MinIO остаётся развёрнутым, но для новых бэкапов
  `keycloak-db` не используется; старые бэкапы в нём сохраняются).
- Перенос старых бэкапов `keycloak-db` из MinIO во внешний S3.
- Отдельные S3-ключи для `keycloak-db` (сейчас — общие с `raspisatr-db`
  по решению оператора) и изменение ретенции/расписания.
- Апгрейд CNPG до 1.32 (не выпущен на 01.01.2027) — отдельный change.
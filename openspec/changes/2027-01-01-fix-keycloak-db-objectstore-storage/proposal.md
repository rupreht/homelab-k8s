# Proposal

## Why

01.01.2027 в 04:34 UTC ручной `argocd app sync keycloak` (Argo CD Application
`keycloak` синхронизирует каталог `k8s/keycloak`, в include входил
`db-cluster.yaml`) применил шаблонный `ObjectStore keycloak-db-s3` с
placeholder'ами `${DESTINATION_PATH}`/`${ENDPOINT_URL}` (они появились в git в
change `keycloak-db-backup-external-s3-secrets`, фактические значения живут в
Secret `keycloak/keycloak-db-backup-s3` и подставляются только скриптом
`apply-db-cluster.sh`). С 04:39 UTC:

- `ContinuousArchiving=False`: сайдкар barman-cloud вызывал
  `barman-cloud-wal-archive` с `--endpoint-url ${ENDPOINT_URL}` и
  `${DESTINATION_PATH}` → `Invalid s3 URL address: ${DESTINATION_PATH}`,
  `exit status 4`; WAL-архив не пополнялся;
- на бывшем primary `keycloak-db-2` накопилось 58 готовых WAL-сегментов
  (`pg_wal` 929M), PVC `keycloak-db-2` — 1Gi (`100%`), после пересоздания пода
  и switchover на `keycloak-db-1` `pg_rewind` падал с
  `FATAL: could not write to file "pg_wal/xlogtemp.162": No space left on device`;
  под `keycloak-db-2` застрял в `1/2 Running` (startup probe 500);
- на `nuc2` expansion PVC `keycloak-db-1` до 5Gi не помещался в VG TopoLVM
  (`available=3800039424` при требуемом приросте 4Gi) — мешал orphan
  `LogicalVolume` `pvc-45052334-4542-4bb1-b5c8-8e2f67cf51e4` (1Gi) без PV/PVC.

Восстановление из бэкапа `20270101T035501` не требовалось: `keycloak-db-1`
остался в роли primary со всеми данными, а реальные причины — Argo CD,
затирающий ObjectStore placeholder'ами, и слишком маленький PVC (1Gi при
`wal_keep_size 512MB`).

## What Changes

- `ObjectStore keycloak-db-s3` выносится из `k8s/keycloak/db-cluster.yaml` в
  отдельный шаблон `k8s/keycloak/db-objectstore.yaml` с placeholder'ами;
  шаблон **не входит** в `directory.include` Argo CD Application `keycloak`
  (`apps/keycloak/application.yaml`), поэтому `argocd app sync keycloak` больше
  не может затереть фактические S3-параметры. `Cluster keycloak-db` и
  `ScheduledBackup keycloak-db-daily` остаются в `db-cluster.yaml` без
  placeholder'ов и продолжают синхронизироваться Argo CD.
- `k8s/keycloak/apply-db-cluster.sh` рендерит `db-objectstore.yaml` (подстановка
  `DESTINATION_PATH`/`ENDPOINT_URL` из Secret `keycloak-db-backup-s3`) и
  применяет потоком `ObjectStore → Cluster → ScheduledBackup`.
- `Cluster keycloak-db`: `spec.storage.size` 5Gi вместо 1Gi (PVC обоих
  инстансов расширены online на `topolvm-thin-retain`; на `nuc2` освобождён
  orphan-LV).
- Документация: `k8s/keycloak/README.md`, `k8s/databases/README.md`,
  `k8s/backup/README.md`, `docs/plan.md`, `docs/versions.md`.

## Capabilities

### Modified Capabilities

- `database-backup`: ObjectStore вынесен из зоны ответственности Argo CD
  (значения S3 не затираются placeholder'ами при sync); добавлены требования к
  размеру хранилища инстансов (5Gi, достаточно для `wal_keep_size` и запаса
  WAL-сегментов).

## Impact

- `k8s/keycloak/db-objectstore.yaml` (новый), `k8s/keycloak/db-cluster.yaml`,
  `k8s/keycloak/apply-db-cluster.sh`, `apps/keycloak/application.yaml`,
  документация.
- Живой кластер: `ObjectStore` — фактические значения из Secret (применено
  скриптом); PVC `keycloak-db-1`/`keycloak-db-2` — 5Gi (online-expansion);
  orphan `LogicalVolume` на `nuc2` удалён; `keycloak-db-2` вернулся в строй
  (`2/2`, `streaming`); перезагрузка подов/потеря данных не требуются.

## Вне области

- Восстановление кластера из бэкапа `20270101T035501` (не требуется: primary
  `keycloak-db-1` сохранил данные, реплика догнана через `pg_rewind`).
- Изменение `objectstore`/`ScheduledBackup`/ретенции/расписания; удаление MinIO
  и старых копий; изменение `apply-db-cluster.sh` в части формата Secret.
- Автоматизация синхронизации Argo CD (`selfHeal`/`prune`) — по-прежнему
  ручная синхронизация без `--prune`.
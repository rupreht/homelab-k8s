# Tasks

## 1. Восстановление живой БД (инцидент 01.01.2027)

- [x] 1.1 Вернуть фактические значения S3 в `ObjectStore keycloak-db-s3`:
      `k8s/keycloak/apply-db-cluster.sh` (до выноса ObjectStore в отдельный
      файл — скрипт применил шаблон с подстановкой из Secret). Проверка:
      `kubectl -n keycloak get objectstore keycloak-db-s3 -o jsonpath='{.spec.configuration.destinationPath}{" "}{.spec.configuration.endpointURL}{"\n"}'`
      совпадает с `DESTINATION_PATH`/`ENDPOINT_URL` Secret, условие
      `ContinuousArchiving=True`.
      - **Выполнено**: `apply-db-cluster.sh` → `objectstore configured`;
        `ContinuousArchiving=True (Continuous archiving is working)`;
        сайдкар `keycloak-db-2` заархивировал накопленные 58 WAL-сегментов.
- [x] 1.2 Расширить PVC инстансов до 5Gi (`Cluster.spec.storage.size: 5Gi`):
      `kubectl -n keycloak patch cluster keycloak-db --type=merge -p '{"spec":{"storage":{"size":"5Gi"}}}'`;
      на `nuc2` удалить orphan `LogicalVolume`
      `pvc-45052334-4542-4bb1-b5c8-8e2f67cf51e4` (1Gi, без PV/PVC). Проверка:
      PVC `keycloak-db-1`/`keycloak-db-2` `5Gi`, `df` → `5.0G`; `pg_rewind` на
      `keycloak-db-2` завершился, под `2/2 Running`, в `pg_stat_replication`
      `keycloak-db-2 | streaming | quorum`.
      - **Выполнено**: PVC `keycloak-db-2` 5Gi сразу, `keycloak-db-1` — после
        удаления orphan-LV (capacity `nuc2`: `3800039424` → `4873781248` байт);
        оба PVC `5Gi`, `df`: `5.0G 702M 4.4G 14%`; `keycloak-db-2` `2/2 Running`,
        `currentPrimary=keycloak-db-1`, условия `Ready=True`,
        `ContinuousArchiving=True`, `LastBackupSucceeded=True`. Восстановление
        из бэкапа `20270101T035501` не потребовалось.

## 2. Код и манифесты (ветка fix/keycloak-db-objectstore-storage)

- [x] 2.1 Вынести `ObjectStore keycloak-db-s3` из `k8s/keycloak/db-cluster.yaml`
      в `k8s/keycloak/db-objectstore.yaml` (шаблон с placeholder'ами);
      обновить комментарии; `db-cluster.yaml` — только `Cluster` (storage `5Gi`)
      и `ScheduledBackup`. Проверка: `rg -n 'kind: ObjectStore'
      k8s/keycloak/`, `k8s/keycloak/apply-db-cluster.sh --dry-run=server`.
      - **Выполнено**: `k8s/keycloak/db-objectstore.yaml` создан,
        `db-cluster.yaml` без ObjectStore, `size: 5Gi`; dry-run скрипта →
        `objectstore ... unchanged`, `cluster ... configured`,
        `scheduledbackup ... unchanged` (server dry run), без ошибок.
- [x] 2.2 Обновить `k8s/keycloak/apply-db-cluster.sh`: рендер `db-objectstore.yaml`
      + поток `ObjectStore → Cluster → ScheduledBackup`; документация
      (`k8s/keycloak/README.md`, `k8s/databases/README.md`,
      `k8s/backup/README.md`, `docs/plan.md`, `docs/versions.md`) и
      `apps/keycloak/application.yaml` (комментарий: `db-objectstore.yaml` вне
      include Argo CD). Проверка: `bash -n k8s/keycloak/apply-db-cluster.sh`,
      `openspec validate --all --strict`, `k8s/keycloak/apply-db-cluster.sh
      --dry-run=server`.
      - **Выполнено**: скрипт и документация обновлены, проверки пройдены
        (`openspec validate --all --strict` — см. фактический вывод в конце
        задачи), `apps/keycloak/application.yaml` include не изменён (новый
        файл в нём отсутствует).

## 3. Применение и проверка

- [x] 3.1 Применить `k8s/keycloak/apply-db-cluster.sh` (после выноса файлов) и
      убедиться, что повторный запуск идемпотентен (`unchanged`/`configured`,
      поды не пересоздаются). Проверка:
      `kubectl -n keycloak get pods -o wide`,
      `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{range .status.conditions[*]}{.type}={.status} {end}'`.
      - **Выполнено**: `apply-db-cluster.sh` → `objectstore ... unchanged`,
        `cluster ... configured`, `scheduledbackup ... unchanged`; `kubectl diff`
        по отрендеренному потоку пуст (фактических изменений в кластере нет),
        поды `keycloak-db-1`/`keycloak-db-2` — `2/2 Running`, `restarts=0`,
        `currentPrimary=keycloak-db-1`, `Ready=True`,
        `ContinuousArchiving=True`, `LastBackupSucceeded=True`,
        `ObjectStore` совпадает с Secret (`objectstore matches Secret: ok`),
        `pg_stat_replication`: `keycloak-db-2|streaming|quorum`,
        `SELECT count(*) FROM user_entity` → `2`.

## 4. Git

- [x] 4.1 Коммит в ветке `fix/keycloak-db-objectstore-storage` (не в `main`),
      PR — по правилам репозитория.
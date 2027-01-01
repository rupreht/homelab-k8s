# Tasks

## 1. Секрет внешнего S3 (вне git)

- [x] 1.1 Создать Secret `keycloak-db-backup-s3` в namespace `keycloak` с
      ключами `ACCESS_KEY_ID`/`ACCESS_SECRET_KEY`/`REGION` — те же значения,
      что в `dev-raspisatr/raspisatr-db-backup-s3` (скопировать без вывода
      значений; сверить sha256 значений до/после). Проверка:
      `kubectl -n keycloak get secret keycloak-db-backup-s3 -o go-template='{{range $k,$v := .data}}{{$k}} {{end}}'`
      → `ACCESS_KEY_ID ACCESS_SECRET_KEY REGION`; `git grep -F` по сгенерированным
      значениям — пусто. Команда создания (create-if-missing, placeholders/env) —
      в `k8s/keycloak/README.md` (задача 4.1).
      - **Выполнено**: Secret `keycloak/keycloak-db-backup-s3` создан
        create-if-missing копированием `.data` из
        `dev-raspisatr/raspisatr-db-backup-s3` (без вывода значений);
        `kubectl -n keycloak get secret keycloak-db-backup-s3 -o go-template='{{range $k,$v := .data}}{{$k}} {{end}}'`
        → `ACCESS_KEY_ID ACCESS_SECRET_KEY REGION `; sha256 значений (decoded)
        до/после совпадают; `git grep -F` по значениям — пусто.

## 2. ObjectStore keycloak-db-s3 → внешний S3 (k8s/keycloak/db-cluster.yaml)

- [x] 2.1 Обновить документ `ObjectStore keycloak-db-s3` (design D1–D3):
      `destinationPath: s3://s3-user-2938f4-default-bucket/backups`,
      `endpointURL: https://storage.clo.ru`, `s3AddressingStyle: path`,
      `s3Credentials` из Secret `keycloak-db-backup-s3` (ключи
      `ACCESS_KEY_ID`/`ACCESS_SECRET_KEY`/`REGION`),
      `data.compression: gzip` и `wal.compression: gzip`; `retentionPolicy: "30d"`
      и `instanceSidecarConfiguration` — без изменений; обновить комментарии
      («почему»: внешний S3/RU, path-style RGW, gzip, общие креды с raspisatr-db,
      `serverName` остаётся в `Cluster.spec.plugins[0].parameters` → префикс
      `backups/keycloak-db/`). Проверка:
      `kubectl apply --dry-run=server -f k8s/keycloak/db-cluster.yaml` без ошибок.
      - **Выполнено**: `k8s/keycloak/db-cluster.yaml` обновлён (ObjectStore:
        внешний S3, path-style, креды `keycloak-db-backup-s3`, `data`/`wal`
        `gzip`, retention `30d` и `instanceSidecarConfiguration` без изменений;
        комментарии в шапке/ObjectStore/Cluster обновлены). Проверка:
        `kubectl apply --dry-run=server -f k8s/keycloak/db-cluster.yaml` →
        `objectstore.barmancloud.cnpg.io/keycloak-db-s3 configured (server dry run)`,
        `cluster.postgresql.cnpg.io/keycloak-db configured (server dry run)`,
        `scheduledbackup.postgresql.cnpg.io/keycloak-db-daily configured (server dry run)`.
- [x] 2.2 Применить `kubectl apply -f k8s/keycloak/db-cluster.yaml` (PodSpec
      не меняется — поды БД не должны пересоздаваться). Проверка:
      `kubectl -n keycloak get objectstore keycloak-db-s3 -o jsonpath='{.spec.configuration.destinationPath}{" "}{.spec.configuration.endpointURL}{" "}{.spec.configuration.s3AddressingStyle}{" "}{.spec.retentionPolicy}{"\n"}'`
      → `s3://s3-user-2938f4-default-bucket/backups https://storage.clo.ru path 30d`;
      `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.spec.plugins[0].name}{" "}{.spec.plugins[0].isWALArchiver}{" "}{.spec.plugins[0].parameters.barmanObjectName}{" "}{.spec.plugins[0].parameters.serverName}{"\n"}'`
      → `barman-cloud.cloudnative-pg.io true keycloak-db-s3 keycloak-db`;
      `kubectl -n keycloak get pods -l cnpg.io/cluster=keycloak-db` — оба
      `Running`, `restartCount` 0, `startTime` прежние (поды не пересоздавались);
      `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{range .status.conditions[*]}{.type}={.status};{end}'`
      — `Ready=True`, `ContinuousArchiving=True`; IdP discovery `200`; `SELECT
      count(*) FROM user_entity` → `2`.
      - **Выполнено**: `kubectl apply -f k8s/keycloak/db-cluster.yaml` → все три
        объекта `configured`. ObjectStore → `s3://s3-user-2938f4-default-bucket/backups https://storage.clo.ru path 30d`
        (`s3Credentials` — `keycloak-db-backup-s3/ACCESS_KEY_ID`,
        `keycloak-db-backup-s3/ACCESS_SECRET_KEY`, `keycloak-db-backup-s3/REGION`;
        `data=gzip wal=gzip`); plugins →
        `barman-cloud.cloudnative-pg.io true keycloak-db-s3 keycloak-db`;
        ScheduledBackup → `0 0 0 * * * plugin barman-cloud.cloudnative-pg.io`.
        Поды не пересоздавались: `keycloak-db-1` `startTime=2027-01-01T03:25:22Z`
        `restarts=0`, `keycloak-db-2` `startTime=2027-01-01T03:25:55Z`
        `restarts=0` (оба `2/2 Running`), `keycloak-67fb9fd967-dz47l`
        `startTime=2026-12-26T19:37:33Z`; `currentPrimary=keycloak-db-2`,
        условия `Ready=True;ContinuousArchiving=True;LastBackupSucceeded=True;`;
        IdP discovery `200`; `SELECT count(*) FROM user_entity` → `2`.

## 3. Проверки живого кластера и внешнего S3

- [x] 3.1 Позитивный бэкап во внешний S3: создать `Backup keycloak-db-s3-test`
      (`method: plugin`, `pluginConfiguration.name:
      barman-cloud.cloudnative-pg.io`) → `completed`. Проверка: `kubectl -n
      keycloak get backups` — `keycloak-db-s3-test plugin completed`;
      `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{range .status.conditions[?(@.type=="LastBackupSucceeded")]}{.status} {.reason}{end}'`
      → `True …`; во внешнем бакете (`mc`, путь `backups/keycloak-db/`)
      появились `backups/keycloak-db/base/<id>/backup.info` и `data.tar.gz`;
      объекты `backups/raspisatr-db/…` не тронуты (список/последний бэкап
      raspisatr-db на месте); старые объекты в MinIO (`keycloak-db`) на месте.
      - **Выполнено**: `Backup keycloak-db-s3-test` → `method=plugin
        phase=completed backupId=20270101T035304 error=`; `LastBackupSucceeded`
        → `True LastBackupSucceeded`. Во внешнем S3 (листинг без кредов):
        `keycloak-db/base/20270101T035304/backup.info` (1.4KiB) и
        `keycloak-db/base/20270101T035304/data.tar.gz` (4.5MiB). Объекты
        `backups/raspisatr-db/`: последний base
        `raspisatr-db/base/20270101T030001/{backup.info,data.tar.gz}` на месте;
        из 53 базовых объектов бакета (baseline до изменения) ни один не исчез.
        MinIO: все 35 старых объектов на месте (в MinIO в момент переключения
        добавился один WAL-сегмент `…0009`, остальные без изменений).
- [x] 3.2 WAL: на primary `SELECT pg_switch_wal();` → в внешнем бакете
      появляется `backups/keycloak-db/wals/<timeline>/<segment>.gz`;
      `ContinuousArchiving=True`; логи CNPG и плагина без ошибок бэкапа/архива.
      Проверка: команды из спеки (`mc` со списком `backups/keycloak-db | grep
      '/wals/'`), `kubectl -n cnpg-system logs deploy/cnpg-cloudnative-pg
      --since=10m | grep -iE 'Backup failed|backup.*(error|fail)'` — пусто.
      - **Выполнено**: на primary `keycloak-db-2` `SELECT pg_switch_wal()` →
        `12/A000880`; во внешнем S3 появился
        `wals/0000000900000012/00000009000000120000000A.gz` (17KiB, gzip) под
        `backups/keycloak-db/`; условие `ContinuousArchiving=True`; логи CNPG
        (`--since=10m`, после успешного бэкапа) и сайдкара `plugin-barman-cloud`
        без ошибок бэкапа/архива. Примечание: команда из спеки была уточнена —
        `mc ls --recursive clo/s3-user-2938f4-default-bucket` с
        `grep 'backups/keycloak-db/wals/'` (при листинге с префиксом `mc`
        печатает пути относительно него); объект
        `backups/keycloak-db/wals/0000000900000012/00000009000000120000000A.gz`
        виден.
- [x] 3.3 Негативный тест: временно испортить `ACCESS_SECRET_KEY` в Secret
      `keycloak-db-backup-s3`, создать `Backup keycloak-db-s3-bad` → `failed`;
      зафиксировать фактический `status.phase`/`status.error` и условие
      `LastBackupSucceeded` (`False LastBackupFailed`), во время окна отказа
      IdP discovery → `200`, поды `keycloak-*`/`keycloak-db-*` `Running`
      (`restarts 0`); восстановить секрет побайтово (sha256 значений
      совпадает), создать `Backup keycloak-db-s3-ok` → `completed`,
      `LastBackupSucceeded=True`. Если фактический текст error отличается от
      `failed rpc error: code = Unknown desc = exit status 1` — синхронизировать
      THEN в `specs/database-backup/spec.md`. Зафиксировать факты в tasks и
      `docs/versions.md`.
      - **Выполнено**: временно испорчен `ACCESS_SECRET_KEY` в
        `keycloak-db-backup-s3` (исходные значения сохранялись вне вывода в
        файле с `umask 077`, затем удалён); `Backup keycloak-db-s3-bad` →
        `status.phase=failed`, `status.error=rpc error: code = Unknown desc = exit status 1`
        (jsonpath `{.status.phase}{" "}{.status.error}` →
        `failed rpc error: code = Unknown desc = exit status 1` — совпадает с
        THEN спеки), `LastBackupSucceeded=False LastBackupFailed`; во время окна
        IdP discovery `200`, поды `keycloak-67fb9fd967-dz47l`, `keycloak-db-1`,
        `keycloak-db-2` — `Running`, `RESTARTS 0`. Секрет восстановлен
        побайтово (sha256 значений до/после совпадают), `Backup
        keycloak-db-s3-ok` → `phase=completed` (`backupId=20270101T035501`),
        `LastBackupSucceeded=True`. Спека `specs/database-backup/spec.md`
        синхронизирована: имя ключа `ACCESS_SECRET_KEY`, команда листинга WAL
        (см. 3.2); THEN ошибки совпал.

## 4. Документация (Definition of Done)

- [x] 4.1 Обновить `k8s/keycloak/README.md`: раздел «Бэкапы БД IdP» — внешний
      S3 (`https://storage.clo.ru`, бакет `s3-user-2938f4-default-bucket`,
      префикс `backups/keycloak-db/`, path-style, gzip, retention 30d, креды
      Secret `keycloak-db-backup-s3` — те же, что у `raspisatr-db`); команда
      создания секрета (create-if-missing, placeholders/env); команды проверки
      (alias/env `MC_HOST_clo`, список `backups/keycloak-db`); примечание:
      старые копии остаются в MinIO, MinIO пока развёрнут, откат на MinIO;
      предусловия. Проверка: структура/команды по `.clinerules/IaC.md`,
      команды копируемы/идемпотентны, секретов нет.
      - **Выполнено**: `k8s/keycloak/README.md` обновлён: файловая таблица,
        предусловия (Secret `keycloak-db-backup-s3`, внешний S3, MinIO legacy),
        раздел «Бэкапы БД IdP» (внешний S3, create-if-missing копированием из
        `dev-raspisatr/raspisatr-db-backup-s3` + alternative с placeholders/env,
        MC_HOST_clo-проверка, примечание о старых копиях в MinIO и откате),
        «Проверка»/«Ожидаемо», «Ограничения», «Удаление», добавлен факт
        01.01.2027; секретов нет.
- [x] 4.2 Обновить `k8s/backup/README.md`: MinIO остаётся развёрнутым, но
      новые бэкапы `keycloak-db` идут во внешний S3 (change
      `keycloak-db-backup-external-s3`), прежние копии — в MinIO; раздел
      «Восстановление» — источник внешний S3 через `ObjectStore keycloak-db-s3`
      (манифест `keycloak-db-restore` с `externalClusters[].plugin` +
      `bootstrap.recovery.source`; проверка dry-run сервера — повторить на
      актуальном README). Проверка: YAML из README (сняв отступ) →
      `kubectl apply --dry-run=server -f -` → `cluster.postgresql.cnpg.io/keycloak-db-restore
      created (server dry run)`; нет утверждений, что новые бэкапы пишутся в
      MinIO.
      - **Выполнено**: `k8s/backup/README.md` обновлён (заголовок/схема/
        предусловия/установка/проверка/факты 01.01.2027/восстановление/потеря
        кворума/ограничения/диагностика/удаление): MinIO — legacy-копии,
        новые бэкапы — внешний S3; восстановление читает
        `backups/keycloak-db/` через `ObjectStore keycloak-db-s3`. YAML
        манифеста `keycloak-db-restore` из README (отступ снят) →
        `kubectl apply --dry-run=server` →
        `cluster.postgresql.cnpg.io/keycloak-db-restore created (server dry run)`.
        Также обновлён `k8s/databases/README.md` (раздел «Удаление»: старые
        копии в MinIO остаются, новые бэкапы `keycloak-db` — во внешнем S3).
        В «Ограничения» добавлена граница переключения хранилища (WAL `…0009`
        в MinIO; после первого планового бэкапа 02.01.2027 проверить покрытие
        WAL / тестовое восстановление до удаления MinIO).
- [x] 4.3 Обновить `docs/plan.md` (бэкапы БД IdP — внешний S3
      `storage.clo.ru`, бакет/префикс; MinIO — развёрнут, новые бэкапы не
      пишет) и `docs/versions.md` (запись журнала: новые пины не требуются —
      изменение места хранения бэкапов; фактические выводы проверок). Проверка:
      `openspec validate --all --strict` → passed, 0 failed; `git grep -F` по
      секретам — пусто.
      - **Выполнено**: `docs/plan.md` — добавлен блок change
        `keycloak-db-backup-external-s3` (внешний S3 `storage.clo.ru`, бакет
        `s3-user-2938f4-default-bucket`, префикс `backups/keycloak-db/`,
        path-style, gzip; MinIO — legacy), обновлены строка таблицы «Что
        развёрнуто» и IP-план (MinIO — legacy-копии). `docs/versions.md` —
        запись в шапке («новые пины не требуются») и журнал `2027-01-01`
        (фактические выводы проверок). `openspec validate --all --strict` →
        `Totals: 23 passed, 0 failed (23 items)`; `git grep -F` по значениям
        секретов — пусто. Учтён `k8s/databases/README.md` (Impact в
        `proposal.md`, раздел «Удаление» обновлён — см. 4.2).

## Workflow follow-up

- Обновить `openspec/specs/` (архивация `database-backup`) и заархивировать
  change после проверки DoD — по workflow проекта; коммит, ветка, PR.
  **Выполнено**: `openspec archive keycloak-db-backup-external-s3 --yes` → канон
  `openspec/specs/database-backup/spec.md` обновлён (3 MODIFIED требования);
  change перенесён в `openspec/changes/archive/2027-01-01-keycloak-db-backup-external-s3/`;
  `openspec validate --all --strict` → `Totals: 22 passed, 0 failed (22 items)`.
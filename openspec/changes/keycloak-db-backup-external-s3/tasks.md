# Tasks

## 1. Секрет внешнего S3 (вне git)

- [ ] 1.1 Создать Secret `keycloak-db-backup-s3` в namespace `keycloak` с
      ключами `ACCESS_KEY_ID`/`ACCESS_SECRET_KEY`/`REGION` — те же значения,
      что в `dev-raspisatr/raspisatr-db-backup-s3` (скопировать без вывода
      значений; сверить sha256 значений до/после). Проверка:
      `kubectl -n keycloak get secret keycloak-db-backup-s3 -o go-template='{{range $k,$v := .data}}{{$k}} {{end}}'`
      → `ACCESS_KEY_ID ACCESS_SECRET_KEY REGION`; `git grep -F` по сгенерированным
      значениям — пусто. Команда создания (create-if-missing, placeholders/env) —
      в `k8s/keycloak/README.md` (задача 4.1).

## 2. ObjectStore keycloak-db-s3 → внешний S3 (k8s/keycloak/db-cluster.yaml)

- [ ] 2.1 Обновить документ `ObjectStore keycloak-db-s3` (design D1–D3):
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
- [ ] 2.2 Применить `kubectl apply -f k8s/keycloak/db-cluster.yaml` (PodSpec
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

## 3. Проверки живого кластера и внешнего S3

- [ ] 3.1 Позитивный бэкап во внешний S3: создать `Backup keycloak-db-s3-test`
      (`method: plugin`, `pluginConfiguration.name:
      barman-cloud.cloudnative-pg.io`) → `completed`. Проверка: `kubectl -n
      keycloak get backups` — `keycloak-db-s3-test plugin completed`;
      `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{range .status.conditions[?(@.type=="LastBackupSucceeded")]}{.status} {.reason}{end}'`
      → `True …`; во внешнем бакете (`mc`, путь `backups/keycloak-db/`)
      появились `backups/keycloak-db/base/<id>/backup.info` и `data.tar.gz`;
      объекты `backups/raspisatr-db/…` не тронуты (список/последний бэкап
      raspisatr-db на месте); старые объекты в MinIO (`keycloak-db`) на месте.
- [ ] 3.2 WAL: на primary `SELECT pg_switch_wal();` → в внешнем бакете
      появляется `backups/keycloak-db/wals/<timeline>/<segment>.gz`;
      `ContinuousArchiving=True`; логи CNPG и плагина без ошибок бэкапа/архива.
      Проверка: команды из спеки (`mc` со списком `backups/keycloak-db | grep
      '/wals/'`), `kubectl -n cnpg-system logs deploy/cnpg-cloudnative-pg
      --since=10m | grep -iE 'Backup failed|backup.*(error|fail)'` — пусто.
- [ ] 3.3 Негативный тест: временно испортить `SECRET_KEY` в Secret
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

## 4. Документация (Definition of Done)

- [ ] 4.1 Обновить `k8s/keycloak/README.md`: раздел «Бэкапы БД IdP» — внешний
      S3 (`https://storage.clo.ru`, бакет `s3-user-2938f4-default-bucket`,
      префикс `backups/keycloak-db/`, path-style, gzip, retention 30d, креды
      Secret `keycloak-db-backup-s3` — те же, что у `raspisatr-db`); команда
      создания секрета (create-if-missing, placeholders/env); команды проверки
      (alias/env `MC_HOST_clo`, список `backups/keycloak-db`); примечание:
      старые копии остаются в MinIO, MinIO пока развёрнут, откат на MinIO;
      предусловия. Проверка: структура/команды по `.clinerules/IaC.md`,
      команды копируемы/идемпотентны, секретов нет.
- [ ] 4.2 Обновить `k8s/backup/README.md`: MinIO остаётся развёрнутым, но
      новые бэкапы `keycloak-db` идут во внешний S3 (change
      `keycloak-db-backup-external-s3`), прежние копии — в MinIO; раздел
      «Восстановление» — источник внешний S3 через `ObjectStore keycloak-db-s3`
      (манифест `keycloak-db-restore` с `externalClusters[].plugin` +
      `bootstrap.recovery.source`; проверка dry-run сервера — повторить на
      актуальном README). Проверка: YAML из README (сняв отступ) →
      `kubectl apply --dry-run=server -f -` → `cluster.postgresql.cnpg.io/keycloak-db-restore
      created (server dry run)`; нет утверждений, что новые бэкапы пишутся в
      MinIO.
- [ ] 4.3 Обновить `docs/plan.md` (бэкапы БД IdP — внешний S3
      `storage.clo.ru`, бакет/префикс; MinIO — развёрнут, новые бэкапы не
      пишет) и `docs/versions.md` (запись журнала: новые пины не требуются —
      изменение места хранения бэкапов; фактические выводы проверок). Проверка:
      `openspec validate --all --strict` → passed, 0 failed; `git grep -F` по
      секретам — пусто.

## Workflow follow-up

- Обновить `openspec/specs/` (архивация `database-backup`) и заархивировать
  change после проверки DoD — по workflow проекта; коммит, ветка, PR.
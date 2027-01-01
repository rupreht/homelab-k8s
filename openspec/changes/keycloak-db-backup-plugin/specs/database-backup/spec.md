# database-backup

## Purpose

Резервное копирование кластера БД IdP (`keycloak-db`, CloudNativePG) в
S3-совместимое хранилище: расписания базовых бэкапов и бар-роллы WAL, контроль
успешности и проверяемость восстановления, чтобы потеря ноды или primary не
приводила к безвозвратной потере данных Keycloak.

## MODIFIED Requirements

### Requirement: Кластер БД IdP имеет настроенный внешний бэкап
Кластер `keycloak-db` SHALL иметь включённое резервное копирование в
S3-совместимое хранилище через CNPG-I плагин Barman Cloud
(`barman-cloud.cloudnative-pg.io`) с ежедневным (не реже 1 раза в сутки)
расписанием базовых бэкапов и непрерывным архивированием WAL (бар-роллы), чтобы
восстановление сводилось к потере не более 24 часов данных; нативный
`spec.backup.barmanObjectStore` SHALL NOT использоваться.

#### Scenario: Бэкапы выполняются через CNPG-I плагин Barman Cloud
- **WHEN** выполняют
  `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.spec.plugins[0].name}{" "}{.spec.plugins[0].isWALArchiver}{" "}{.spec.plugins[0].parameters.barmanObjectName}{" "}{.spec.plugins[0].parameters.serverName}{"\n"}'`,
  `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.spec.backup}{"\n"}'`
  и
  `kubectl -n keycloak get objectstore keycloak-db-s3 -o jsonpath='{.spec.configuration.destinationPath}{" "}{.spec.retentionPolicy}{"\n"}'`
- **THEN** первая команда выводит `barman-cloud.cloudnative-pg.io true
  keycloak-db-s3 keycloak-db` (`serverName` — в параметрах плагина, webhook
  плагина не разрешает его в `ObjectStore.spec.configuration`), вторая —
  пустую строку (`spec.backup` отсутствует), третья — `s3://keycloak-db/ 30d`

#### Scenario: Ежедневный базовый бэкап создаётся
- **WHEN** проходит расписание базового бэкапа (`ScheduledBackup
  keycloak-db-daily`, cron `0 0 0 * * *` — ежедневно в 00:00); проверка
  расписания и бэкапа:
  `kubectl -n keycloak get scheduledbackup keycloak-db-daily -o jsonpath='{.spec.schedule}{" "}{.spec.method}{" "}{.spec.pluginConfiguration.name}{"\n"}'`
  и
  `kubectl -n keycloak get backups -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.method}{" "}{.status.phase}{"\n"}{end}'`
- **THEN** первая команда выводит `0 0 0 * * * plugin
  barman-cloud.cloudnative-pg.io`; вторая содержит хотя бы одну строку
  `keycloak-db-plugin-test plugin completed`, а
  `kubectl -n cnpg-system logs deploy/cnpg-cloudnative-pg --since=10m | grep -iE 'Backup failed|backup.*(error|fail)'`
  — пусто (ошибок бэкапа/архивирования в логах оператора нет; окно 10m
  проверяется после успешного бэкапа — 24ч содержит намеренные негативные тесты)

#### Scenario: WAL архивируются непрерывно
- **WHEN** на primary происходит переключение WAL:
  `PRIMARY="$(kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.status.currentPrimary}')"; kubectl -n keycloak exec "$PRIMARY" -c postgres -- psql -U postgres -d keycloak -tAc "SELECT pg_switch_wal();"`
  и проверяют условие архивирования:
  `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{range .status.conditions[?(@.type=="ContinuousArchiving")]}{.status}{end}'`
- **THEN** `pg_switch_wal()` возвращает LSN (например `11/F4000B00`), условие
  выводит `True`, а
  `mc --config-dir /tmp/mc-minio ls --recursive local/keycloak-db | grep '/wals/'`
  показывает объект `keycloak-db/wals/<timeline>/<segment>` (сегмент
  архивирован в хранилище плагином, а не удалён)

#### Scenario: Ошибка бэкапа наблюдаема
- **WHEN** бэкап завершается ошибкой (например, временно неверный `SECRET_KEY`
  в Secret `keycloak-db-backup`):
  `kubectl -n keycloak get backup keycloak-db-plugin-bad -o jsonpath='{.status.phase}{" "}{.status.error}{"\n"}'`
  и `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{range .status.conditions[?(@.type=="LastBackupSucceeded")]}{.status} {.reason}{end}'`
- **THEN** первый вывод — `failed rpc error: code = Unknown desc = exit status 1`,
  второй — `False LastBackupFailed` (видно через `kubectl` без чтения логов
  вручную); `kubectl -n keycloak get backups` содержит строку с `failed`

### Requirement: Восстановление проверяемо
Резервные копии SHALL быть проверяемыми: документация компонента описывает
процедуру восстановления кластера БД IdP из бэкапа через CNPG-I плагин Barman
Cloud (в том числе сценарий «потеря кворума нод»), а оператор MAY выполнять
тестовое восстановление.

#### Scenario: Оператор проверяет восстановление
- **WHEN** оператор следует процедуре восстановления из `k8s/backup/README.md`
  (манифест в новый кластер `keycloak-db-restore` с
  `externalClusters[].plugin` — `barmanObjectName: keycloak-db-s3`,
  `serverName: keycloak-db`):
  `kubectl apply --dry-run=server -f - < /tmp/keycloak-db-recovery.yaml`, затем
  после восстановления —
  `kubectl -n keycloak get cluster keycloak-db-restore` и
  `kubectl -n keycloak exec keycloak-db-restore-1 -c postgres -- psql -U postgres -d keycloak -tAc 'SELECT count(*) FROM user_entity'`
- **THEN** dry-run выводит `cluster.postgresql.cnpg.io/keycloak-db-restore
  created (server dry run)`; статус кластера — `Cluster in healthy state`;
  запрос возвращает `2` (данные Keycloak доступны после восстановления), а
  discovery после переключения IdP — `200`
# database-backup Specification

## Purpose

Резервное копирование кластера БД IdP (`keycloak-db`, CloudNativePG) в
S3-совместимое хранилище: расписания базовых бэкапов и бар-роллы WAL, контроль
успешности и проверяемость восстановления, чтобы потеря ноды или primary не
приводила к безвозвратной потере данных Keycloak.

## Requirements

### Requirement: Кластер БД IdP имеет настроенный внешний бэкап
Кластер `keycloak-db` SHALL иметь включённое резервное копирование через CNPG-I
плагин Barman Cloud (`barman-cloud.cloudnative-pg.io`) во внешнее
S3-совместимое хранилище с ежедневным (не реже 1 раза в сутки) расписанием
базовых бэкапов и непрерывным архивированием WAL, чтобы восстановление сводилось
к потере не более 24 часов данных; нативный `spec.backup.barmanObjectStore`
SHALL NOT использоваться.

#### Scenario: Бэкапы выполняются через CNPG-I плагин Barman Cloud
- **WHEN** выполняют
  `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.spec.plugins[0].name}{" "}{.spec.plugins[0].isWALArchiver}{" "}{.spec.plugins[0].parameters.barmanObjectName}{" "}{.spec.plugins[0].parameters.serverName}{"\n"}'`,
  `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.spec.backup}{"\n"}'`
  и сравнивают `ObjectStore` со значениями Secret:
  `DP="$(kubectl -n keycloak get secret keycloak-db-backup-s3 -o jsonpath='{.data.DESTINATION_PATH}' | base64 -d)"; EP="$(kubectl -n keycloak get secret keycloak-db-backup-s3 -o jsonpath='{.data.ENDPOINT_URL}' | base64 -d)"; test "$(kubectl -n keycloak get objectstore keycloak-db-s3 -o jsonpath='{.spec.configuration.destinationPath}{" "}{.spec.configuration.endpointURL}{" "}{.spec.configuration.s3AddressingStyle}{" "}{.spec.retentionPolicy}')" = "$DP $EP path 30d" && echo ok`
- **THEN** первая команда выводит `barman-cloud.cloudnative-pg.io true
  keycloak-db-s3 keycloak-db` (`serverName` — в параметрах плагина, webhook
  плагина не разрешает его в `ObjectStore.spec.configuration`), вторая —
  пустую строку (`spec.backup` отсутствует), третья — `ok` (`destinationPath`
  и `endpointURL` в кластере совпадают со значениями Secret, style `path`,
  retention `30d`)

#### Scenario: Ежедневный базовый бэкап создаётся
- **WHEN** проходит расписание базового бэкапа (`ScheduledBackup
  keycloak-db-daily`, cron `0 0 0 * * *` — ежедневно в 00:00); проверка
  расписания и бэкапа:
  `kubectl -n keycloak get scheduledbackup keycloak-db-daily -o jsonpath='{.spec.schedule}{" "}{.spec.method}{" "}{.spec.pluginConfiguration.name}{"\n"}'`
  и
  `kubectl -n keycloak get backups -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.method}{" "}{.status.phase}{"\n"}{end}'`
- **THEN** первая команда выводит `0 0 0 * * * plugin
  barman-cloud.cloudnative-pg.io`; вторая содержит хотя бы одну строку
  `keycloak-db-s3-test plugin completed`, а
  `kubectl -n cnpg-system logs deploy/cnpg-cloudnative-pg --since=10m | grep -iE 'Backup failed|backup.*(error|fail)'`
  — пусто (ошибок бэкапа/архивирования в логах оператора нет; окно 10m
  проверяется после успешного бэкапа — 24ч содержит намеренные негативные тесты)

#### Scenario: WAL архивируются непрерывно
- **WHEN** на primary происходит переключение WAL:
  `PRIMARY="$(kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.status.currentPrimary}')"; kubectl -n keycloak exec "$PRIMARY" -c postgres -- psql -U postgres -d keycloak -tAc "SELECT pg_switch_wal();"`
  и проверяют условие архивирования и объект во внешнем S3 (endpoint/бакет —
  из Secret, не из git):
  `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{range .status.conditions[?(@.type=="ContinuousArchiving")]}{.status}{end}'`
  и
  `EP="$(kubectl -n keycloak get secret keycloak-db-backup-s3 -o jsonpath='{.data.ENDPOINT_URL}' | base64 -d)"; DP="$(kubectl -n keycloak get secret keycloak-db-backup-s3 -o jsonpath='{.data.DESTINATION_PATH}' | base64 -d)"; BUCKET="$(printf '%s' "$DP" | sed -E 's#^s3://([^/]+)/.*#\1#')"; EP_HOST="${EP#https://}"; MC_HOST_clo="https://${ACCESS_KEY_ID}:${ACCESS_SECRET_KEY}@${EP_HOST}" mc ls --recursive clo/"$BUCKET" | grep 'backups/keycloak-db/wals/'`
- **THEN** `pg_switch_wal()` возвращает LSN (например `12/500000A8`), условие
  выводит `True`, а список показывает объект
  `backups/keycloak-db/wals/<timeline>/<segment>.gz` (сегмент архивирован во
  внешнее хранилище плагином, а не удалён)

#### Scenario: Ошибка бэкапа наблюдаема
- **WHEN** бэкап завершается ошибкой (например, временно неверный `ACCESS_SECRET_KEY`
  в Secret `keycloak-db-backup-s3`):
  `kubectl -n keycloak get backup keycloak-db-s3-bad -o jsonpath='{.status.phase}{" "}{.status.error}{"\n"}'`
  и `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{range .status.conditions[?(@.type=="LastBackupSucceeded")]}{.status} {.reason}{end}'`
- **THEN** первый вывод — `failed rpc error: code = Unknown desc = exit status 1`,
  второй — `False LastBackupFailed` (видно через `kubectl` без чтения логов
  вручную); `kubectl -n keycloak get backups` содержит строку с `failed`

### Requirement: Учётные данные object store не хранятся в git
Секретный ключ/пароль доступа к S3-совместимому хранилищу для бэкапов
SHALL храниться только в Kubernetes Secret, созданном вручную оператором;
в репозитории допускаются лишь placeholders и инструкция по созданию секрета.

#### Scenario: Секрет создаётся по инструкции
- **WHEN** оператор выполняет команды создания секретов из документации
  компонентов (`keycloak-db-backup-s3` — `k8s/keycloak/README.md`, «Бэкапы БД IdP»;
  `minio-root` и `keycloak-db-backup` — `k8s/backup/README.md`, «Установка»,
  шаг 3; create-if-missing):
  `kubectl -n backup get secret minio-root -o go-template='{{range $k,$v := .data}}{{$k}} {{end}}'`,
  `kubectl -n keycloak get secret keycloak-db-backup -o go-template='{{range $k,$v := .data}}{{$k}} {{end}}'`
  и `kubectl -n keycloak get secret keycloak-db-backup-s3 -o go-template='{{range $k,$v := .data}}{{$k}} {{end}}'`
- **THEN** первый вывод — `MINIO_ROOT_PASSWORD MINIO_ROOT_USER`, второй —
  `ACCESS_KEY SECRET_KEY`, третий — `ACCESS_KEY_ID ACCESS_SECRET_KEY REGION
  DESTINATION_PATH ENDPOINT_URL` (секреты существуют в нужных namespace,
  повторный запуск их не перезаписывает), а
  `git grep -F -e '<MINIO_ROOT_USER>' -e '<MINIO_ROOT_PASSWORD>' -e '<ACCESS_KEY_ID>' -e '<ACCESS_SECRET_KEY>' -e '<DESTINATION_PATH>' -e '<ENDPOINT_URL>' -- .`
  — пусто (в репозитории нет реальных учётных данных и параметров S3)

### Requirement: Кластер БД IdP остаётся работоспособным при недоступном хранилище
Добавление конфигурации бэкапа и недоступность хранилища SHALL не влиять на
обслуживание записей Keycloak: primary продолжает принимать соединения, а
сбой бэкапов фиксируется как ошибка бэкапа, а не как падение БД.

#### Scenario: Хранилище недоступно
- **WHEN** S3-совместимое хранилище недоступно во время записи Keycloak
  (имитация: неверный `ACCESS_SECRET_KEY` в `keycloak-db-backup-s3`, создан `Backup
  keycloak-db-s3-bad` → `failed`); проверка во время окна отказа:
  `curl -sk -o /dev/null -w '%{http_code}\n' --resolve sso.homelab.lan:443:192.168.88.211 https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration`
  и `kubectl -n keycloak get pods -o custom-columns='NAME:.metadata.name,STATUS:.status.phase,RESTARTS:.status.containerStatuses[0].restartCount'`
- **THEN** `curl` возвращает `200` (IdP отвечает), поды `keycloak-*` и
  `keycloak-db-*` в `STATUS` `Running` с `RESTARTS` `0`, а
  `kubectl -n keycloak get backups` содержит строку `keycloak-db-s3-bad
  failed`, условие `LastBackupSucceeded` — `False` (ошибка архивирования/бэкапа
  отражена в статусе)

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

### Requirement: Параметры внешнего S3 хранятся только в Secret
Параметры внешнего S3-хранилища `destinationPath` и `endpointURL` SHALL
храниться в Kubernetes Secret `keycloak/keycloak-db-backup-s3` (ключи
`DESTINATION_PATH` и `ENDPOINT_URL`); в git SHALL NOT храниться их фактические
значения (допускаются только placeholders и инструкция применения). Манифест
`ObjectStore` SHALL применяться после подстановки значений из Secret
(`k8s/keycloak/apply-db-cluster.sh`).

#### Scenario: Параметры S3 отсутствуют в git
- **WHEN** проверяют отслеживаемые файлы:
  `git grep -n -E 'ENDPOINT_URL|DESTINATION_PATH' -- k8s/keycloak/db-cluster.yaml`
  и сверяют, что в `ObjectStore` стоят placeholders `${DESTINATION_PATH}` и
  `${ENDPOINT_URL}`
- **THEN** в манифесте только placeholders, а `k8s/keycloak/apply-db-cluster.sh`
  читает значения из Secret `keycloak-db-backup-s3` (ключи
  `DESTINATION_PATH`/`ENDPOINT_URL`) и применяет отрендеренный манифест через
  `kubectl apply -f -`

#### Scenario: Секрет содержит параметры S3
- **WHEN** проверяют ключи Secret:
  `kubectl -n keycloak get secret keycloak-db-backup-s3 -o go-template='{{range $k,$v := .data}}{{$k}} {{end}}'`
- **THEN** вывод содержит `ACCESS_KEY_ID ACCESS_SECRET_KEY REGION
  DESTINATION_PATH ENDPOINT_URL` (значения не выводятся)

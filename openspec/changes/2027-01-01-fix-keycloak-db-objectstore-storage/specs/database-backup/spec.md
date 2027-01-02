# database-backup

## Purpose

Резервное копирование кластера БД IdP (`keycloak-db`, CloudNativePG) в
S3-совместимое хранилище: расписания базовых бэкапов и бар-роллы WAL, контроль
успешности и проверяемость восстановления, чтобы потеря ноды или primary не
приводила к безвозвратной потере данных Keycloak.

## ADDED Requirements

### Requirement: Параметры внешнего S3 не затираются синхронизацией Argo CD
Шаблон `ObjectStore keycloak-db-s3` с placeholder'ами
`${DESTINATION_PATH}`/`${ENDPOINT_URL}` SHALL храниться в отдельном файле
`k8s/keycloak/db-objectstore.yaml` и SHALL NOT входить в `directory.include`
Argo CD Application `keycloak` (`apps/keycloak/application.yaml`), чтобы ручной
`argocd app sync keycloak` не мог применить placeholder'ы в живой кластер;
применение ObjectStore — только `k8s/keycloak/apply-db-cluster.sh`.

#### Scenario: Argo CD Application не включает шаблон ObjectStore
- **WHEN** проверяют состав include Application `keycloak` и наличие шаблона:
  `kubectl -n argocd get application keycloak -o jsonpath='{.spec.source.directory.include}{"\n"}'`
  и `ls k8s/keycloak/db-objectstore.yaml`
- **THEN** include содержит `db-cluster.yaml` (и остальные файлы приложения),
  но не содержит `db-objectstore.yaml`; шаблон существует и содержит
  `destinationPath: ${DESTINATION_PATH}`/`endpointURL: ${ENDPOINT_URL}`;
  `kubectl -n keycloak get objectstore keycloak-db-s3 -o jsonpath='{.spec.configuration.destinationPath}{" "}{.spec.configuration.endpointURL}{"\n"}'`
  совпадает с расшифрованными ключами `DESTINATION_PATH`/`ENDPOINT_URL` Secret
  `keycloak-db-backup-s3` (placeholder'ов в живом ObjectStore нет)

#### Scenario: Синхронизация Argo CD не ломает WAL-архивирование
- **WHEN** выполняют ручной синхронизацию без prune
  (`argocd app sync keycloak`) и затем проверяют архивирование:
  `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{range .status.conditions[?(@.type=="ContinuousArchiving")]}{.status}: {.message}{end}'`
  и
  `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}{"\n"}'`
- **THEN** условие `ContinuousArchiving` — `True` (`Continuous archiving is
  working`), `Ready=True`, в логах сайдкара `plugin-barman-cloud` подов
  `keycloak-db-*` нет `Invalid s3 URL address`/`exit status 4`

### Requirement: Хранилище инстансов keycloak-db имеет запас под WAL
PVC инстансов `keycloak-db` SHALL быть размером не менее 5Gi (Cluster
`spec.storage.size: 5Gi`), чтобы PostgreSQL с `wal_keep_size 512MB` и
накопленными при сбое архивирования WAL-сегментами не переполнял том и
`pg_rewind` на бывшем primary завершался.

#### Scenario: PVC и файловая система инстансов — 5Gi
- **WHEN** проверяют размер PVC и использование файловой системы:
  `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.spec.storage.size}{" "}{.status.conditions[?(@.type=="Ready")].status}{"\n"}'`,
  `kubectl -n keycloak get pvc -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.capacity.storage}{"\n"}{end}'`
  и `kubectl -n keycloak exec keycloak-db-1 -c postgres -- df -h /var/lib/postgresql/data`
- **THEN** первая команда выводит `5Gi True`, PVC `keycloak-db-1`/`keycloak-db-2`
  имеют `status.capacity.storage=5Gi`, файловая система — `5.0G` с запасом
  (занято существенно меньше 50%), а `keycloak-db-2` в статусе `Running`
  `2/2` и в `pg_stat_replication` на primary имеет `state=streaming`
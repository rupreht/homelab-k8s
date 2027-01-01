# Proposal

## Why

Нативный `spec.backup.barmanObjectStore` в CNPG 1.31.0 помечен deprecated и
удаляется в CNPG 1.32.0 (предупреждение оператора при применении; зафиксировано
в `docs/versions.md`, запись 2027-01-01). Бэкапы `keycloak-db` сейчас завязаны
на него: после апгрейда оператора до 1.32 они перестанут работать.

В кластере уже работает CNPG-I плагин Barman Cloud
(`barman-cloud.cloudnative-pg.io`): helm-релиз `plugin-barman-cloud` 0.9.0 /
app v0.16.0 в `cnpg-system` установлен 30.12.2026 для `raspisatr-db`
(репозиторий raspisatr), но в IaC-репозитории homelab cluster-wide
инфраструктура плагина не закреплена: пины образов, чарт в закрытом контуре и
values не описаны, а `keycloak-db` (зона homelab) по-прежнему на
deprecated-нативном бэкапе.

## What Changes

- Закрепить CNPG-I плагин Barman Cloud в репозитории homelab:
  `k8s/databases/plugin-barman-cloud/values.yaml`, пины образов контроллера и
  sidecar (тег + дайджест, приватный registry `192.168.88.210:5000`,
  `images/common/images.list`, `docs/versions.md`), чарт
  `plugin-barman-cloud-0.9.0.tgz` в `/opt/offline/charts/` и в офлайн-сборке.
- Перевести бэкапы `keycloak-db` на плагин с сохранением текущего S3-каталога
  и расписания:
  - `ObjectStore keycloak-db-s3` в namespace `keycloak` (бакет `keycloak-db`,
    `serverName: keycloak-db`, `retentionPolicy: "30d"`, креды из Secret
    `keycloak-db-backup`);
  - `Cluster/keycloak-db`: убрать `spec.backup.barmanObjectStore`, добавить
    `spec.plugins` (`barman-cloud.cloudnative-pg.io`, `isWALArchiver: true`,
    `barmanObjectName: keycloak-db-s3`), `primaryUpdateMethod: switchover` для
    роллаута подов с sidecar;
  - `ScheduledBackup keycloak-db-daily`: `method: plugin` +
    `pluginConfiguration.name: barman-cloud.cloudnative-pg.io` (cron
    `0 0 0 * * *` без изменений).
- Обновить документацию: `k8s/databases/README.md` (плагин: установка, пины,
  закрытый контур), `k8s/keycloak/README.md` (бэкапы через плагин),
  `k8s/backup/README.md` (восстановление через `externalClusters[].plugin`),
  `docs/plan.md`, `docs/versions.md`.

## Capabilities

### Modified Capabilities

- `database-backup`: бэкапы и WAL-архив `keycloak-db` выполняются через
  CNPG-I плагин Barman Cloud; поведение (ежедневный базовый бэкап, непрерывный
  WAL, наблюдаемость ошибок, проверяемое восстановление) сохраняется, нативный
  `spec.backup.barmanObjectStore` не используется.

## Impact

- `k8s/databases/plugin-barman-cloud/values.yaml` (новый), `k8s/databases/README.md`;
- `k8s/keycloak/db-cluster.yaml`, `k8s/keycloak/README.md`, `k8s/backup/README.md`;
- `images/common/images.list`, `images/onprem/build.sh`, `images/cloud/scripts/05-assets.sh`;
- `docs/plan.md`, `docs/versions.md`;
- живой кластер: helm-релиз `plugin-barman-cloud` в `cnpg-system` (образы — на
  приватный registry), `Cluster/keycloak-db` (rolling-пересоздание подов с
  sidecar barman-cloud), `ObjectStore`, `ScheduledBackup`; бэкапы в бакете
  `keycloak-db` сохраняются (тот же путь и формат).

## Вне области

- Апгрейд оператора CNPG 1.31.0 → 1.32 и его чарта: на 01.01.2027 CNPG 1.32.0
  ещё не выпущен (последний релиз v1.31.0, чарт `cloudnative-pg` 0.30.0) —
  отдельный change после релиза; здесь только устранение deprecated-конфигурации,
  чтобы апгрейд был безопасен.
- Миграция `raspisatr-db` (`dev-raspisatr`) — уже выполнена в репозитории
  raspisatr 30.12.2026, не трогаем.
- Шифрование бэкапов, смена бакета/ретенции/расписания, отдельный service
  account вместо root-кредов MinIO.
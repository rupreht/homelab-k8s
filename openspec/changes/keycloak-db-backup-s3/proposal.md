# Proposal

## Why

Кластер БД IdP `keycloak-db` (CloudNativePG, 3 инстанса) не имеет резервных копий:
`spec.backup` пуст, объектов `Backup` нет. 17.12.2026 инцидент: две реплики
рассинхронизировались после switchover (timeline 1 / отсталый timeline 2 с
удалёнными WAL), и восстановить их было невозможно — единжным способом остались
удаление PVC и пересоздание реплик с базового бэкапа с primary. Без бэкапов
потеря кворума нод или повреждение primary означают безвозвратную потерю данных
Keycloak (пользователи, группы, клиенты IdP).

## What Changes

- Развёртывание MinIO в кластере как S3-совместимого object storage для бэкапов
  (namespace `backup`, PVC на topolvm-thin, Service в LAN, секрет с учётными
  данными создаётся вручную — в git секретов нет).
- Включение секции `backup` в `Cluster/keycloak-db` (barman-object-store,
  endpoint → MinIO): ежедневный базовый бэкап + бар-роллы WAL
  (архивирование), retention по расписанию.
- Обновление `k8s/keycloak/README.md` / `k8s/keycloak/db-cluster.yaml`: предусловия
  (секрет object store), применение, проверка.
- Пины новых образов (MinIO, mc) в `images/common/images.list` и `docs/versions.md`
  (закрытый контур: образы через приватный registry 192.168.88.210:5000 или
  /opt/offline).

## Capabilities

### New Capabilities
- `database-backup`: резервное копирование кластера БД IdP в S3-совместимое
  хранилище — расписание, бар-роллы WAL, контроль успешности, проверка
  восстановления.

### Modified Capabilities

<!-- нет: существующая спека access/developer-access не затрагивается -->

## Impact

- `k8s/backup/` — новый компонент (MinIO: namespace, PVC, Deployment/StatefulSet,
  Service, README по шаблону .clinerules/IaC.md).
- `k8s/keycloak/db-cluster.yaml` — добавляется `spec.backup` + предусловия.
- `images/common/images.list`, `docs/versions.md` — пины образов MinIO/mc.
- Секрет `keycloak-db-backup` в namespace `keycloak` (создаётся оператором
  вручную, в git не коммитится).
- Затрагивает только ключи шифрования/доступа к бэкапам; live-кластер БД не
  рестартуется (оператор применяет `backup` динамически).
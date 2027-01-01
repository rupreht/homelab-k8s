# Proposal

## Why

Публичный репозиторий `homelab-k8s` содержит в tip `main` (change
`keycloak-db-backup-external-s3`) фактические параметры внешнего S3-хранилища
бэкапов `keycloak-db`: `endpointURL` и `destinationPath` (включая имя бакета и
префикс). Это раскрывает адрес и структуру хранилища резервных копий в
публичном пространстве. При этом CNPG-I `ObjectStore` (плагин Barman Cloud
v0.16.0) не поддерживает `secretKeyRef` для `destinationPath`/`endpointURL` —
это обязательные строковые поля CRD. Требуется убрать фактические значения из
git-файлов и передавать их из Kubernetes Secret при применении, сохранив
текущее поведение бэкапов (внешний S3).

## What Changes

- Secret `keycloak/keycloak-db-backup-s3` дополняется ключами
  `DESTINATION_PATH` и `ENDPOINT_URL` (вместе с существующими
  `ACCESS_KEY_ID`/`ACCESS_SECRET_KEY`/`REGION`); значения в git не хранятся.
- `ObjectStore keycloak-db-s3` в `k8s/keycloak/db-cluster.yaml` переводится на
  placeholder'ы `${DESTINATION_PATH}` и `${ENDPOINT_URL}`; добавлен скрипт
  `k8s/keycloak/apply-db-cluster.sh`, который читает значения из Secret,
  подставляет их в манифест и применяет через `kubectl apply -f -` (идемпотентно,
  без вывода значений).
- Из всех отслеживаемых файлов (манифесты, README, `docs/plan.md`,
  `docs/versions.md`, `openspec/specs/`, архивные change-документы) удаляются
  литеральные значения endpoint и пути назначения; проверки в документации
  сравнивают состояние с ключами Secret.
- Живой кластер: Secret дополняется новыми ключами, `ObjectStore` применяется
  из отрендеренного манифеста; фактические `destinationPath`/`endpointURL` в
  кластере не меняются, бэкапы продолжают идти во внешний S3.

## Capabilities

### Modified Capabilities

- `database-backup`: параметры внешнего S3 (`destinationPath`, `endpointURL`)
  хранятся только в Kubernetes Secret вместе с учётными данными; в git
  допустимы только placeholders и инструкция применения; расписание, ретенция
  и место хранения бэкапов не меняются.

## Impact

- `k8s/keycloak/db-cluster.yaml`, новый `k8s/keycloak/apply-db-cluster.sh`,
  `k8s/keycloak/README.md`;
- `k8s/backup/README.md`, `k8s/databases/README.md`, `docs/plan.md`,
  `docs/versions.md`, `openspec/specs/database-backup/spec.md`, архивные
  документы change `keycloak-db-backup-external-s3`;
- живой кластер: `Secret keycloak/keycloak-db-backup-s3` (добавление ключей
  `DESTINATION_PATH`/`ENDPOINT_URL`), повторное применение `ObjectStore` без
  изменения PodSpec (поды БД не пересоздаются).

## Вне области

- Переписывание публичной git-истории (`main` защищена от force-push),
  удаление данных из уже опубликованных коммитов/PR, перевод репозитория в
  private — отдельное решение оператора.
- Ротация ключей S3, смена бакета/префикса/ретенции/расписания, удаление MinIO
  и перенос старых копий.
- Изменение `s3AddressingStyle`, сжатия `data`/`wal` и состава
  `s3Credentials`.
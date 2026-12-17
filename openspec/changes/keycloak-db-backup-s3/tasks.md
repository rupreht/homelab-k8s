# Tasks

## 1. Пины образов (закрытый контур)

- [ ] 1.1 Выбрать stable-тег MinIO, получить его дайджест на машине с интернетом;
      добавить `quay.io/minio/minio@sha256:...` в `images/common/images.list` и
      пин (образ + дайджест) в `docs/versions.md`. Проверка: `grep minio images/common/images.list docs/versions.md` — тег и дайджест присутствуют, `latest` отсутствует.
- [ ] 1.2 Добавить образ MinIO в `/opt/offline` (путь поставки для нод, как
      другие компоненты). Проверка: tar/образ лежит в /opt/offline, команда
      импорта из документации работает.

## 2. MinIO (k8s/backup/)

- [ ] 2.1 Создать `k8s/backup/minio.yaml`: Namespace `backup`, PVC (10Gi,
      topolvm-thin, RWO), Deployment (1 реплика, imagePullPolicy: IfNotPresent,
      resources под nuc3), Service (ClusterIP + LB-аннотация из пула
      192.168.88.200–240). Проверка: `kubectl apply --dry-run=client -f k8s/backup/minio.yaml` без ошибок; манифест идемпотентен (повторный apply не меняет состояние).
- [ ] 2.2 Применить `k8s/backup/minio.yaml` в кластер. Проверка:
      `kubectl -n backup get pods` — `1/1 Running`; `kubectl -n backup get svc`
      — LB-адрес выдан из пула .200–240.
- [ ] 2.3 Настроить учётные данные MinIO (root-креды или service account для
      бэкапов) и создать секрет `keycloak-db-backup` (ключи ACCESS_KEY/SECRET_KEY)
      в namespace `keycloak` командой из README; в git — только placeholder.
      Проверка: `kubectl -n keycloak get secret keycloak-db-backup` существует;
      `git grep -i secret.key` не находит реальных значений в репозитории.

## 3. Бэкапы кластера keycloak-db

- [ ] 3.1 Добавить `spec.backup` (barmanObjectStore → MinIO endpoint,
      serverName, s3Credentials из секрета, retentionPolicy, schedule "0 0 * * *")
      в `k8s/keycloak/db-cluster.yaml`; обновить предусловия в комментариях
      файла (секрет, зависимость от k8s/backup). Проверка:
      `kubectl apply --dry-run=server -f k8s/keycloak/db-cluster.yaml` без ошибок.
- [ ] 3.2 Применить и убедиться, что кластер не рестартует и бэкап запускается:
      `kubectl apply -f k8s/keycloak/db-cluster.yaml`; создать тестовый
      `Backup` (`kubectl -n keycloak create -f` с schedule/inline) или дождаться
     计划的 бэкапа. Проверка: `kubectl -n keycloak get backups` — объект в
      `phase: completed`; условие `Backup` кластера без ошибок.
- [ ] 3.3 Проверить архивирование WAL: на primary发生 switch WAL (или
      `pg_switch_wal()`), убедиться что сегмент появился в бакете. Проверка:
      `mc ls` (или эквивалент) показывает WAL-объекты в destinationPath.
- [ ] 3.4 Проверить наблюдаемость ошибки: временно указать неверный endpoint /
      удалить доступ к бакету, убедиться что статус бэкапа отражает неуспех
      (phase/condition с ошибкой), затем вернуть конфигурацию. Проверка:
      `kubectl -n keycloak get backups` показывает ошибку, после восстановления
      конфигурации бэкап снова `completed`.

## 4. Документация (Definition of Done)

- [ ] 4.1 Создать `k8s/backup/README.md` по шаблону .clinerules/IaC.md (Файлы,
      Предварительные требования, Установка, Проверка с «Ожидаемо: …», Удаление),
      включая раздел «Восстановление» (процедура восстановления keycloak-db из
      бэкапа) и фиксацию рисков (один том, один кластер, без шифрования).
      Проверка: структура заголовков соответствует шаблону; команды проверки
      копируемы и идемпотентны.
- [ ] 4.2 Обновить `docs/plan.md` (компонент backup/MinIO, адрес LB) и
      `docs/versions.md` (пины MinIO, чарты если используются). Проверка:
      компоненты и пины отражены в обоих файлах.

## Workflow follow-up

- Обновить `openspec/specs/` (синк database-backup) и заархивировать change
  после проверки DoD — по workflow проекта.
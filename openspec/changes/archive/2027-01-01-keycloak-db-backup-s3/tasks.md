# Tasks

## 1. Пины образов (закрытый контур)

- [x] 1.1 Пин MinIO (design D2): официальные образы недоступны (quay.io/minio/minio → 401,
      docker.io/minio/minio → not found), выбран community fork
      `docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z`
      (manifest list `@sha256:b6bfe7239bfc83fb90d31612d9704d86039dd714f7904b3f1ad68f211e602372`).
      Добавить пин в `images/common/images.list` и `docs/versions.md`; скопировать
      образ в приватный registry:
      `crane copy --insecure docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z 192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z`
      (без `--platform`, чтобы сохранить manifest list). Проверка:
      `grep minio images/common/images.list docs/versions.md` — тег и дайджест
      присутствуют, `latest` отсутствует;
      `crane digest --insecure 192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z`
      → `sha256:b6bfe7239bfc83fb90d31612d9704d86039dd714f7904b3f1ad68f211e602372`.
      **Выполнено** (01.01.2027): пин добавлен в `images/common/images.list`
      (секция «MinIO», `docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z@sha256:b6bfe723…`)
      и в `docs/versions.md` (таблица «Пины» + журнал); `crane copy --insecure`
      в `192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z` →
      `crane digest --insecure` = `sha256:b6bfe7239bfc83fb90d31612d9704d86039dd714f7904b3f1ad68f211e602372`
      (совпадает с `crane digest docker.io/pgsty/minio:…`); `latest` отсутствует.
- [x] 1.2 Добавить образ MinIO в `/opt/offline` (путь поставки для нод, как
      другие компоненты): `crane pull --platform linux/amd64
      docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z /tmp/minio.tar`; на все
      три ноды (`192.168.88.11`/`12`/`13`) положить
      `/opt/offline/images/minio-RELEASE.2026-08-04T00-00-00Z.tar` и
      импортировать `sudo ctr -n k8s.io images import ...`. Проверка:
      `ls -l /opt/offline/images/minio-RELEASE.2026-08-04T00-00-00Z.tar` и
      `sudo ctr -n k8s.io images ls -q | grep minio` на каждой ноде — tar на
      месте, образ в containerd; команда импорта описана в `k8s/backup/README.md`.
      **Выполнено** (01.01.2027): `crane pull --platform linux/amd64 …` →
      `/tmp/minio-RELEASE.2026-08-04T00-00-00Z.tar` (54 526 464 Б); на
      `nuc1`/`nuc2`/`nuc3` положен и импортирован
      `/opt/offline/images/minio-RELEASE.2026-08-04T00-00-00Z.tar`; на каждой ноде
      `ctr -n k8s.io images ls -q | grep minio` →
      `docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z`; команда импорта — в
      `k8s/backup/README.md`.

## 2. MinIO (k8s/backup/)

- [x] 2.1 Создать `k8s/backup/minio.yaml`: Namespace `backup`; PVC `minio-data`
      (10Gi, `topolvm-thin`, RWO); Deployment `minio` (1 реплика, `strategy:
      Recreate`, `nodeSelector: kubernetes.io/hostname: nuc2`, образ
      `192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z@sha256:b6bfe7239bfc83fb90d31612d9704d86039dd714f7904b3f1ad68f211e602372`,
      `imagePullPolicy: IfNotPresent`, env `MINIO_ROOT_USER`/`MINIO_ROOT_PASSWORD`
      из Secret `minio-root`, том `/data`, проба `/minio/health/live`, ресурсы
      requests `50m`/`128Mi` limits `250m`/`512Mi` — под `nuc3`); Service
      `minio` (ClusterIP + LB-аннотация `lbipam.cilium.io/ips: "192.168.88.215"`,
      метка `bgp: advertise`, порты 9000/9001). Проверка:
      `kubectl apply --dry-run=client -f k8s/backup/minio.yaml` без ошибок;
      манифест идемпотентен (повторный apply не меняет состояние).
      **Выполнено** (01.01.2027): `k8s/backup/minio.yaml` создан (Namespace
      `backup`, PVC `minio-data` 10Gi `topolvm-thin` RWO, Deployment `minio`
      1 реплика/`Recreate`/`nodeSelector: nuc2`, образ по тегу+дайджесту из
      registry, env из Secret `minio-root`, проба `/minio/health/live`, ресурсы
      `50m`/`128Mi`–`250m`/`512Mi`, Service `minio` LB с аннотацией
      `lbipam.cilium.io/ips: "192.168.88.215"` и меткой `bgp: advertise`, порты
      `9000`/`9001`); `kubectl apply --dry-run=client` — 4 объекта без ошибок;
      повторный `kubectl apply -f k8s/backup/minio.yaml` → все 4 объекта
      `unchanged`.
- [x] 2.2 Применить `k8s/backup/minio.yaml` в кластер. Проверка:
      `kubectl -n backup get pods` — `1/1 Running`; `kubectl -n backup get svc
      minio -o jsonpath='{.status.loadBalancer.ingress[0].ip}'` → `192.168.88.215`;
      `curl -s -o /dev/null -w '%{http_code}' http://192.168.88.215:9000/minio/health/live`
      с рабочей машины → `200`.
      **Выполнено** (01.01.2027): манифест применён; под
      `minio-9859bcd68-nw6s8` — `1/1 Running` на `nuc2` (`restarts=0`), PVC
      `minio-data` `Bound` (10Gi, `topolvm-thin`); `kubectl -n backup get svc
      minio -o jsonpath='{.status.loadBalancer.ingress[0].ip}'` →
      `192.168.88.215`; `curl … http://192.168.88.215:9000/minio/health/live` →
      `200` (с рабочей машины).
- [x] 2.3 Настроить учётные данные MinIO (root-креды) и создать секреты
      `minio-root` (ns `backup`: `MINIO_ROOT_USER`/`MINIO_ROOT_PASSWORD`) и
      `keycloak-db-backup` (ns `keycloak`: `ACCESS_KEY`/`SECRET_KEY` = root-креды
      MinIO) командами из README; создать бакет `keycloak-db` (`mc` с
      `http://192.168.88.215:9000`). В git — только placeholder. Проверка:
      `kubectl -n backup get secret minio-root` и `kubectl -n keycloak get secret
      keycloak-db-backup` существуют; `git grep -i secret.key` не находит
      реальных значений в репозитории; `mc ls local/keycloak-db` — бакет есть.
      **Выполнено** (01.01.2027): root-креды сгенерированы (`openssl rand -hex 16` /
      `-hex 24`) и переданы только через shell-переменные; созданы Secret
      `minio-root` (ns `backup`: `MINIO_ROOT_USER`/`MINIO_ROOT_PASSWORD`) и
      `keycloak-db-backup` (ns `keycloak`: `ACCESS_KEY`/`SECRET_KEY`) командами
      `--dry-run=client -o yaml | kubectl apply -f -`; `kubectl -n backup get
      secret minio-root` → 2 ключа, `kubectl -n keycloak get secret
      keycloak-db-backup` → 2 ключа; бакет `keycloak-db` создан
      `mc --config-dir /tmp/mc-minio mb --ignore-existing local/keycloak-db` →
      `Bucket created successfully`, `mc … ls local` → `keycloak-db/`; `git grep -F`
      по сгенерированным значениям пуст. Факт: `/opt/homebrew/bin/mc` на рабочей
      машине — Midnight Commander, поэтому MinIO Client взят официальным релизом
      `mc RELEASE.2025-08-13T08-35-41Z` (GitHub release, sha256 `a877fd0c…`) во
      `/tmp/mc-minio-bin/` (вне репозитория). В README команды создания секретов
      переведены на create-if-missing: повторный запуск выводит «уже
      существует — не перезаписывается», resourceVersion живых секретов не
      меняется (проверено 01.01.2027, секреты не перегенерированы).

## 3. Бэкапы кластера keycloak-db

- [x] 3.1 Добавить `spec.backup` (barmanObjectStore → MinIO endpoint
      `http://minio.backup.svc.cluster.local:9000`, `destinationPath:
      s3://keycloak-db/`, `serverName: keycloak-db`, `s3Credentials` из секрета
      `keycloak-db-backup`, `retentionPolicy: "30d"`) и расписание базовых
      бэкапов `ScheduledBackup keycloak-db-daily` (`schedule: "0 0 0 * * *"`,
      `method: barmanObjectStore`, `backupOwnerReference: cluster`) в
      `k8s/keycloak/db-cluster.yaml`; обновить предусловия в комментариях
      файла (секрет, бакет, зависимость от `k8s/backup`). Проверка:
      `kubectl apply --dry-run=server -f k8s/keycloak/db-cluster.yaml` без ошибок.
      **Выполнено** (01.01.2027): в CNPG 1.31.0 поле `spec.backup.schedule`
      отсутствует в CRD (`strict decoding error: unknown field
      "spec.backup.schedule"`), поэтому в `spec.backup` оставлены только
      `barmanObjectStore` и `retentionPolicy: "30d"`, а расписание задано CRD
      `ScheduledBackup` `postgresql.cnpg.io/v1` (`keycloak-db-daily`, cron
      `"0 0 0 * * *"` — 6-польный robfig cron с секундами, ежедневно в 00:00)
      отдельным документом в том же `k8s/keycloak/db-cluster.yaml` (решение
      согласовано с супервизором); `kubectl apply --dry-run=server -f
      k8s/keycloak/db-cluster.yaml` → `cluster.postgresql.cnpg.io/keycloak-db
      configured (server dry run)`, `scheduledbackup.postgresql.cnpg.io/keycloak-db-daily
      created (server dry run)` (с warning оператора о deprecation
      `barmanObjectStore` до CNPG 1.32.0). `design.md` D4/D5 актуализированы:
      `spec.backup` — только `barmanObjectStore` + `retentionPolicy`, расписание —
      `ScheduledBackup keycloak-db-daily` (с указанием причины — отсутствие
      `spec.backup.schedule` в CRD CNPG 1.31.0).
- [x] 3.2 Применить и убедиться, что кластер не рестартует и бэкап запускается:
      `kubectl apply -f k8s/keycloak/db-cluster.yaml`; создать тестовый
      `Backup` (`kubectl -n keycloak create -f` с `method: barmanObjectStore`) или
      дождаться планового бэкапа. Проверка: `kubectl -n keycloak get backups` —
      объект в `phase: completed`; условие `Backup` кластера без ошибок; поды
      `keycloak-db-*` не пересоздавались (`restartCount`/`startTime` те же),
      `currentPrimary` не менялся.
      **Выполнено** (01.01.2027): `kubectl apply -f k8s/keycloak/db-cluster.yaml`
      → `cluster keycloak-db configured`, `scheduledbackup keycloak-db-daily created`;
      `kubectl -n keycloak get scheduledbackup` — `keycloak-db-daily` создан
      (`schedule: 0 0 0 * * *`, `status.lastCheckTime: 2027-01-01T01:53:09Z`);
      тестовый `Backup keycloak-db-test-1` (`method: barmanObjectStore`) →
      `phase: completed` (`backupId: 20270101T015332`, `startedAt:
      2027-01-01T01:53:32Z`, `stoppedAt: 2027-01-01T01:53:36Z`); в бакете —
      `keycloak-db/base/20270101T015332/backup.info` (1.4KiB) и `data.tar`
      (40MiB); условие кластера `LastBackupSucceeded=True (Backup was
      successful)`; поды `keycloak-db-1`/`keycloak-db-2` — `restarts=0`,
      `startTime` `2026-12-26T19:41:35Z`/`2026-12-26T18:00:07Z` (те же),
      `currentPrimary=keycloak-db-2` (тот же). Плановый запуск по расписанию
      ещё не наступал (первый — 02.01.2027 00:00 UTC): `kubectl -n cnpg-system
      logs deploy/cnpg-cloudnative-pg | grep 'Next backup schedule'` →
      `next: 2027-01-02T00:00:00Z`; доказано созданием `ScheduledBackup
      keycloak-db-daily` (`schedule: 0 0 0 * * *`,
      `status.lastCheckTime: 2027-01-01T01:53:09Z`) и ручным `Backup
      keycloak-db-test-1` → `completed`. Логи оператора CNPG за период
      проверки (`kubectl -n cnpg-system logs deploy/cnpg-cloudnative-pg
      --since=30m | grep -iE 'error|fail|warn'`) — пусто; в логах пода
      `keycloak-db-1` только ожидаемые `SignatureDoesNotMatch` во время
      теста с испорченным `SECRET_KEY` и `Completed barman-cloud-backup`
      после восстановления.
- [x] 3.3 Проверить архивирование WAL: на primary выполнить
      `SELECT pg_switch_wal();` (`kubectl exec`/`kubectl cnpg psql`), убедиться,
      что сегмент появился в бакете. Проверка: `mc ls --recursive
      local/keycloak-db` (или эквивалент) показывает WAL-объекты в
      destinationPath, в т.ч. новый сегмент.
      **Выполнено** (01.01.2027): на primary `keycloak-db-2`
      `kubectl -n keycloak exec keycloak-db-2 -c postgres -- psql -U postgres -d
      keycloak -tAc "SELECT pg_switch_wal();"` → `11/F0000880`; после переключения
      `mc --config-dir /tmp/mc-minio ls --recursive local/keycloak-db` →
      `keycloak-db/wals/0000000900000011/0000000900000011000000F0` (16MiB) в
      дополнение к basebackup; условие `ContinuousArchiving=True (Continuous
      archiving is working)`.
- [x] 3.4 Проверить наблюдаемость ошибки: временно испортить секрет
      `keycloak-db-backup` (неверный `SECRET_KEY`), создать тестовый `Backup`,
      убедиться, что статус отражает неуспех (`phase: failed`/условие с
      ошибкой), затем восстановить секрет и создать новый `Backup`. Проверка:
      `kubectl -n keycloak get backups` показывает ошибку, после восстановления
      конфигурации бэкап снова `completed`; БД продолжает работать.
      **Выполнено** (01.01.2027): `SECRET_KEY` в `keycloak-db-backup` временно
      заменён неверным (исходные `ACCESS_KEY`/`SECRET_KEY` хранились в
      shell-переменных); `Backup keycloak-db-test-bad` → `phase: failed`,
      `error: exit status 1`, условие кластера `LastBackupSucceeded=False
      (LastBackupFailed: exit status 1)`; секрет восстановлен исходными
      значениями, `Backup keycloak-db-test-2` → `phase: completed`, условие
      `LastBackupSucceeded=True (Backup was successful)`; после проверки поды
      `keycloak-*`, `keycloak-db-*` — `1/1 Running`, `restarts=0`, `startTime`
      не изменились, `currentPrimary=keycloak-db-2`, `SELECT 1` отвечает,
      `pg_stat_replication` — `keycloak-db-1|streaming|quorum`, логи Keycloak за
      10 минут без ошибок соединений с БД. Повтор окна «хранилище недоступно»
      (01.01.2027, 02:05 UTC; временно испорчен `SECRET_KEY`, исходные значения
      сохранены в shell-переменных): во время окна IdP отвечал
      (`curl -sk -o /dev/null -w '%{http_code}' --resolve
      sso.homelab.lan:443:192.168.88.211
      https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration`
      → `200`), поды `keycloak-*`/`keycloak-db-*` `Running`, `restarts=0`,
      `startTime` не изменились, `currentPrimary=keycloak-db-2`, `SELECT 1` →
      `1`; `Backup keycloak-db-test-outage` (создан 02:05:26Z) → `phase:
      failed`, `error: exit status 1`, `LastBackupSucceeded=False
      (LastBackupFailed: exit status 1)`; после восстановления секрета
      `Backup keycloak-db-test-3` (02:05:30Z) → `phase: completed`,
      `LastBackupSucceeded=True (Backup was successful)`. Данные секретов:
      `minio-root` не изменялся (sha256/resourceVersion до/после совпадают),
      данные `keycloak-db-backup` восстановлены побайтово (sha256 до/после
      совпадает).

## 4. Документация (Definition of Done)

- [x] 4.1 Создать `k8s/backup/README.md` по шаблону .clinerules/IaC.md (Файлы,
      Предварительные требования, Установка, Проверка с «Ожидаемо: …», Удаление),
      включая раздел «Восстановление» (процедура восстановления keycloak-db из
      бэкапа, в т.ч. потеря кворума нод), команду импорта tar из
      `/opt/offline/images/`, создание секретов/бакета и фиксацию рисков (один
      том, один кластер, без шифрования, community fork образа). Обновить
      `k8s/keycloak/README.md` (предусловие `keycloak-db-backup`/бакет, секция
      бэкапа, проверка). Проверка: структура заголовков соответствует шаблону;
      команды проверки копируемы и идемпотентны.
      **Выполнено** (01.01.2027): создан `k8s/backup/README.md` (Файлы, Схема,
      Предварительные требования, Установка с порядком шагов, Проверка с
      «Ожидаемо: …» и фактическим выводом 01.01.2027, Восстановление включая
      потерю кворума нод, Ограничения и риски — один том/один кластер/без
      шифрования/community fork, Диагностика, Удаление); описаны импорт tar из
      `/opt/offline/images/` (`ctr -n k8s.io images import`), создание секретов
      с placeholders и бакета через `mc`, `ScheduledBackup`. Манифест
      восстановления проверен `kubectl apply --dry-run=server`. Обновлён
      `k8s/keycloak/README.md`: таблица файлов, предусловия (MinIO/секрет/бакет),
      секция «Бэкапы БД IdP», проверки бэкапов и факт 01.01.2027, ограничения.
      Дополнено по ревью: тестовый `Backup` в README — идемпотентный `apply`
      с фиксированным именем (повторный `apply` → `unchanged`, backup не
      перезапускается); создание секретов `minio-root`/`keycloak-db-backup` —
      create-if-missing (повторный запуск выводит «уже существует — не
      перезаписывается», resourceVersion секретов не меняется; добавлена
      заметка о ротации: `kubectl -n backup rollout restart deploy/minio` +
      обновление `keycloak-db-backup`); проверка WAL в README берёт primary из
      `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.status.currentPrimary}'`
      и делает `exec` в него (проверено: `primary=keycloak-db-2`,
      `pg_switch_wal()` → `11/F3003B48`); `mc` в обоих README — через
      пинованный бинарник `MC=/tmp/mc-minio-bin/mc.darwin-arm64.RELEASE.2025-08-13T08-35-41Z`
      (ссылка на шаг установки в `k8s/backup/README.md`). Раздел восстановления
      переработан: манифест создаёт новый кластер `keycloak-db-restore`
      (не конфликтует с существующим `keycloak-db`; читает старый barman-каталог
      `externalClusters.serverName: keycloak-db`, пишет в новый префикс
      `spec.backup.serverName: keycloak-db-restore`), затем IdP переключается
      на `keycloak-db-restore-rw`. Точный YAML из README проверен
      `kubectl apply --dry-run=server -f - < /tmp/readme-recovery.yaml` (YAML
      извлечён из README) → `cluster.postgresql.cnpg.io/keycloak-db-restore
      created (server dry run)` (с ожидаемым warning о deprecation
      `barmanObjectStore` до CNPG 1.32.0).
- [x] 4.2 Обновить `docs/plan.md` (компонент backup/MinIO, LB-адрес
      `192.168.88.215`, IP-план, «Что развёрнуто») и `docs/versions.md` (пин
      MinIO: версия/тег/дайджест, раздел «Пины» + запись журнала с фактическим
      выводом проверки). Проверка: компоненты и пины отражены в обоих файлах;
      `openspec validate --all --strict` → passed, 0 failed.
      **Выполнено (ревью)**: в таблицу «Пины» `docs/versions.md` добавлена
      строка dev-инструмента `MinIO Client (mc)` — `RELEASE.2025-08-13T08-35-41Z`
      (официальный источник `dl.min.io/client/mc/release`, sha256 бинарника
      `a877fd0c…`); в журнал `2027-01-01` добавлены повторные проверки
      (расписание `next: 2027-01-02T00:00:00Z`, логи оператора пусты, повтор окна
      отказа с IdP `200`, dry-run восстановления, секреты не перегенерированы).
      **Выполнено** (01.01.2027): `docs/plan.md` — абзац в «Текущем состоянии»,
      строка «Бэкапы БД IdP (MinIO)» в «Что развёрнуто», LB-IP `192.168.88.215`
      в IP-плане, `backup/` в структуре репозитория; `docs/versions.md` — пин
      MinIO в таблице «Пины» (`RELEASE.2026-08-04T00-00-00Z`, дайджест
      `sha256:b6bfe723…`) и запись журнала `2027-01-01` с фактическим выводом
      проверок; `openspec validate --all --strict` → passed, 0 failed.

## Workflow follow-up

- Обновить `openspec/specs/` (синк database-backup) и заархивировать change
  после проверки DoD — по workflow проекта. **Выполнено**: `openspec archive
  keycloak-db-backup-s3 --yes` → канон `openspec/specs/database-backup/spec.md`
  создан (+4 требования из дельты), change перенесён в
  `openspec/changes/archive/2027-01-01-keycloak-db-backup-s3/`; повторный
  `openspec validate --all --strict` → `Totals: 24 passed, 0 failed (24 items)`.
# Tasks

## 1. Пины и закрытый контур плагина Barman Cloud

- [x] 1.1 Пины образов плагина (design D1): скопировать в приватный registry
      `crane copy --insecure ghcr.io/cloudnative-pg/plugin-barman-cloud:v0.16.0
      192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud:v0.16.0` и
      `crane copy --insecure ghcr.io/cloudnative-pg/plugin-barman-cloud-sidecar:v0.16.0
      192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud-sidecar:v0.16.0`
      (без `--platform`, manifest list сохраняется); добавить исходные пины
      (тег + дайджест) в `images/common/images.list` и `docs/versions.md`
      (таблица «Пины» + запись журнала). Проверка:
      `crane digest --insecure 192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud:v0.16.0`
      → `sha256:6404a416718bd7aad943c67a25a7bb20d0558b43edfeab0bf167f013ca435882`,
      то же для sidecar → `sha256:c669259e20ed1e11fad821f735c396c19d929985aa05b9544b13ecc8b5a386d0`;
      `grep -i plugin-barman images/common/images.list docs/versions.md` — теги и
      дайджесты есть, `latest` отсутствует.
      **Выполнено**: `crane copy --insecure` обеих образов (manifest list
      сохранён); `crane digest --insecure` в registry →
      `sha256:6404a416718bd7aad943c67a25a7bb20d0558b43edfeab0bf167f013ca435882`
      (контроллер) и
      `sha256:c669259e20ed1e11fad821f735c396c19d929985aa05b9544b13ecc8b5a386d0`
      (sidecar) — совпадают с ghcr.io (`crane digest` 01.01.2027); пины и
      комментарии добавлены в `images/common/images.list` (секция «CNPG-I плагин
      Barman Cloud») и `docs/versions.md` (таблица «Пины» + запись журнала
      01.01.2027); `latest` нет.
- [x] 1.2 Чарт `plugin-barman-cloud-0.9.0.tgz` в закрытом контуре:
      `helm pull cnpg/plugin-barman-cloud --version 0.9.0` (sha256
      `7fb78e89f25c18737e5649ae3c5e840065052f89757d541eaf310a1706ebd7dd`),
      положить в `/opt/offline/charts/` на всех трёх нодах (`chmod 0444`, как
      остальные чарты). Проверка: `ls -l
      /opt/offline/charts/plugin-barman-cloud-0.9.0.tgz` на `192.168.88.11/12/13` и
      `sha256sum` совпадает.
      **Выполнено**: `helm pull cnpg/plugin-barman-cloud --version 0.9.0` → 22154 Б,
      sha256 `7fb78e89f25c18737e5649ae3c5e840065052f89757d541eaf310a1706ebd7dd`;
      URL релиза `plugin-barman-cloud-v0.9.0/plugin-barman-cloud-0.9.0.tgz` —
      HTTP 302 → 200; на `192.168.88.11/12/13` файл
      `/opt/offline/charts/plugin-barman-cloud-0.9.0.tgz` 22154 Б,
      `-r--r--r--` (`0444`, `root:root`), `sha256sum` совпадает на всех трёх.
- [x] 1.3 Офлайн-сборка: в `images/onprem/build.sh` добавить
      `CHART_PLUGIN_BARMAN_CLOUD="https://github.com/cloudnative-pg/charts/releases/download/plugin-barman-cloud-v0.9.0/plugin-barman-cloud-0.9.0.tgz"`
      и скачивание в `ASSETS/charts/`; в `images/cloud/scripts/05-assets.sh` —
      `plugin-barman-cloud-0.9.0.tgz` в `CHARTS` и строку памятки `/opt/offline/README.md`.
      Проверка: `bash -n images/onprem/build.sh images/cloud/scripts/05-assets.sh`
      без ошибок; `rg -n 'plugin-barman-cloud' images/onprem/build.sh images/cloud/scripts/05-assets.sh`
      → обе ссылки/файла присутствуют.
      **Выполнено**: `CHART_PLUGIN_BARMAN_CLOUD` и скачивание в
      `ASSETS/charts/plugin-barman-cloud-0.9.0.tgz` — в `images/onprem/build.sh`
      (плюс `say`), в `images/cloud/scripts/05-assets.sh` —
      `plugin-barman-cloud-0.9.0.tgz` в `CHARTS` и строка памятки; `bash -n`
      без ошибок, `rg -n` находит обе ссылки/файла.

## 2. IaC плагина Barman Cloud (k8s/databases)

- [x] 2.1 Создать `k8s/databases/plugin-barman-cloud/values.yaml` (шапка по
      `.clinerules/IaC.md`: чарт `cnpg/plugin-barman-cloud` 0.9.0 / app v0.16.0,
      команда `helm upgrade --install plugin-barman-cloud cnpg/plugin-barman-cloud
      --namespace cnpg-system --version 0.9.0 -f k8s/databases/plugin-barman-cloud/values.yaml`,
      офлайн-путь `/opt/offline/charts/plugin-barman-cloud-0.9.0.tgz`): образы из
      приватного registry с тегом и дайджестом (`image.registry:
      192.168.88.210:5000`, `image.repository: cloudnative-pg/plugin-barman-cloud`,
      `image.tag: "v0.16.0@sha256:6404a416718bd7aad943c67a25a7bb20d0558b43edfeab0bf167f013ca435882"`,
      `sidecarImage` аналогично с `sha256:c669259e…`), `pullPolicy: IfNotPresent`,
      `replicaCount: 1`; остальное — дефолты чарта. Проверка:
      `helm template plugin-barman-cloud cnpg/plugin-barman-cloud --version 0.9.0
      -n cnpg-system -f k8s/databases/plugin-barman-cloud/values.yaml | rg -n 'image:'`
      → два образа из `192.168.88.210:5000/cloudnative-pg/…` с дайджестами; в
      отрендеренном ConfigMap `SIDECAR_IMAGE` — тот же sidecar-образ; `latest` нет.
      **Выполнено**: создан `k8s/databases/plugin-barman-cloud/values.yaml`
      (`image.registry: 192.168.88.210:5000`, `repository: cloudnative-pg/plugin-barman-cloud`,
      `tag: v0.16.0@sha256:6404a416…`, `pullPolicy: IfNotPresent`;
      `sidecarImage` — `cloudnative-pg/plugin-barman-cloud-sidecar`,
      `tag: v0.16.0@sha256:c669259e…`; `replicaCount: 1`); `helm template … |
      rg -n 'image:|SIDECAR_IMAGE'` → образ контроллера
      `192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud:v0.16.0@sha256:6404a416…`
      и `SIDECAR_IMAGE: 192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud-sidecar:v0.16.0@sha256:c669259e…`,
      плавающих тегов (`latest`) в образах нет. `sidecarImage.pullPolicy` чарт
      0.9.0 не поддерживает (поля в values чарта нет) — не задаётся; sidecar в
      подах БД наследует `imagePullPolicy: IfNotPresent` из Cluster
      (`db-cluster.yaml`), факт по поду `keycloak-db-2`: init-контейнер
      `plugin-barman-cloud` — `imagePullPolicy=IfNotPresent`; в `values.yaml` —
      комментарий с фактом.
- [x] 2.2 Обновить `k8s/databases/README.md`: раздел про CNPG-I плагин Barman
      Cloud — зачем (бэкапы БД IdP через плагин; `barmanObjectStore` deprecated и
      удаляется в CNPG 1.32), пины (чарт 0.9.0 / app v0.16.0, образы с дайджестами),
      установка/обновление командой helm (в закрытом контуре — офлайн-чарт),
      CRD `objectstores.barmancloud.cnpg.io`, Service `barman-cloud:9090`, что
      `plugin-barman-cloud` управляется из homelab IaC (cluster-wide; его также
      использует `dev-raspisatr/raspisatr-db`); проверка. Проверка: структура
      разделов по шаблону `.clinerules/IaC.md`; команды копируемы/идемпотентны.
      **Выполнено**: в `k8s/databases/README.md` — вступление о плагине,
      `plugin-barman-cloud/values.yaml` в «Файлах», предпосылки (пины, cert-manager,
      офлайн-чарт, registry), раздел «CNPG-I плагин Barman Cloud» в «Установке»
      (helm repo + идемпотентный `helm upgrade --install`, офлайн-путь, порядок
      оператор → плагин → ObjectStore/Cluster), проверка (релиз, образы,
      `SIDECAR_IMAGE`, CRD, Service `barman-cloud:9090`, под, `Registered plugin`),
      предупреждение о пересоздании подов всех кластеров при смене sidecar-образа,
      удаление.
- [x] 2.3 Применить релиз плагина с values (образы переезжают с ghcr.io на
      приватный registry; Deployment пересоздаётся `Recreate` — короткий простой
      CNPG-I сервиса). Проверка: `helm -n cnpg-system list` → `plugin-barman-cloud`
      `deployed` (chart `plugin-barman-cloud-0.9.0`, app `v0.16.0`);
      `kubectl -n cnpg-system get deploy plugin-barman-cloud -o
      jsonpath='{.spec.template.spec.containers[0].image}'` →
      `192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud:v0.16.0@sha256:6404a416…`;
      ConfigMap `plugin-barman-cloud-config` → `SIDECAR_IMAGE
      192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud-sidecar:v0.16.0@sha256:c669259e…`;
      под `1/1 Running`; в логах `deploy/cnpg-cloudnative-pg` свежая запись
      `Registered plugin … pluginName: barman-cloud.cloudnative-pg.io`.
      **Выполнено**: `helm upgrade --install plugin-barman-cloud … --version 0.9.0
      -f k8s/databases/plugin-barman-cloud/values.yaml` → ревизия 2 `deployed`;
      `helm -n cnpg-system list` → `plugin-barman-cloud` `plugin-barman-cloud-0.9.0`
      / `v0.16.0`; под `plugin-barman-cloud-846679f6c8-8gjpm` `1/1 Running` на
      `nuc2`; образ контроллера
      `192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud:v0.16.0@sha256:6404a416…`,
      ConfigMap `SIDECAR_IMAGE`
      `192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud-sidecar:v0.16.0@sha256:c669259e…`;
      повторный `helm upgrade` (ревизия 3) под не пересоздавал (`restarts=0`,
      `startTime` тот же). В окне пересоздания контроллера (03:21:39–03:21:51 UTC)
      в логах CNPG — `connection refused` к `10.101.67.137:9090` (короткий
      простой, ретраи), после 03:21:54 ошибок плагина нет; запись
      `Registered plugin … pluginName: barman-cloud.cloudnative-pg.io` в логах
      оператора есть (последние — 31.12.2026: Service `barman-cloud` при
      обновлении релиза не менялся, новых событий регистрации plugin-контроллер
      оператора не генерирует; работоспособность плагина подтверждена в 3.3).
      Побочный эффект смены `SIDECAR_IMAGE`: CNPG пересоздал поды
      `dev-raspisatr/raspisatr-db` (`init-containers: container plugin-barman-cloud
      differs in image`) — роллаут завершился, `Cluster in healthy state`, оба
      пода `2/2 Running`.

## 3. keycloak-db: ObjectStore и переход на plugins

- [x] 3.1 Обновить `k8s/keycloak/db-cluster.yaml` (design D2–D4):
      добавить документ `ObjectStore keycloak-db-s3` (ns `keycloak`;
      `retentionPolicy: "30d"`; configuration: `destinationPath: s3://keycloak-db/`,
      `endpointURL: http://minio.backup.svc.cluster.local:9000`,
      `s3Credentials` из Secret `keycloak-db-backup`
      (`ACCESS_KEY`/`SECRET_KEY`), compression не задаётся —
      без сжатия, как прежние бэкапы; `serverName` в `ObjectStore` НЕ
      задаётся: webhook плагина v0.16.0 запрещает `spec.configuration.serverName`
      и требует параметр `serverName` у Cluster; `instanceSidecarConfiguration.resources`
      requests `10m`/`64Mi`, limits `200m`/`256Mi`); в `Cluster`: удалить блок
      `backup` (нативный `barmanObjectStore`), добавить
      `primaryUpdateMethod: switchover` и
      `plugins: [{name: barman-cloud.cloudnative-pg.io, isWALArchiver: true,
      parameters: {barmanObjectName: keycloak-db-s3, serverName: keycloak-db}}]`; у `ScheduledBackup
      keycloak-db-daily` — `method: plugin`,
      `pluginConfiguration.name: barman-cloud.cloudnative-pg.io`; обновить
      комментарии-предусловия и «почему так». Проверка:
      `kubectl apply --dry-run=server -f k8s/keycloak/db-cluster.yaml` без ошибок.
      **Выполнено**: в `k8s/keycloak/db-cluster.yaml` добавлен `ObjectStore
      keycloak-db-s3` (destinationPath `s3://keycloak-db/`, endpointURL
      `http://minio.backup.svc.cluster.local:9000`, retentionPolicy `30d`,
      s3Credentials из Secret `keycloak-db-backup`, compression не задан,
      `instanceSidecarConfiguration.resources` requests `10m`/`64Mi`, limits
      `200m`/`256Mi`); из `Cluster` удалён `spec.backup`, добавлены
      `primaryUpdateMethod: switchover` и `plugins` (`barman-cloud.cloudnative-pg.io`,
      `isWALArchiver: true`, `parameters: {barmanObjectName: keycloak-db-s3,
      serverName: keycloak-db}`); `ScheduledBackup keycloak-db-daily` —
      `method: plugin`, `pluginConfiguration.name: barman-cloud.cloudnative-pg.io`;
      комментарии обновлены. Коррекция плана по факту: webhook плагина v0.16.0
      отклоняет `spec.configuration.serverName` (`Forbidden: use the 'serverName'
      plugin parameter in the Cluster resource`) — по решению оператора
      `serverName` перенесён в `Cluster.spec.plugins[0].parameters`, спека/design/
      tasks приведены к факту. `kubectl apply --dry-run=server -f
      k8s/keycloak/db-cluster.yaml` → `objectstore.barmancloud.cnpg.io/keycloak-db-s3
      created`, `cluster.postgresql.cnpg.io/keycloak-db configured`,
      `scheduledbackup.postgresql.cnpg.io/keycloak-db-daily configured (server dry run)`.
- [x] 3.2 Применить `kubectl apply -f k8s/keycloak/db-cluster.yaml`; дождаться
      роллаута инстансов (пересоздание подов с init/sidecar `plugin-barman-cloud`;
      `switchover` primary). Проверка:
      `kubectl -n keycloak get objectstore keycloak-db-s3` — есть;
      `kubectl -n keycloak get cluster keycloak-db -o
      jsonpath='{.spec.plugins[0].name}{" "}{.spec.plugins[0].isWALArchiver}{" "}{.spec.plugins[0].parameters.barmanObjectName}{" "}{.spec.plugins[0].parameters.serverName}{"\n"}'`
      → `barman-cloud.cloudnative-pg.io true keycloak-db-s3 keycloak-db`;
      `...jsonpath='{.spec.backup}{"\n"}'` → пусто;
      `kubectl -n keycloak get pods -l cnpg.io/cluster=keycloak-db -o wide` — оба
      `Running`, в контейнерах есть `plugin-barman-cloud` (sidecar/init);
      `kubectl -n keycloak get cluster keycloak-db -o
      jsonpath='{range .status.conditions[*]}{.type}={.status};{end}'` —
      `Ready=True`, `ContinuousArchiving=True`; `currentPrimary` зафиксирован;
      IdP отвечает (`curl -sk -o /dev/null -w '%{http_code}'
      --resolve sso.homelab.lan:443:192.168.88.211
      https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration` → `200`);
      данные целы: `SELECT count(*) FROM user_entity` → `2`.
      **Выполнено**: `kubectl apply -f k8s/keycloak/db-cluster.yaml` →
      `objectstore.barmancloud.cnpg.io/keycloak-db-s3 created`,
      `cluster.postgresql.cnpg.io/keycloak-db configured`,
      `scheduledbackup.postgresql.cnpg.io/keycloak-db-daily configured`.
      Проверки: `kubectl -n keycloak get objectstore keycloak-db-s3` — объект есть;
      `spec.plugins` → `barman-cloud.cloudnative-pg.io true keycloak-db-s3
      keycloak-db` (с параметром `serverName`), `spec.backup` → пусто;
      `ObjectStore` → `s3://keycloak-db/ 30d`; `ScheduledBackup` → `0 0 0 * * *
      plugin barman-cloud.cloudnative-pg.io`. Поды `keycloak-db-1` (nuc2) и
      `keycloak-db-2` (nuc1) — `2/2 Running` (`postgres` + init-сайдкар
      `plugin-barman-cloud`, образ из приватного registry, `restarts=0`).
      Роллаут: реплика `keycloak-db-1` пересоздана первой, primary
      `keycloak-db-2` оператор пересоздал in-place («Primary is missing the
      WAL-archiver sidecar; recreating it in place instead of switching over»,
      ~20 с) — CNPG не делает switchover при добавлении WAL-архиватора; откат
      `primaryUpdateMethod` не потребовался, значение `switchover` в манифесте
      сохранено. `currentPrimary=keycloak-db-2`; условия `Ready=True`,
      `ContinuousArchiving=True`, `LastBackupSucceeded=True`; IdP discovery →
      `200`; `SELECT count(*) FROM user_entity` → `2`.
- [x] 3.3 Проверить бэкапы и WAL через плагин. Создать ручной `Backup`
      `keycloak-db-plugin-test` (`method: plugin`, `pluginConfiguration.name:
      barman-cloud.cloudnative-pg.io`) → `phase: completed`; `pg_switch_wal()` на
      primary → новый WAL-сегмент; проверить бакет `keycloak-db` (`mc` с LAN-IP
      `http://192.168.88.215:9000`): новые base/WAL-объекты появились в том же
      префиксе `keycloak-db/{base,wals}/…`, прежние (до миграции) на месте.
      Проверка: `kubectl -n keycloak get backups` — `keycloak-db-plugin-test
      completed`; условие `LastBackupSucceeded=True`; логи CNPG/плагина без
      ошибок бэкапа; `mc ls --recursive` показывает и старые, и новые объекты.
      **Выполнено**: `Backup keycloak-db-plugin-test` (`method: plugin`,
      `pluginConfiguration.name: barman-cloud.cloudnative-pg.io`) →
      `phase: completed`, `backupId: 20270101T032648`, `error` пуст; в бакете —
      новые `keycloak-db/base/20270101T032648/{backup.info,data.tar}` и WAL
      `keycloak-db/wals/0000000900000012/000000090000001200000003` (архивирован
      плагином); `pg_switch_wal()` на primary `keycloak-db-2` → `12/40030D0`,
      появился `keycloak-db/wals/0000000900000012/000000090000001200000004`;
      прежние объекты (base `20270101T015332`/`015416`/`020534`, WAL
      `0000000900000011/*`, `0000000900000012/…0000-0002`) на месте; условия
      `ContinuousArchiving=True`, `LastBackupSucceeded=True`; логи CNPG
      (`--since=10m | grep -iE 'Backup failed|backup.*(error|fail)'`) и плагина
      без ошибок бэкапа/архива. Негативный/позитивный тест режима плагина
      (01.01.2027, окно `SECRET_KEY` временно испорчен, значения не печатались):
      `Backup keycloak-db-plugin-bad` (`method: plugin`) →
      `phase: failed`, `error: rpc error: code = Unknown desc = exit status 1`
      (jsonpath `.status.phase{" "}.status.error` → `failed rpc error: code =
      Unknown desc = exit status 1`), условие `LastBackupSucceeded` →
      `False LastBackupFailed`; `kubectl -n keycloak get backups` содержит
      строку `keycloak-db-plugin-bad` с `failed`; после восстановления Secret
      побайтово (sha256 `ACCESS_KEY`/`SECRET_KEY` совпадают до/после,
      `resourceVersion` 12258097 → 12321453 → 12321670) `Backup
      keycloak-db-plugin-ok` → `phase: completed`, `method: plugin`, `backupId:
      20270101T033655`, `error` пуст, условие `LastBackupSucceeded` →
      `True LastBackupSucceeded`; `kubectl -n cnpg-system logs
      deploy/cnpg-cloudnative-pg --since=10m | grep -iE 'Backup failed|backup.*(error|fail)'`
      — пусто (rc=1).
- [x] 3.4 Обновить раздел «Восстановление» в `k8s/backup/README.md` на плагин:
      манифест нового кластера `keycloak-db-restore` использует
      `externalClusters[].plugin` (`name: barman-cloud.cloudnative-pg.io`,
      `parameters: {barmanObjectName: keycloak-db-s3, serverName: keycloak-db}`) и
      `bootstrap.recovery.source: keycloak-db-backup`; убрать нативный
      `barmanObjectStore`-манифест. Проверка: YAML из README (без
      markdown-отступа) → `kubectl apply --dry-run=server -f -` выводит
      `cluster.postgresql.cnpg.io/keycloak-db-restore created (server dry run)`.
      **Выполнено**: в `k8s/backup/README.md` раздел «Восстановление» переведён
      на плагин: `externalClusters[].plugin` (`name:
      barman-cloud.cloudnative-pg.io`, `parameters: {barmanObjectName:
      keycloak-db-s3, serverName: keycloak-db}`), `spec.plugins` восстановленного
      кластера (`barmanObjectName: keycloak-db-s3`, `serverName:
      keycloak-db-restore` — новые бэкапы в отдельный префикс),
      `bootstrap.recovery.source: keycloak-db-backup`; нативный
      `barmanObjectStore`-манифест удалён; актуализированы остальные разделы
      README (объект/плагин, тестовый Backup `method: plugin`, факты 01.01.2027).
      YAML из README (сняв markdown-отступ) → `kubectl apply --dry-run=server -f
      -` → `cluster.postgresql.cnpg.io/keycloak-db-restore created (server dry run)`;
      повторно проверено после негативного/позитивного plugin-теста и
      восстановления Secret (01.01.2027) — тот же вывод `cluster… created
      (server dry run)`.

## 4. Документация и доводка

- [x] 4.1 Обновить `k8s/keycloak/README.md`: раздел бэкапов — через CNPG-I
      плагин (`ObjectStore keycloak-db-s3`, `spec.plugins`, `ScheduledBackup`
      method plugin), команды проверки, примечание о миграции и откате
      (`spec.backup` удалён — deprecated, удаляется в CNPG 1.32; restore — через
      плагин), предусловия (плагин в `cnpg-system`, Secret `keycloak-db-backup`).
      Проверка: структура/команды соответствуют шаблону `.clinerules/IaC.md`,
      команды копируемы/идемпотентны, секретов нет.
      **Выполнено**: в `k8s/keycloak/README.md` обновлены «Файлы» (ObjectStore +
      `spec.plugins` + ScheduledBackup method plugin), предпосылки (плагин,
      MinIO, Secret, бакет), установка (helm-релиз плагина + шаги 1–5 бэкапов),
      раздел «Бэкапы БД IdP» (примечание о миграции/откате: поды пересозданы с
      init-сайдкаром, primary пересоздан in-place, откат revert `db-cluster.yaml`
      + apply, формат/каталог бакета общий), «Проверка» (ObjectStore, plugins,
      ScheduledBackup, поды 2/2, условия), факт 01.01.2027, ограничения
      (восстановление через `externalClusters[].plugin`); секретов нет.
- [x] 4.2 Обновить `docs/plan.md` (БД IdP: бэкапы через CNPG-I плагин Barman
      Cloud; плагин в `cnpg-system`) и `docs/versions.md` (пины плагина: чарт
      0.9.0 / app v0.16.0, образы с дайджестами; запись журнала с фактическим
      выводом; пометка, что CNPG 1.32.0 не выпущен, апгрейд — отдельный change).
      Проверка: `openspec validate --all --strict` → passed, 0 failed;
      `git grep -F` по секретам пуст; `rg -n 'plugin-barman' docs/plan.md
      docs/versions.md` — совпадения есть.
      **Выполнено**: `docs/plan.md` — блок 01.01.2027 о переводе `keycloak-db` на
      CNPG-I плагин и обновлённая строка «Бэкапы БД IdP (MinIO + CNPG-I плагин)»;
      `docs/versions.md` — строка таблицы «Пины» (CNPG-I плагин Barman Cloud
      0.9.0, пометка о CNPG 1.31.0/1.32.0 у CloudNativePG), запись журнала
      01.01.2027 с фактическими выводами, дата-блок в шапке; `openspec validate
      --all --strict` → passed, 0 failed; `git grep` по секретам пуст;
      идемпотентность: повторный `kubectl apply` (`unchanged`/`configured`) и
      повторный `helm upgrade` (ревизия 3, поды не пересоздавались); откат:
      возврат `spec.backup`/удаление `spec.plugins` + apply (поды пересоздадутся
      без сайдкара, формат бэкапов общий) — описан в README, на живом кластере
      не выполнялся (чтобы не возвращать deprecated-конфигурацию).

## Workflow follow-up

- Обновить `openspec/specs/` (архивация `database-backup`) и заархивировать
  change после проверки DoD — по workflow проекта; коммит, ветка, PR.
  **Выполнено**: `openspec archive keycloak-db-backup-plugin --yes` → канон
  `openspec/specs/database-backup/spec.md` обновлён (2 MODIFIED требования);
  change перенесён в `openspec/changes/archive/2027-01-01-keycloak-db-backup-plugin/`;
  `openspec validate --all --strict` → `Totals: 22 passed, 0 failed (22 items)`.
# Tasks

## 1. Пины и закрытый контур плагина Barman Cloud

- [ ] 1.1 Пины образов плагина (design D1): скопировать в приватный registry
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
- [ ] 1.2 Чарт `plugin-barman-cloud-0.9.0.tgz` в закрытом контуре:
      `helm pull cnpg/plugin-barman-cloud --version 0.9.0` (sha256
      `7fb78e89f25c18737e5649ae3c5e840065052f89757d541eaf310a1706ebd7dd`),
      положить в `/opt/offline/charts/` на всех трёх нодах (`chmod 0444`, как
      остальные чарты). Проверка: `ls -l
      /opt/offline/charts/plugin-barman-cloud-0.9.0.tgz` на `192.168.88.11/12/13` и
      `sha256sum` совпадает.
- [ ] 1.3 Офлайн-сборка: в `images/onprem/build.sh` добавить
      `CHART_PLUGIN_BARMAN_CLOUD="https://github.com/cloudnative-pg/charts/releases/download/plugin-barman-cloud-v0.9.0/plugin-barman-cloud-0.9.0.tgz"`
      и скачивание в `ASSETS/charts/`; в `images/cloud/scripts/05-assets.sh` —
      `plugin-barman-cloud-0.9.0.tgz` в `CHARTS` и строку памятки `/opt/offline/README.md`.
      Проверка: `bash -n images/onprem/build.sh images/cloud/scripts/05-assets.sh`
      без ошибок; `rg -n 'plugin-barman-cloud' images/onprem/build.sh images/cloud/scripts/05-assets.sh`
      → обе ссылки/файла присутствуют.

## 2. IaC плагина Barman Cloud (k8s/databases)

- [ ] 2.1 Создать `k8s/databases/plugin-barman-cloud/values.yaml` (шапка по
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
- [ ] 2.2 Обновить `k8s/databases/README.md`: раздел про CNPG-I плагин Barman
      Cloud — зачем (бэкапы БД IdP через плагин; `barmanObjectStore` deprecated и
      удаляется в CNPG 1.32), пины (чарт 0.9.0 / app v0.16.0, образы с дайджестами),
      установка/обновление командой helm (в закрытом контуре — офлайн-чарт),
      CRD `objectstores.barmancloud.cnpg.io`, Service `barman-cloud:9090`, что
      `plugin-barman-cloud` управляется из homelab IaC (cluster-wide; его также
      использует `dev-raspisatr/raspisatr-db`); проверка. Проверка: структура
      разделов по шаблону `.clinerules/IaC.md`; команды копируемы/идемпотентны.
- [ ] 2.3 Применить релиз плагина с values (образы переезжают с ghcr.io на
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

## 3. keycloak-db: ObjectStore и переход на plugins

- [ ] 3.1 Обновить `k8s/keycloak/db-cluster.yaml` (design D2–D4):
      добавить документ `ObjectStore keycloak-db-s3` (ns `keycloak`;
      `retentionPolicy: "30d"`; configuration: `destinationPath: s3://keycloak-db/`,
      `endpointURL: http://minio.backup.svc.cluster.local:9000`,
      `serverName: keycloak-db`, `s3Credentials` из Secret `keycloak-db-backup`
      (`ACCESS_KEY`/`SECRET_KEY`), compression не задаётся —
      без сжатия, как прежние бэкапы; `instanceSidecarConfiguration.resources`
      requests `10m`/`64Mi`, limits `200m`/`256Mi`); в `Cluster`: удалить блок
      `backup` (нативный `barmanObjectStore`), добавить
      `primaryUpdateMethod: switchover` и
      `plugins: [{name: barman-cloud.cloudnative-pg.io, isWALArchiver: true,
      parameters: {barmanObjectName: keycloak-db-s3}}]`; у `ScheduledBackup
      keycloak-db-daily` — `method: plugin`,
      `pluginConfiguration.name: barman-cloud.cloudnative-pg.io`; обновить
      комментарии-предусловия и «почему так». Проверка:
      `kubectl apply --dry-run=server -f k8s/keycloak/db-cluster.yaml` без ошибок.
- [ ] 3.2 Применить `kubectl apply -f k8s/keycloak/db-cluster.yaml`; дождаться
      роллаута инстансов (пересоздание подов с init/sidecar `plugin-barman-cloud`;
      `switchover` primary). Проверка:
      `kubectl -n keycloak get objectstore keycloak-db-s3` — есть;
      `kubectl -n keycloak get cluster keycloak-db -o
      jsonpath='{.spec.plugins[0].name}{" "}{.spec.plugins[0].isWALArchiver}{" "}{.spec.plugins[0].parameters.barmanObjectName}{"\n"}'`
      → `barman-cloud.cloudnative-pg.io true keycloak-db-s3`;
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
- [ ] 3.3 Проверить бэкапы и WAL через плагин. Создать ручной `Backup`
      `keycloak-db-plugin-test` (`method: plugin`, `pluginConfiguration.name:
      barman-cloud.cloudnative-pg.io`) → `phase: completed`; `pg_switch_wal()` на
      primary → новый WAL-сегмент; проверить бакет `keycloak-db` (`mc` с LAN-IP
      `http://192.168.88.215:9000`): новые base/WAL-объекты появились в том же
      префиксе `keycloak-db/{base,wals}/…`, прежние (до миграции) на месте.
      Проверка: `kubectl -n keycloak get backups` — `keycloak-db-plugin-test
      completed`; условие `LastBackupSucceeded=True`; логи CNPG/плагина без
      ошибок бэкапа; `mc ls --recursive` показывает и старые, и новые объекты.
- [ ] 3.4 Обновить раздел «Восстановление» в `k8s/backup/README.md` на плагин:
      манифест нового кластера `keycloak-db-restore` использует
      `externalClusters[].plugin` (`name: barman-cloud.cloudnative-pg.io`,
      `parameters: {barmanObjectName: keycloak-db-s3, serverName: keycloak-db}`) и
      `bootstrap.recovery.source: keycloak-db-backup`; убрать нативный
      `barmanObjectStore`-манифест. Проверка: YAML из README (без
      markdown-отступа) → `kubectl apply --dry-run=server -f -` выводит
      `cluster.postgresql.cnpg.io/keycloak-db-restore created (server dry run)`.

## 4. Документация и доводка

- [ ] 4.1 Обновить `k8s/keycloak/README.md`: раздел бэкапов — через CNPG-I
      плагин (`ObjectStore keycloak-db-s3`, `spec.plugins`, `ScheduledBackup`
      method plugin), команды проверки, примечание о миграции и откате
      (`spec.backup` удалён — deprecated, удаляется в CNPG 1.32; restore — через
      плагин), предусловия (плагин в `cnpg-system`, Secret `keycloak-db-backup`).
      Проверка: структура/команды соответствуют шаблону `.clinerules/IaC.md`,
      команды копируемы/идемпотентны, секретов нет.
- [ ] 4.2 Обновить `docs/plan.md` (БД IdP: бэкапы через CNPG-I плагин Barman
      Cloud; плагин в `cnpg-system`) и `docs/versions.md` (пины плагина: чарт
      0.9.0 / app v0.16.0, образы с дайджестами; запись журнала с фактическим
      выводом; пометка, что CNPG 1.32.0 не выпущен, апгрейд — отдельный change).
      Проверка: `openspec validate --all --strict` → passed, 0 failed;
      `git grep -F` по секретам пуст; `rg -n 'plugin-barman' docs/plan.md
      docs/versions.md` — совпадения есть.

## Workflow follow-up

- Обновить `openspec/specs/` (архивация `database-backup`) и заархивировать
  change после проверки DoD — по workflow проекта; коммит, ветка, PR.
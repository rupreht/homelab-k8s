# Design

## Context

Сверено 01.01.2027:

- CNPG оператор `1.31.0` (чарт `cnpg/cloudnative-pg` 0.30.0) в `cnpg-system`;
  `Cluster keycloak-db` (2 инстанса на `nuc1`/`nuc2`, синхронная репликация
  `number: 1`, `primaryUpdateMethod: restart` по умолчанию) использует нативный
  `spec.backup.barmanObjectStore` (MinIO `http://minio.backup.svc.cluster.local:9000`,
  `destinationPath: s3://keycloak-db/`, `serverName: keycloak-db`,
  `retentionPolicy: 30d`) + `ScheduledBackup keycloak-db-daily` (`0 0 0 * * *`,
  `method: barmanObjectStore`). В бакете `keycloak-db` лежат basebackup и WAL,
  записанные без сжатия (`data.tar`, WAL-сегменты без `.gz`) по пути
  `keycloak-db/{base,wals}/…`.
- CNPG 1.31.0 при применении `spec.backup.barmanObjectStore` предупреждает о
  deprecation: нативная поддержка удаляется в CNPG 1.32.0. На 01.01.2027
  CNPG 1.32.0 ещё не выпущен (последний релиз v1.31.0, чарт 0.30.0).
- В `cnpg-system` уже установлен CNPG-I плагин Barman Cloud (helm-релиз
  `plugin-barman-cloud` 0.9.0 / app v0.16.0, установлен 30.12.2026 для
  `dev-raspisatr/raspisatr-db` из репозитория raspisatr): CRD
  `objectstores.barmancloud.cnpg.io`, Service `barman-cloud:9090`,
  Deployment `plugin-barman-cloud` (образ `ghcr.io/.../plugin-barman-cloud:v0.16.0`),
  ConfigMap `plugin-barman-cloud-config` (`SIDECAR_IMAGE
  ghcr.io/.../plugin-barman-cloud-sidecar:v0.16.0`), self-signed
  Certificate/Issuer (cert-manager) для mTLS CNPG-I. В homelab IaC этот
  cluster-wide плагин не описан: образы не скопированы в приватный registry,
  чарта нет в `/opt/offline`, пинов нет в `images.list`/`docs/versions.md`.
- Закрытый контур: containerd на нодах имеет `hosts.toml` для
  `192.168.88.210:5000` и `quay.io`; образы `ghcr.io` тянутся только из
  приватного registry; чарты — из `/opt/offline/charts/` (и в офлайн-сборке
  `images/onprem/build.sh` / `images/cloud/scripts/05-assets.sh`).
- Ограничения: nuc3 — 4 CPU / ~3.9 GiB; TopoLVM без репликации; etcd-кворум
  2/3; секреты не в git; пины только явные.

## Goals / Non-Goals

**Goals:**
- Убрать deprecated `spec.backup.barmanObjectStore` у `keycloak-db`: бэкапы и
  WAL-архив через CNPG-I плагин Barman Cloud, тот же бакет/путь/расписание/ретенция.
- Закрепить плагин Barman Cloud как инфраструктуру homelab в закрытом контуре
  (чарт, values, пины образов, `/opt/offline`, офлайн-сборка).
- Сохранить непрерывность: существующие бэкапы в бакете остаются пригодными для
  восстановления, новые пишутся в тот же каталог.
- Документировать установку плагина и процедуру восстановления через плагин.

**Non-Goals:**
- Апгрейд CNPG оператора до 1.32 (не выпущен на 01.01.2027) — отдельный change
  после релиза; этот change лишь совместим с ним.
- Изменение бакета/ретенции/расписания, шифрование бэкапов, отдельный service
  account MinIO.
- Миграция `raspisatr-db` (сделана в raspisatr 30.12.2026).

## Decisions

### 1. Плагин Barman Cloud в закрытом контуре (k8s/databases/plugin-barman-cloud)

Плагин уже работает в кластере (релиз 0.9.0 / v0.16.0), поэтому change
закрепляет его в IaC homelab и переводит образы на приватный registry:

- Чарт `cnpg/plugin-barman-cloud` **0.9.0** (appVersion **v0.16.0**), namespace
  `cnpg-system` (`--create-namespace` не нужен — namespace уже есть),
  `k8s/databases/plugin-barman-cloud/values.yaml`, офлайн
  `/opt/offline/charts/plugin-barman-cloud-0.9.0.tgz`
  (sha256 `7fb78e89f25c18737e5649ae3c5e840065052f89757d541eaf310a1706ebd7dd`).
- Образы (manifest list digest, `crane digest` 01.01.2027):
  - `ghcr.io/cloudnative-pg/plugin-barman-cloud:v0.16.0@sha256:6404a416718bd7aad943c67a25a7bb20d0558b43edfeab0bf167f013ca435882`
  - `ghcr.io/cloudnative-pg/plugin-barman-cloud-sidecar:v0.16.0@sha256:c669259e20ed1e11fad821f735c396c19d929985aa05b9544b13ecc8b5a386d0`

  Копии в приватном registry:
  `192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud:v0.16.0` и
  `192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud-sidecar:v0.16.0`;
  в `images/common/images.list` — исходные ghcr-пины (как у остальных
  компонентов), в `values.yaml` — `registry: 192.168.88.210:5000`,
  `repository: cloudnative-pg/…`, `tag: "v0.16.0@sha256:…"` (как у grafana-operator),
  `pullPolicy: IfNotPresent`.
- Установка/обновление (идемпотентно):

  ```bash
  helm upgrade --install plugin-barman-cloud cnpg/plugin-barman-cloud \
    --namespace cnpg-system --version 0.9.0 \
    -f k8s/databases/plugin-barman-cloud/values.yaml
  ```

  В закрытом контуре — `/opt/offline/charts/plugin-barman-cloud-0.9.0.tgz`;
  чарт добавляется в `images/onprem/build.sh` (`CHART_PLUGIN_BARMAN_CLOUD`) и
  `images/cloud/scripts/05-assets.sh` (`CHARTS` + памятка `/opt/offline/README.md`).
- Остальные значения чарта — дефолты: `replicaCount: 1`, `crds.create: true`
  (CRD `objectstores.barmancloud.cnpg.io`), Service `barman-cloud:9090`,
  self-signed сертификаты CNPG-I (cert-manager установлен), ConfigMap
  `plugin-barman-cloud-config` с `SIDECAR_IMAGE` (берётся из `sidecarImage`).
- Ресурсы контроллера/сайдкара: контроллер — дефолт чарта (1 реплика,
  достаточно для homelab); sidecar в подах БД — `ObjectStore.spec.instanceSidecarConfiguration.resources`
  (requests `cpu 10m`/`memory 64Mi`, limits `cpu 200m`/`memory 256Mi`), чтобы
  укладываться в ёмкость `nuc1`/`nuc2`.

### 2. ObjectStore `keycloak-db-s3` (namespace keycloak)

Отдельный документ `ObjectStore` (`barmancloud.cnpg.io/v1`) в
`k8s/keycloak/db-cluster.yaml` (перед `Cluster`, порядок применения: ObjectStore
→ Cluster/ScheduledBackup):

```yaml
apiVersion: barmancloud.cnpg.io/v1
kind: ObjectStore
metadata:
  name: keycloak-db-s3
  namespace: keycloak
spec:
  retentionPolicy: "30d"
  configuration:
    destinationPath: s3://keycloak-db/
    endpointURL: http://minio.backup.svc.cluster.local:9000
    s3Credentials:
      accessKeyId:
        name: keycloak-db-backup
        key: ACCESS_KEY
      secretAccessKey:
        name: keycloak-db-backup
        key: SECRET_KEY
  instanceSidecarConfiguration:
    resources:
      requests:
        cpu: 10m
        memory: 64Mi
      limits:
        cpu: 200m
        memory: 256Mi
```

- `serverName: keycloak-db` задан явно — но в `Cluster.spec.plugins[0].parameters`
  (D3), а не в `ObjectStore.spec.configuration`: webhook плагина v0.16.0
  отклоняет `spec.configuration.serverName` с ошибкой «use the 'serverName'
  plugin parameter in the Cluster resource» (факт применения 01.01.2027, план
  скорректирован в ходе apply). Совпадает с прежним нативным
  `spec.backup.barmanObjectStore.serverName` — путь в бакете
  `keycloak-db/{base,wals}/…` не меняется, существующие бэкапы остаются в том
  же каталоге.
- `data.compression` / `wal.compression` **не задаются** (пусто = без сжатия —
  дефолт CRD): прежние бэкапы писаны без сжатия (`data.tar`, WAL без `.gz`);
  сохранение формата даёт единый непрерывный каталог barman для старых и новых
  копий.
- Креды — существующий Secret `keycloak-db-backup` (`ACCESS_KEY`/`SECRET_KEY`);
  в git только имена ключей (как было).

### 3. `Cluster/keycloak-db`: `spec.plugins` вместо `spec.backup`, роллаут через switchover

- Из `spec` удаляется блок `backup` (нативный `barmanObjectStore` несовместим с
  `isWALArchiver: true`: CRD запрещает одновременно `plugins.isWALArchiver` и
  `spec.backup.barmanObjectStore`; retentionPolicy переехал в ObjectStore).
- Добавляется:

  ```yaml
  primaryUpdateMethod: switchover
  plugins:
    - name: barman-cloud.cloudnative-pg.io
      isWALArchiver: true
      parameters:
        barmanObjectName: keycloak-db-s3
        serverName: keycloak-db
  ```

- `serverName: keycloak-db` в параметрах плагина — требование webhook плагина
  v0.16.0 (в `ObjectStore.spec.configuration` поле запрещено); задан явно,
  чтобы путь в бакете не зависел от дефолта «имя кластера».

- Добавление плагина меняет PodSpec инстансов (init-контейнер/sidecar
  `plugin-barman-cloud`), поэтому CNPG пересоздаёт поды инстансов
  (`Recreating instance pod … init-containers: container plugin-barman-cloud has
  been added`). `primaryUpdateMethod: switchover` (как у `raspisatr-db`,
  change raspisatr `82a0df88`/`c5045f72`) даёт короткое окно записи: реплика
  пересоздаётся первой, затем оператор переключает primary на обновлённую
  реплику (вместо in-place restart ~40 с без ready-эндпоинтов). Ограничение
  CNPG (нельзя одновременно менять `imageName` и `postgresql.parameters` при
  switchover) здесь не нарушено: образ и параметры не меняются. Если оператор
  отклонит `switchover` — допустимый откат на дефолтный `restart` (задокументировать).
- Оба инстанса на разных нодах (`nuc1`/`nuc2`), etcd не затрагивается;
  синхронная репликация `number: 1` сохраняется.

### 4. `ScheduledBackup keycloak-db-daily`: method plugin

- `method: plugin`, `pluginConfiguration.name: barman-cloud.cloudnative-pg.io`,
  `schedule: "0 0 0 * * *"` (без изменений), `backupOwnerReference: cluster`.
  Ручные `Backup` (в т.ч. тестовые из README) — `method: plugin` +
  `pluginConfiguration`.

### 5. Совместимость с существующими бэкапами и с CNPG 1.32

- Плагин и нативный `barmanObjectStore` используют один и тот же barman-cloud
  формат и каталог (`destinationPath` + `serverName`): после переключения плагин
  продолжает писать в `keycloak-db/{base,wals}/…`, прежние base/WAL остаются
  ресторабельными.
- На 01.01.2027 CNPG 1.32.0 не выпущен (v1.31.0 — последний релиз, chart 0.30.0).
  После этого change апгрейд оператора до 1.32 (когда выйдет) — отдельный
  change: `helm upgrade` чарта, обновление CRD/образа, проверка, что плагин
  совместим с 1.32.
- Откат: revert `k8s/keycloak/db-cluster.yaml` (вернуть `spec.backup` +
  `retentionPolicy`/`barmanObjectStore`, убрать `plugins`/`primaryUpdateMethod`)
  и `kubectl apply` — поды пересоздадутся без sidecar; данные в бакете остаются
  (формат общий, плагин-бэкапы читаются нативным barman). Плагин-чарт оставляем
  установленным (cluster-wide для `raspisatr-db`).

## Risks / Trade-offs

- [Роллаут инстансов БД: пересоздание подов с sidecar → возможное короткое окно
  недоступности записи/ready-эндпоинтов] → `primaryUpdateMethod: switchover`
  (окно секунды), проверка доступности IdP и целостности данных
  (`SELECT count(*) FROM user_entity`), наблюдение состояния подов/условий;
  при отклонении оператором — fallback на `restart` с фиксацией окна.
- [Плагин-контроллер в одном экземпляре, в момент обновления образов (ghcr →
  приватный registry) Deployment пересоздаётся] → короткий простой CNPG-I
  сервиса; WAL-архив ретраится CNPG, бэкапы ручные выполняем после проверки
  готовности плагина (`Registered plugin` в логах CNPG).
- [Несовпадение формата/сжатия с существующими бэкапами] → compression не
  задаётся (без сжатия, как писались прежние копии), `serverName`/`destinationPath`
  не меняются; проверка: старые объекты в бакете на месте, новый Backup
  `completed`, WAL появляется.
- [CNPG 1.32 не выпущен] → апгрейд отдельным change; нативный `barmanObjectStore`
  больше не используется, т.е. к 1.32 участок уже готов.
- [Добавление sidecar увеличивает ресурсы подов БД на `nuc1`/`nuc2`] → внутри
  уже выделенных limits БД? Sidecar — отдельный контейнер с собственными
  requests/limits (10m/64Mi … 200m/256Mi) из ObjectStore
  `instanceSidecarConfiguration`; запас `nuc1`/`nuc2` есть (проверить
  `kubectl top nodes`).
- [Секреты] → `keycloak-db-backup` уже существует; в манифестах только имена
  ключей.

## Migration Plan

Порядок применения:
1. Пины и закрытый контур плагина: образы контроллера и sidecar → приватный
   registry `192.168.88.210:5000`, `images/common/images.list`, `docs/versions.md`;
   чарт `plugin-barman-cloud-0.9.0.tgz` → `/opt/offline/charts/` на нодах и в
   офлайн-сборке (`images/onprem/build.sh`, `images/cloud/scripts/05-assets.sh`).
2. `k8s/databases/plugin-barman-cloud/values.yaml` + `k8s/databases/README.md`;
   `helm upgrade --install plugin-barman-cloud … --version 0.9.0 -f values.yaml`
   (образы с приватного registry, под пересоздаётся, CNPG регистрирует плагин).
3. `k8s/keycloak/db-cluster.yaml`: `ObjectStore keycloak-db-s3`; в `Cluster` —
   убрать `spec.backup`, добавить `primaryUpdateMethod: switchover` и
   `plugins`; `ScheduledBackup` — `method: plugin`.
   `kubectl apply --dry-run=server` → `kubectl apply -f k8s/keycloak/db-cluster.yaml`.
4. Дождаться роллаута инстансов (поды с sidecar), проверить `Ready=True`,
   `ContinuousArchiving=True`, `currentPrimary`, доступность IdP, данные целы.
5. Проверки: ручной `Backup` (`method: plugin`) → `completed`; новые объекты в
   бакете; `pg_switch_wal()` → новый WAL-объект; старые бэкапы в бакете;
   `ScheduledBackup` method plugin; dry-run манифеста восстановления с
   `externalClusters[].plugin`.
6. Документация: `k8s/keycloak/README.md`, `k8s/backup/README.md`,
   `k8s/databases/README.md`, `docs/plan.md`, `docs/versions.md`; validate;
   архивация change; PR.

Откат: revert `k8s/keycloak/db-cluster.yaml` + `kubectl apply` (см. D5). Образы
плагина и чарт остаются — плагин нужен `raspisatr-db`.

## Open Questions

- Нет: апгрейд CNPG 1.32 — отдельным change после релиза.
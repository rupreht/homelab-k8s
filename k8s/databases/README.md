# CloudNativePG — оператор БД для IdP лаборатории

Оператор БД кластера IdP (`openspec/changes/oidc-dev-namespaces`, решение 2 в
`design.md`): декларативный `Cluster` из трёх инстансов PostgreSQL с
анти-аффинити по нодам и автоматическим выбором primary. Сам кластер БД IdP
описан в [`../keycloak/db-cluster.yaml`](../keycloak/db-cluster.yaml).

Бэкапы БД IdP (и `dev-raspisatr/raspisatr-db`) выполняет CNPG-I плагин
Barman Cloud `barman-cloud.cloudnative-pg.io` (чарт `cnpg/plugin-barman-cloud`
0.9.0 / app v0.16.0, namespace `cnpg-system`, cluster-wide): нативный
`spec.backup.barmanObjectStore` в CNPG 1.31.0 deprecated и удаляется в CNPG
1.32.0, поэтому кластеры используют `spec.plugins` + CRD `ObjectStore`
(`objectstores.barmancloud.cnpg.io`).

## Файлы

| Файл | Назначение |
| --- | --- |
| `cnpg/values.yaml` | values Helm-чарта оператора: образ 1.31.0, 1 реплика, requests/limits под `nuc3` |
| `plugin-barman-cloud/values.yaml` | values CNPG-I плагина Barman Cloud: образы контроллера и sidecar из приватного registry `192.168.88.210:5000` (тег + дайджест), 1 реплика, остальное — дефолты чарта |
| `README.md` | этот документ |

## Предварительные требования

1. Кластер поднят, 3 ноды `Ready` (см. [`../../docs/plan.md`](../../docs/plan.md)).
2. Образы оператора и PostgreSQL добавлены в `images/common/images.list`
   (шаг 1.2), чарт `cloudnative-pg` — в офлайн-набор (`/opt/offline/charts`).
3. Пины из [`../../docs/versions.md`](../../docs/versions.md):
   чарт `cnpg/cloudnative-pg` **0.30.0** (app **1.31.0**), образ
   `ghcr.io/cloudnative-pg/cloudnative-pg:1.31.0`; для плагина — чарт
   `cnpg/plugin-barman-cloud` **0.9.0** (app **v0.16.0**), образы
   `ghcr.io/cloudnative-pg/plugin-barman-cloud:v0.16.0` и
   `...-sidecar:v0.16.0` (копии в `192.168.88.210:5000/cloudnative-pg/`,
   дайджесты — в `images/common/images.list`).
4. Для плагина Barman Cloud: cert-manager установлен (self-signed
   `Issuer`/`Certificate` для mTLS CNPG-I создаёт чарт), чарт
   `plugin-barman-cloud-0.9.0.tgz` — в офлайн-наборе (`/opt/offline/charts`),
   образы контроллера/sidecar — в приватном registry.

## Установка

Чарт: `cnpg/cloudnative-pg` **0.30.0** (app **1.31.0**) — пины в
[`../../docs/versions.md`](../../docs/versions.md).

```bash
# репозиторий чарта (есть интернет / сборщик)
helm repo add cnpg https://cloudnative-pg.github.io/charts
helm repo update

# установка/обновление (идемпотентно); на нодах в закрытом контуре
# вместо cnpg/cloudnative-pg — /opt/offline/charts/cloudnative-pg-0.30.0.tgz
helm upgrade --install cnpg cnpg/cloudnative-pg \
  --namespace cnpg-system --create-namespace \
  --version 0.30.0 -f k8s/databases/cnpg/values.yaml
```

### CNPG-I плагин Barman Cloud

Чарт: `cnpg/plugin-barman-cloud` **0.9.0** (app **v0.16.0**) — пины в
[`../../docs/versions.md`](../../docs/versions.md). Плагин ставится
cluster-wide в `cnpg-system` (там же, где оператор CNPG) и обслуживает
`ObjectStore`'ы всех namespace: `keycloak/keycloak-db-s3` для БД IdP и
`dev-raspisatr/raspisatr-db` (репозиторий raspisatr). Namespace `cnpg-system`
уже создан оператором.

```bash
# репозиторий чарта (есть интернет / сборщик)
helm repo add cnpg https://cloudnative-pg.github.io/charts
helm repo update

# установка/обновление (идемпотентно); на нодах в закрытом контуре
# вместо cnpg/plugin-barman-cloud — /opt/offline/charts/plugin-barman-cloud-0.9.0.tgz
helm upgrade --install plugin-barman-cloud cnpg/plugin-barman-cloud \
  --namespace cnpg-system --version 0.9.0 \
  -f k8s/databases/plugin-barman-cloud/values.yaml
```

Образы контроллера и sidecar — из приватного registry
`192.168.88.210:5000/cloudnative-pg/` с тегом и дайджестом
(`values.yaml`). Стратегия Deployment — `Recreate` (дефолт чарта): при
обновлении контроллер пересоздаётся с коротким простоем CNPG-I сервиса
(бэкапы/WAL-архив ретраятся).

Порядок: оператор CNPG → плагин Barman Cloud → `../keycloak/apply-db-cluster.sh`
(`ObjectStore` [`../keycloak/db-objectstore.yaml`](../keycloak/db-objectstore.yaml)
с placeholder'ами, значения — из Secret `keycloak-db-backup-s3`; +
[`../keycloak/db-cluster.yaml`](../keycloak/db-cluster.yaml): `Cluster keycloak-db`
с `spec.plugins` и `ScheduledBackup`). ObjectStore вне include Argo CD Application
`keycloak` — change `fix-keycloak-db-objectstore-storage` → IdP
(`../keycloak/README.md`).

## Проверка

```bash
kubectl -n cnpg-system get pods
kubectl -n cnpg-system get deploy cnpg-cloudnative-pg \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
kubectl get crd clusters.postgresql.cnpg.io
```

Ожидаемо: под оператора `1/1 Running` (имя — `cnpg-cloudnative-pg-<hash>`,
не `cnpg-controller-manager`: так называется Deployment в чарте 0.30.0);
образ `ghcr.io/cloudnative-pg/cloudnative-pg:1.31.0`; CRD `clusters.postgresql.cnpg.io`
есть.

Факт 15.12.2026: `cnpg-cloudnative-pg-5588c76dc9-j5n52 1/1 Running 0`,
образ `ghcr.io/cloudnative-pg/cloudnative-pg:1.31.0`.

Проверка плагина Barman Cloud:

```bash
helm -n cnpg-system list
kubectl -n cnpg-system get deploy plugin-barman-cloud \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
kubectl -n cnpg-system get cm plugin-barman-cloud-config \
  -o jsonpath='{.data.SIDECAR_IMAGE}{"\n"}'
kubectl get crd objectstores.barmancloud.cnpg.io
kubectl -n cnpg-system get svc barman-cloud
kubectl -n cnpg-system get pods -l app.kubernetes.io/name=plugin-barman-cloud
kubectl -n cnpg-system logs deploy/cnpg-cloudnative-pg --since=10m | grep 'Registered plugin'
```

Ожидаемо: релиз `plugin-barman-cloud` `deployed` (chart
`plugin-barman-cloud-0.9.0`, app `v0.16.0`); образ контроллера
`192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud:v0.16.0@sha256:6404a416…`;
`SIDECAR_IMAGE` — `192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud-sidecar:v0.16.0@sha256:c669259e…`;
CRD `objectstores.barmancloud.cnpg.io` есть; Service `barman-cloud` порт
`9090`; под `1/1 Running`; в логах оператора CNPG — `Registered plugin …
pluginName: barman-cloud.cloudnative-pg.io`.

Факт 01.01.2027: см. журнал `docs/versions.md` (запись `keycloak-db-backup-plugin`).

## Удаление

```bash
helm uninstall plugin-barman-cloud -n cnpg-system   # плагин cluster-wide: нужен raspisatr-db
helm uninstall cnpg -n cnpg-system
```

CRD оператора и плагина удаляются вручную (`kubectl delete crd
clusters.postgresql.cnpg.io objectstores.barmancloud.cnpg.io`). Перед
удалением оператора/плагина удалите кластер БД IdP
(`kubectl delete -f ../keycloak/db-cluster.yaml -f ../keycloak/db-objectstore.yaml`,
но помните: ObjectStore в git с placeholder'ами — сначала подставить значения
скриптом или удалить ObjectStore точечно), иначе PVC, ObjectStore и
данные останутся; старые копии в MinIO остаются, новые бэкапы
`keycloak-db` — во внешнем S3 (endpoint/бакет/префикс — из Secret
`keycloak/keycloak-db-backup-s3`, ключи `ENDPOINT_URL`/`DESTINATION_PATH`;
change `keycloak-db-backup-external-s3`).

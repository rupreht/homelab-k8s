# CloudNativePG — оператор БД для IdP лаборатории

Оператор БД кластера IdP (`openspec/changes/oidc-dev-namespaces`, решение 2 в
`design.md`): декларативный `Cluster` из трёх инстансов PostgreSQL с
анти-аффинити по нодам и автоматическим выбором primary. Сам кластер БД IdP
описан в [`../keycloak/db-cluster.yaml`](../keycloak/db-cluster.yaml).

## Файлы

| Файл | Назначение |
| --- | --- |
| `cnpg/values.yaml` | values Helm-чарта оператора: образ 1.31.0, 1 реплика, requests/limits под `nuc3` |
| `README.md` | этот документ |

## Предварительные требования

1. Кластер поднят, 3 ноды `Ready` (см. [`../../docs/plan.md`](../../docs/plan.md)).
2. Образы оператора и PostgreSQL добавлены в `images/common/images.list`
   (шаг 1.2), чарт `cloudnative-pg` — в офлайн-набор (`/opt/offline/charts`).
3. Пины из [`../../docs/versions.md`](../../docs/versions.md):
   чарт `cnpg/cloudnative-pg` **0.30.0** (app **1.31.0**), образ
   `ghcr.io/cloudnative-pg/cloudnative-pg:1.31.0`.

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

Порядок: оператор → [`../keycloak/db-cluster.yaml`](../keycloak/db-cluster.yaml)
(кластер БД IdP) → IdP (`../keycloak/README.md`).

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

## Удаление

```bash
helm uninstall cnpg -n cnpg-system
```

CRD оператора удаляются вручную (`kubectl delete crd clusters.postgresql.cnpg.io`).
Перед удалением оператора удалите кластер БД IdP
(`kubectl delete -f ../keycloak/db-cluster.yaml`), иначе PVC и данные останутся.

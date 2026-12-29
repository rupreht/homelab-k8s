# Design

## Context

Текущее состояние (проверено по репозиторию и живому кластеру 29.12.2026):

- Grafana — сабчарт `grafana` чарта `kube-prometheus-stack` 96.8.1: StatefulSet
  `grafana` (контейнеры `grafana`, `grafana-sc-dashboard`,
  `grafana-sc-datasources`), образ `docker.io/grafana/grafana:13.4.0-distroless`,
  PVC `storage-grafana-0` 1Gi `topolvm-thin-retain` на `nuc2`, Service
  `grafana:80`, requests 100m/256Mi, pod `fsGroup/runAsUser 472`,
  `readOnlyRootFilesystem: true`, Secret `grafana-admin`
  (`admin-user`/`admin-password`), Secret `grafana-oauth` (`envFrom`), ConfigMap
  `grafana-oauth-ca` в `/etc/grafana/certs`, ConfigMap `grafana` с
  `grafana.ini` (Keycloak OIDC, `root_url`).
- Datasource'ы Grafana (`curl /api/datasources`): `prometheus` (VMSelect
  `http://vmselect-metrics.monitoring.svc:8481/select/0/prometheus`), `loki`,
  `tempo` и `alertmanager` (последний в состоянии `Plugin unavailable` —
  плагина alertmanager в Grafana 13 нет).
- Дашборды: 37 в `/api/search`. Источники: 28 ConfigMap'ов
  `kube-prometheus-stack` + 4 Hubble (`hubble-dashboard`,
  `hubble-dns-namespace`, `hubble-l7-http-metrics-by-workload`,
  `hubble-network-overview-namespace`, рендерит чарт `cilium`) — все с меткой
  `grafana_dashboard=1` в `monitoring`; 3 кастомных JSON
  (`k8s/monitoring/bgp-dashboard.json` → `nuc8-bgp`,
  `k8s/monitoring/network-dashboard.json` → `nuc8-network-health`,
  `k8s/hw-monitoring/hw-dashboard.json` → `nuc8-hardware-health`) —
  импортируются `import-dashboard.sh` через `POST /api/dashboards/db`;
  ещё 2 — из `dev-raspisatr` (`raspisatr-dashboard`,
  `raspisatr-webui-dashboard`, метка `grafana_dashboard=1`).
- `dev-raspisatr` этим репозиторием НЕ управляется: Argo CD Application
  `raspisatr` смотрит в `git@lab.zaar.be:thefish/raspisatr.git`, путь
  `deploy/k8s` (проверено `kubectl -n argocd get application raspisatr`).
  Каталог `k8s/raspisatr/` здесь — устаревший слепок (последнее изменение
  `22f0c43`, 24.12.2026), трогать его в этом change не будем; его JSON
  `raspisatr-dashboard` совпадает с живым CM и пригодится только для справки.
- Маршруты: HTTPRoute `monitoring/grafana` (Gateway `monitoring-gateway`,
  `grafana.homelab.lan`) и `monitoring/grafana-external` (Gateway
  `public-gateway`, `grafana.homelab.rupreht.ru`) — оба на `Service grafana:80`.
- Оператор Grafana в кластере отсутствует; среди операторов уже есть
  `victoria-metrics-operator` и `opentelemetry-operator` в `monitoring` —
  паттерн values-файла, офлайн-чарта и пинов повторяем.

## Goals / Non-Goals

**Goals:**

- Grafana, её datasource'ы и дашборды — декларативные объекты Kubernetes
  (`Grafana`, `GrafanaDatasource`, `GrafanaDashboard`), проверяемые `kubectl
  diff`/Argo CD;
- вход (Keycloak OIDC), break-glass admin, LAN/публичный доступ, PVC на `nuc2`,
  образ Grafana 13.4.0 — без изменений поведения;
- ни одного нового внешнего контура: оператор ставится из офлайн-чарта и
  образа по дайджесту; новых образов Grafana нет;
- идемпотентное применение и откат с сохранением старого PVC.

**Non-Goals:**

- Grafana-managed alerting через CRD (`GrafanaAlertRuleGroup` и др.);
- апгрейд образа Grafana, плагины, переписывание JSON дашбордов;
- перенос содержимого старого PVC (`storage-grafana-0`);
- кластерная область работы оператора и кросс-неймспейсные импорты дашбордов;
- внешний (не в кластере) инстанс Grafana.

## Целевая среда

- Кластер: kubeadm v1.36.8, Cilium 1.20.5 (Gateway API v1.6.3, LB-IPAM),
  TopoLVM 0.43.0 (`topolvm-thin-retain`, `allowVolumeExpansion: true`),
  3 ноды (`nuc1`/`nuc2`/`nuc3`), `nuc3` — 4 CPU / ~3.9 GiB.
- Namespace `monitoring`: оператор `grafana-operator`, `Grafana` CR `grafana`,
  все `GrafanaDatasource`/`GrafanaDashboard` CR.
- Соседи: `kube-prometheus-stack` 96.8.1 (релиз `monitoring`), `cilium` 1.20.5
  (релиз в `kube-system`), VMCluster/VMAgent/VMAlert, Loki, Tempo — не меняются.
- Раскладка: Grafana остаётся на `nuc2` (`nodeSelector
  kubernetes.io/hostname: nuc2`), PVC 1Gi — там же.
- Область оператора: `namespaceScope: false` + `watchNamespaces:
  "monitoring,dev-raspisatr"` — `monitoring` (все CR этого change) и
  `dev-raspisatr` (там будут жить `GrafanaDashboard` CR дашбордов raspisatr
  с `allowCrossNamespaceImport: true`); смотреть в чужие namespace оператору
  разрешено, потому что sidecar'а Grafana больше нет и метка
  `grafana_dashboard=1` из `dev-raspisatr` перестаёт доставлять дашборды.

## Пины и поставка (закрытый контур)

| Компонент | Пин | Источник пина |
| --- | --- | --- |
| Grafana Operator (чарт) | `grafana/grafana-operator` **5.26.0** (app `v5.26.0`) | `helm search repo grafana/grafana-operator --versions` (29.12.2026: 5.26.0 — последняя), asset `https://github.com/grafana/helm-charts/releases/download/grafana-operator-5.26.0/grafana-operator-5.26.0.tgz` из `index.yaml` репозитория `grafana` |
| Grafana Operator (образ) | `ghcr.io/grafana/grafana-operator:v5.26.0@sha256:f7051c56e3e0d3581455c2755d3493d0c308e555e1b8604ce77bf6db7ed6c5df` | `curl -I …/v2/grafana/grafana-operator/manifests/v5.26.0` (ghcr, 29.12.2026) |
| Grafana (образ) | `docker.io/grafana/grafana:13.4.0-distroless@sha256:c8375d4bd9cdcf5c1fb69c501ed108a775df732778a7e1926f8570ab2b64b88c` | уже в `images/common/images.list`; передаётся в `Grafana.spec.version` полным ref'ом с дайджестом |
| kube-prometheus-stack | 96.8.1 (без изменений) | `grafana.operator.*` и `forceDeploy*` есть в values чарта 96.8.1 (проверено по `helm pull … --untar`, строки 1441–1496) |
| Grafana 13 + оператор | 5.26.0 | release notes v5.26.0: «improved compatibility with Grafana 13+», фикс `GF_PLUGINS_PREINSTALL_SYNC` для 13+ |

Офлайн-поставка:

- `images/onprem/build.sh`: `CHART_GRAFANA_OPERATOR` (URL выше) и скачивание в
  `charts/grafana-operator-5.26.0.tgz`;
- `images/cloud/scripts/05-assets.sh`: тот же tgz в `CHARTS` и строке таблицы;
- `images/common/images.list`: строка образа оператора с дайджестом;
- `docs/versions.md`: пины + журнал проверки.

CRD: чарт ставит их из `crds/` (immutable, `crds.immutable: true` — дефолт);
обновление CRD — вручную
`kubectl apply --server-side --force-conflicts -f https://github.com/grafana/grafana-operator/releases/download/v5.26.0/crds.yaml`
(в закрытом контуре — из распакованного чарта, `files/crds/*.yaml`). 14 CRD
группы `grafana.integreatly.org` (`grafanas`, `grafanadashboards`,
`grafanadatasources`, `grafanafolders`, `grafanaalertrulegroups`,
`grafanacontactpoints`, `grafanalibrarypanels`, `grafanamanifests`,
`grafanamutetimings`, `grafananotificationpolicies`,
`grafananotificationpolicyroutes`, `grafananotificationtemplates`,
`grafanaserviceaccounts`, `grafanasilences`), версия `v1beta1`.

## Сетевые требования

- Новых DNS-имён, LB-IP, портов и TLS-секретов нет: `grafana.homelab.lan`
  (Gateway `monitoring-gateway`, LB-IP `192.168.88.212`, `grafana-tls`) и
  `grafana.homelab.rupreht.ru` (Gateway `public-gateway`, LB-IP
  `192.168.88.214`, wildcard `raspisatr-tls`) остаются, меняется только
  `backendRefs`: `grafana:80` → `grafana-service:3000`.
- Политика `keycloak-admin-private-only` (`/admin*` снаружи → `403`) не
  меняется: backend-под тот же (labels/namespace), правило матчит путь.
- Egress Grafana: `https://sso.homelab.rupreht.ru` (OIDC, `tls_client_ca`) — как
  было; новые внешние адреса не появляются (оператору интернет не нужен,
  dashboards `grafana.com` не тянутся — все JSON локальные).
- Внутрикластерно: оператор → API server (`kubeAuth` audience
  `operator.grafana.com`), оператор → `grafana-service:3000` (Admin API +
  health), VMSelect → `grafana-operator` metrics `:9090` (VMServiceScrape,
  метка `release: monitoring`).

## Decisions

### D1. Оператор: `grafana-operator` 5.26.0, watch двух namespace

`k8s/monitoring/grafana-operator-values.yaml` (новый файл):

- `namespaceScope: false`, `watchNamespaces: "monitoring,dev-raspisatr"`
  (передаётся в `WATCH_NAMESPACE` — «Comma separated Namespaces to watch»,
  `main.go` оператора), `leaderElect: true`, `replicas: 1`,
  `crds.immutable: true`, `enforceCacheLabels: safe`;
- образ — `image.registry: ghcr.io`, `image.repository:
  grafana/grafana-operator`, `image.tag: v5.26.0` (+ дайджест фиксируем в
  `images.list` и комментарии values);
- `serviceMonitor.enabled: true` + `additionalLabels.release: monitoring` —
  метрики оператора собирает VMAgent `scraper` (как у
  `victoria-metrics-operator`);
- `resources.requests 50m/96Mi`, `limits 200m/256Mi`;
- без `nodeSelector` (маленький Deployment).

Почему не `namespaceScope: true`: живой стенд raspisatr раскатывает свои
манифесты из своего репозитория в `dev-raspisatr`, и его дашборды сейчас
доставляются sidecar'ом по метке `grafana_dashboard=1`. После отключения
сабчарта Grafana sidecar'а нет — единственный способ оставить эти дашборды
живыми — `GrafanaDashboard` CR в самом `dev-raspisatr` с
`allowCrossNamespaceImport: true` (оператор листает `GrafanaList` по всем
наблюдаемым namespace — `controllers/controller_shared.go`, `GetMatchingInstances`),
поэтому `dev-raspisatr` добавлен в `watchNamespaces`. Шире двух namespace
права не выдаём: при появлении третьего namespace с дашбордами ему нужна
строка в `watchNamespaces`.

### D2. Экземпляр Grafana — `Grafana` CR `grafana` (`k8s/monitoring/grafana.yaml`)

```yaml
apiVersion: grafana.integreatly.org/v1beta1
kind: Grafana
metadata:
  name: grafana
  namespace: monitoring
  labels:
    dashboards: grafana          # matchLabels для instanceSelector всех CR
spec:
  version: docker.io/grafana/grafana:13.4.0-distroless@sha256:c8375d4b…
  disableDefaultAdminSecret: false
  config:
    server:
      root_url: https://grafana.homelab.rupreht.ru/
    auth.generic_oauth: { … }    # перенос 1:1 из kube-prometheus-stack-values.yaml
  persistentVolumeClaim:
    spec: { accessModes: [ReadWriteOnce], storageClassName: topolvm-thin-retain,
            resources: { requests: { storage: 1Gi } } }
  deployment:
    spec:
      template:
        spec:
          nodeSelector: { kubernetes.io/hostname: nuc2 }
          securityContext: { fsGroup: 472, runAsGroup: 472, runAsUser: 472, runAsNonRoot: true }
          volumes:
            - name: grafana-data                # заменяет emptyDir на PVC
              persistentVolumeClaim: { claimName: grafana-pvc }
            - name: grafana-oauth-ca
              configMap: { name: grafana-oauth-ca }
          containers:
            - name: grafana                     # merge по имени контейнера
              envFrom: [{ secretRef: { name: grafana-oauth } }]
              volumeMounts: [{ name: grafana-oauth-ca, mountPath: /etc/grafana/certs, readOnly: true }]
              resources: { requests: { cpu: 100m, memory: 256Mi } }
```

Факты по коду оператора v5.26.0, на которых это держится:

- имена объектов, создаваемых оператором: Deployment `grafana-deployment`,
  Service `grafana-service` (порт 3000), headless `grafana-alerting`,
  ConfigMap `grafana-ini` (ключ `grafana.ini`, монтируется в
  `/etc/grafana/grafana.ini`), Secret `grafana-admin-credentials`, PVC
  `grafana-pvc`, ServiceAccount `grafana-sa`;
- `spec.deployment`/`spec.service`/`spec.persistentVolumeClaim` мержатся в
  дефолтные объекты через strategic merge patch: списки — по `name`, для томов
  применяется `$retainKeys`, поэтому запись тома `grafana-data` с
  `persistentVolumeClaim` **удаляет** дефолтный `emptyDir` (проверено локальным
  тестом `CreateThreeWayMergePatch` + `StrategicMergePatchUsingLookupPatchMeta`
  на `k8s.io/api v0.34.0`: результат — только `persistentVolumeClaim`);
- PVC оператор создаёт сам (`spec.persistentVolumeClaim`), но в Deployment
  монтирует `emptyDir` — поэтому том `grafana-data` переопределяется вручную
  (без этого данные терялись бы при каждом рестарте пода);
- контейнер по умолчанию называется `grafana` и получает
  `readOnlyRootFilesystem: true`, `runAsUser 10001`, `POD_IP`, `CONFIG_HASH`,
  `GF_PLUGINS_PREINSTALL_SYNC` (для Grafana ≥ 13); креды admin'а приходят из
  `grafana-admin-credentials` (`GF_SECURITY_ADMIN_USER`/`…_PASSWORD`);
- дефолтный `runAsUser 10001` не подходит distroless-образу и нашему PVC —
  задаём `securityContext` как в текущем рабочем поде (`472:472`); можно
  `disableDefaultSecurityContext: true` — тогда используется только наш
  `securityContext`;
- готовность/статус: `Grafana.status.conditions[Ready]`, `status.adminURL`
  (`http://grafana-service.monitoring.svc:3000`).

### D3. Break-glass администратор переносится как есть

Оператор создаёт Secret `grafana-admin-credentials` и **сохраняет** уже
записанные в нём значения (`getAdminUser`/`getAdminPassword` берут текущее
значение, если `security.admin_user`/`admin_password` в `spec.config` не
заданы). Поэтому до применения CR создаём Secret вручную из существующего
`grafana-admin`:

```bash
kubectl -n monitoring create secret generic grafana-admin-credentials \
  --from-literal=GF_SECURITY_ADMIN_USER="$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-user}' | base64 -d)" \
  --from-literal=GF_SECURITY_ADMIN_PASSWORD="$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)" \
  --dry-run=client -o yaml | kubectl apply -f -
```

`spec.config.security.admin_user/admin_password` не задаём (секрет в git
запрещён). `grafana-admin` остаётся как источник для скриптов и удаляется после
перевода (см. «Порядок применения»).

### D4. Datasource'ы — `GrafanaDatasource` CR (рендерит `kube-prometheus-stack`)

В `k8s/monitoring/kube-prometheus-stack-values.yaml`:

```yaml
grafana:
  enabled: false
  forceDeployDashboards: true
  forceDeployDatasources: true
  operator:
    dashboardsConfigMapRefEnabled: true
    datasourcesEnabled: true
    matchLabels: { dashboards: grafana }
    folder: General
    resyncPeriod: 10m
  sidecar:
    datasources:
      url: http://vmselect-metrics.monitoring.svc:8481/select/0/prometheus
      defaultDatasourceScrapeInterval: 30s
      alertmanager: { enabled: false }      # плагина alertmanager в Grafana 13 нет
  additionalDataSources: [ Loki(loki), Tempo(tempo) ]   # как сейчас
```

Чарт 96.8.1 рендерит из этого: `GrafanaDatasource`
`monitoring-kube-prometheus-grafana-datasource` (prometheus, `isDefault: true`,
URL = `sidecar.datasources.url`), `…-loki` и `…-tempo` (из
`additionalDataSources`), без Alertmanager-datasource. uid/имена/URL сохраняются
— дашборды и ссылка VMAlert `external.alert.source` продолжают работать.

Из values `grafana.*` удаляются блоки, переехавшие в `Grafana` CR: `admin`,
`envFromSecret`, `extraConfigmapMounts`, `grafana.ini`, `persistence`,
`nodeSelector`, `resources` (остаются только `forceDeploy*`, `operator`,
`sidecar.datasources`, `additionalDataSources`, `defaultDashboardsEnabled`).
`sidecar.dashboards`-блок не нужен (лейблы `grafana_dashboard=1` чарт ставит
сам — они больше никем не читаются, но и не мешают).

### D5. Штатные дашборды — 28 `GrafanaDashboard` CR с `configMapRef`

`forceDeployDashboards: true` + `operator.dashboardsConfigMapRefEnabled: true`
рендерит для каждого штатного дашборда пару «ConfigMap + GrafanaDashboard CR»
(`monitoring-kube-prometheus-<dash>`, `spec.configMapRef.{name,key}`,
`instanceSelector.matchLabels: {dashboards: grafana}`,
`allowCrossNamespaceImport: true`, `folder: General`). JSON в git не
дублируется — источник истины по-прежнему чарт 96.8.1.

Почему `configMapRef`, а не `json`/`grafanaCom`: `grafanaCom` требует интернет
(закрытый контур), инлайн `json` раздул бы манифесты и разошёлся бы с чартом.

### D6. Дашборды Hubble — 4 `GrafanaDashboard` CR с `configMapRef` на CM'ы Cilium

`k8s/monitoring/grafana-dashboards/hubble.yaml`: 4 CR (`hubble-dashboard`,
`hubble-dns-namespace`, `hubble-l7-http-metrics-by-workload`,
`hubble-network-overview-namespace`) с `configMapRef` на одноимённые ConfigMap'ы,
которые рендерит чарт `cilium` в `monitoring` (ключ `<имя>.json`), метки
`dashboards: grafana`. `hubble.metrics.dashboards.enabled: true` в
`k8s/cilium/values.yaml` остаётся — ConfigMap'ы никуда не деваются.

Замечание: в этих JSON переменная датасорса `DS_PROMETHEUS` имеет
`regex: (?!grafanacloud-usage|grafanacloud-ml-metrics).+` — при пустом списке
датасорсов в Grafana переменная резолвится в единственный `prometheus`;
проверяется сценарием «Дашборды видны в Grafana».

### D7. Кастомные дашборды `monitoring` — `GrafanaDashboard` CR с инлайн `json`

`k8s/monitoring/grafana-dashboards/custom.yaml`: `nuc8-bgp`,
`nuc8-network-health`, `nuc8-hardware-health` — `spec.json` = текущий JSON
(переносится без изменений панелей), `spec.instanceSelector.matchLabels:
{dashboards: grafana}`, `resyncPeriod: 10m`.

- `k8s/monitoring/{bgp,network}-dashboard.json`,
  `k8s/hw-monitoring/hw-dashboard.json` и оба `import-dashboard.sh` удаляются —
  источник истины теперь CR (иначе два источника и дрейф);
- папка — `General` (как сейчас), чтобы не менять привычные ссылки.

Почему инлайн, а не `configMapRef`: JSON этих дашбордов пишется в этом
репозитории (а не рендерится чартом), инлайн-вариант убирает лишний объект и
делает `kubectl diff` по дашборду очевидным; для JSON объёмом несколько КБ это
приемлемо.

### D7.1. Дашборды `dev-raspisatr` — вне этого репозитория (кросс-репозиторная зависимость)

Живой стенд raspisatr (и его дашборды `raspisatr-overview`,
`raspisatr-webui`) раскатывает Argo CD Application `raspisatr` из репозитория
`git@lab.zaar.be:thefish/raspisatr.git` (`deploy/k8s`) — этот репозиторий его
манифесты не содержит (каталог `k8s/raspisatr/` здесь — устаревший слепок от
24.12.2026, в change не трогается). Сейчас дашборды доставляет sidecar Grafana
по метке `grafana_dashboard=1`; после `grafana.enabled: false` sidecar'а нет,
поэтому:

- оператор смотрит и `dev-raspisatr` (D1), Grafana CR `grafana` в `monitoring`
  имеет метку `dashboards: grafana`;
- в репозитории raspisatr (отдельный PR там) два ConfigMap-дашборда
  дополняются парой `GrafanaDashboard` CR в `dev-raspisatr`:
  `spec.allowCrossNamespaceImport: true`, `spec.instanceSelector.matchLabels:
  {dashboards: grafana}`, `spec.configMapRef.{name,key}` на собственный
  ConfigMap, `spec.folder: General`; JSON не дублируется, ConfigMap остаётся
  единственным источником (метка `grafana_dashboard=1` становится лишней, но
  безвредной);
- до этого PR'а дашборды raspisatr в Grafana отсутствуют (данные не теряются:
  JSON остаётся в CM, а старый PVC `storage-grafana-0` со старой Grafana не
  удаляется) — приемлемый разрыв для dev-стенда; окно согласуется с
  владельцем репозитория raspisatr.

Альтернатива — перенести JSON raspisatr в CR в этом репозитории (в `monitoring`)
— отклонена: это был бы второй источник истины для чужого приложения и
ручной синхрон при каждом изменении его дашборда.

### D8. Маршруты переводятся на `grafana-service:3000`

`k8s/monitoring/monitoring-gateway.yaml` (HTTPRoute `grafana`) и
`k8s/monitoring/grafana-external-route.yaml` (HTTPRoute `grafana-external`):
`backendRefs[].name: grafana-service`, `port: 3000`. Hostnames, TLS, Gateway'и и
политики не трогаем. Приложения Argo CD: маршруты уже в
`monitoring-gateway` (`apps/monitoring-gateway/application.yaml`, include
`grafana-external-route.yaml` и `monitoring-gateway.yaml`).

### D9. Argo CD Application `grafana`

`apps/grafana/application.yaml` — `directory.include:
'{grafana.yaml,grafana-dashboards/*.yaml}'`, `path: k8s/monitoring`,
`destination.namespace: monitoring`, синхронизация ручная (`argocd app sync
grafana`), без `automated`/`prune` — как у остальных приложений. Chart-рендер
(`GrafanaDashboard` штатных дашбордов и Hubble, `GrafanaDatasource`) Argo CD не
управляет — это зона Helm-релизов `monitoring` и `cilium`.

### D10. Порядок применения

1. Доставить в контур чарт и образ оператора (офлайн-набор / приватный
   registry), применить `k8s/monitoring/grafana-operator-values.yaml`
   (`helm upgrade --install grafana-operator …`), дождаться готовности пода
   оператора и наличия CRD.
2. Создать Secret `monitoring/grafana-admin-credentials` из `grafana-admin`
   (D3).
3. Применить `k8s/monitoring/grafana.yaml` (`Grafana` CR) — оператор поднимает
   `grafana-pvc`, `grafana-deployment`, `grafana-service`; проверить `Ready` и
   вход по break-glass admin через port-forward `svc/grafana-service 3000:3000`.
4. Обновить `kube-prometheus-stack` (values D4/D5): `helm upgrade monitoring …`
   — сабчарт `grafana` (StatefulSet, sidecar'ы, ConfigMap `grafana`, Service
   `grafana`) исчезает, появляются `GrafanaDatasource` и 28 `GrafanaDashboard`.
5. Применить `hubble.yaml` и `custom.yaml` (Argo CD `grafana` или
   `kubectl apply -f`); проверить, что все дашборды видны в Grafana.
6. Перевести оба HTTPRoute на `grafana-service:3000` и применить
   (`kubectl apply -f k8s/monitoring/monitoring-gateway.yaml -f
   k8s/monitoring/grafana-external-route.yaml`); проверить LAN/публичный вход,
   OIDC, `/admin*` → `403` снаружи.
7. Удалить отработавшие объекты: `k8s/monitoring/import-dashboard.sh`,
   `k8s/hw-monitoring/import-dashboard.sh` и JSON-файлы `bgp`/`network`/`hw`;
   Secret `grafana-admin` — оставить до подтверждения входа, затем удалить (или
   оставить как есть — решает оператор). Старый PVC `storage-grafana-0` не
   удалять (откат).
8. Кросс-репозиторный шаг (отдельный PR в репозитории raspisatr,
   `deploy/k8s`): два CM-дашборда (`raspisatr-dashboard`,
   `raspisatr-webui-dashboard`) дополнить `GrafanaDashboard` CR в
   `dev-raspisatr` (`allowCrossNamespaceImport: true`, `configMapRef` на свой
   CM, `instanceSelector.matchLabels: {dashboards: grafana}` — D7.1); до этого
   шага дашборды raspisatr в Grafana отсутствуют — согласовать окно с
   владельцем репозитория. Проверка:
   `kubectl -n dev-raspisatr get grafanadashboard` → 2 CR,
   `curl … /api/search?query=raspisatr` → 2 дашборда.
9. Доводка: README (`k8s/monitoring`, `k8s/hw-monitoring`, `k8s/raspisatr`),
   `docs/plan.md`, `docs/versions.md`, идемпотентность (повторный
   `helm upgrade --install` + `kubectl apply`, `argocd app diff`), откат.

**Окно недоступности**: шаг 4 удаляет StatefulSet/Service `grafana`, шаг 3 уже
поднял новый под — Grafana может быть недоступна 30–60 с (пока оператор
прогоняет `Grafana` CR и поды готовы). Метрики/алерты не затрагиваются:
VMAlert `external.alert.source` лишь ссылается на Grafana.

## Откат

Порядок обратный; старый PVC `storage-grafana-0` и StatefulSet-история не
удаляются, поэтому откат возвращает прежнюю Grafana с её базой (пользователи,
дашборды, API-ключи):

```bash
# 1) Вернуть прежние values kube-prometheus-stack (без operator.*) и маршруты на grafana:80
git checkout <база> -- k8s/monitoring/kube-prometheus-stack-values.yaml \
  k8s/monitoring/monitoring-gateway.yaml k8s/monitoring/grafana-external-route.yaml
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack \
  --version 96.8.1 --namespace monitoring \
  -f k8s/monitoring/kube-prometheus-stack-values.yaml
kubectl apply -f k8s/monitoring/monitoring-gateway.yaml -f k8s/monitoring/grafana-external-route.yaml

# 2) Снять CR-дашборды/датасорсы и Grafana CR (Argo CD: argocd app delete grafana --cascade)
kubectl delete -f k8s/monitoring/grafana-dashboards/ --ignore-not-found
kubectl delete grafana grafana -n monitoring --ignore-not-found

# 3) Удалить оператора (CRD остаются — так задумано чартом: resource-policy keep)
helm -n monitoring uninstall grafana-operator

# 4) Остатки: PVC grafana-pvc (удалить вручную), Secret grafana-admin-credentials,
#    ConfigMap grafana-ini/grafana-plugins, Service grafana-service, SA grafana-sa
kubectl -n monitoring delete pvc grafana-pvc secret grafana-admin-credentials --ignore-not-found
```

Остаётся после отката: CRD `grafana.integreatly.org` (immutable, с аннотацией
`helm.sh/resource-policy: keep`; удалять только осознанно — вместе с CR),
образ оператора в containerd нод, PVC `storage-grafana-0` с данными прежней
Grafana, `k8s/monitoring/grafana.yaml`/`grafana-dashboards/` в git до реверта
коммита.

## Риски / Trade-offs

| Риск | Влияние | Митигация |
| --- | --- | --- |
| Оператор монтирует `emptyDir` вместо PVC (дефолт) | данные Grafana (пользователи, звёздочки, service accounts) теряются при рестарте пода | переопределение тома `grafana-data` на `grafana-pvc` (D2) + сценарий проверки тома в спеке; при откате merge — ручная проверка `kubectl get deploy -o jsonpath` |
| Merge `spec.deployment` конфликтует с дефолтами оператора | Deployment отклонён API-сервером (например, два типа тома) | проверено тестом strategic merge (`$retainKeys`); проверка `kubectl -n monitoring get deploy grafana-deployment` после применения; откат — удаление CR |
| `runAsUser 10001` (дефолт оператора) + distroless/PVC | `CrashLoopBackOff`, permission denied на `/var/lib/grafana` | явный `securityContext` `472:472` (как в текущем поде) в `spec.deployment` |
| Grafana 13 + провижининг дашбордов/плагинов | дашборды не применяются, `GF_PLUGINS_PREINSTALL_SYNC` | оператор 5.26.0 заявляет Grafana 13+; проверка `api/search` в сценариях, откат на чарт-сабчарт |
| Окно недоступности Grafana при смене StatefulSet → Deployment | 30–60 с без UI | работы в спокойное окно; алерты идут в Alertmanager, не в Grafana |
| Потеря данных старого PVC (если решим не переносить) | нет истории версий дашбордов, звёздочек, API-ключей, ручных правок | старый PVC `storage-grafana-0` не удаляется (откат), пользователи пересоздаются при входе через Keycloak, дашборды/датасорсы — из CR |
| 28 + 4 + 3 CR дашбордов в `monitoring` (+ 2 в `dev-raspisatr`) | ~37 новых объектов, шум в `kubectl get all` | `kubectl get grafanadashboard` — один ресурс; resync 10m, оператор один и лёгкий |
| Ёмкость `nuc3` (4 CPU / ~3.9 GiB) | не затрагивается: Grafana и оператор — не на `nuc3` | оператор без `nodeSelector` (может встать на любую ноду, requests 50m/96Mi), Grafana закреплена на `nuc2` |
| Кворум etcd (2/3) | не затрагивается: ноды и control-plane не перезапускаются | только `kubectl apply`/`helm upgrade` в `monitoring` |
| TopoLVM без репликации | PVC `grafana-pvc` живёт на `nuc2`; потеря ноды = потеря данных Grafana | данные Grafana восстановимы из CR (дашборды/датасорсы) и Keycloak (пользователи); старый PVC остаётся на `nuc2` до подтверждения |
| Границы репозитория: дашборды `dev-raspisatr` в чужом репозитории | после отключения sidecar'а два дашборда raspisatr пропадают из Grafana до PR'а в репозитории raspisatr | оператор заранее смотрит и `dev-raspisatr` (D1); окно согласуется с владельцем; JSON остаётся в CM чужого репозитория, при откате дашборды возвращает прежний экземпляр Grafana со своим PVC |
| `k8s/raspisatr/` в этом репозитории — устаревший слепок | правка этих файлов ничего не меняет в кластере (живой стенд — из репозитория raspisatr), а удаление может сломать чужие ссылки в доках | в change не трогаем (вне области); в design/README зафиксировано, что источник истины — репозиторий raspisatr |
| Двойное владение объектами (`helm` + Argo CD) | расхождение `grafana`-объектов между релизом и Application | CR из чарта только в `monitoring`-релизе, кастомные — только в Argo CD `grafana`; пересечений по именам нет |

## Проверка принципов проекта

| Гейт (`.clinerules/SDD.md`) | Статус | Пояснение |
| --- | --- | --- |
| Spec-first | выполнено | change `grafana-operator`: proposal → спеки (2 capability) → design → tasks |
| Воспроизводимость и пины | выполнено | чарт 5.26.0, образ оператора по дайджесту, образ Grafana — существующий дайджест; пины с источниками |
| Идемпотентность и обратимость | выполнено | `helm upgrade --install`, `kubectl apply`, `create secret … \| kubectl apply`; откат — возврат values/маршрутов, удаление CR и релиза, старый PVC сохраняется |
| Проверяемость | выполнено | каждый Scenario — команда (`kubectl`, `curl`, `helm`, `rg`) и ожидаемый вывод |
| Документация на русском, без секретов | выполнено | README компонентов, `docs/plan.md`, `docs/versions.md`; пароль admin — только команда создания Secret |
| Закрытый контур | выполнено | чарт + образ оператора в `images/onprem/build.sh`, `05-assets.sh`, `images/common/images.list`; `grafanaCom` не используется |
| IP-план / сеть | выполнено | DNS, LB-IP, порты, TLS не меняются; меняется backend Service маршрутов |
| Топология / кворум etcd | не затронуто | ноды и control-plane не перезапускаются |
| Хранилище TopoLVM | выполнено | новый PVC 1Gi на `nuc2` (как было), старый PVC не удаляется; риск помечен |
| Ёмкость `nuc3` | не затронуто | Grafana на `nuc2`, оператор 50m/96Mi |
| Учёт сложности | требуется | новый оператор + 14 CRD + перевод дашбордов на CR — сложность оправдана: убирает 3 императивных механизма доставки и admin-пароль из импорта; альтернатива (оставить sidecar + скрипты) не проверяется `kubectl diff` и ломается при смене Grafana-чарта |

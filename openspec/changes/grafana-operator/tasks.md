# Tasks

Трассировка: US1 — `Grafana` CR (экземпляр, PVC, break-glass, OIDC);
US2 — `GrafanaDatasource` CR; US3 — `GrafanaDashboard` CR;
US4 — LAN/публичный доступ; US5 — пины и офлайн-поставка оператора.

## 1. Подготовка

- [ ] 1.1 Создать артефакты change (`proposal.md`, `design.md`,
  `specs/observability/centralized-telemetry/spec.md`,
  `specs/access/grafana-sso/spec.md`, `tasks.md`); проверка:
  `openspec validate grafana-operator --strict` → valid.
- [ ] 1.2 Доставить чарт и образ оператора в контур (US5): в
  `images/onprem/build.sh` добавить `CHART_GRAFANA_OPERATOR`
  (`https://github.com/grafana/helm-charts/releases/download/grafana-operator-5.26.0/grafana-operator-5.26.0.tgz`)
  и скачивание в `charts/grafana-operator-5.26.0.tgz`; в
  `images/cloud/scripts/05-assets.sh` — tgz в `CHARTS` и строку таблицы; в
  `images/common/images.list` — `ghcr.io/grafana/grafana-operator:v5.26.0@sha256:f7051c56e3e0d3581455c2755d3493d0c308e555e1b8604ce77bf6db7ed6c5df`.
  Проверка: `rg -n 'grafana-operator' images/onprem/build.sh images/cloud/scripts/05-assets.sh images/common/images.list`
  → есть tgz-URL 5.26.0 в обоих скриптах и строка образа с дайджестом.
- [ ] 1.3 Проверить, что чарт и образ доступны без интернета на нодах:
  `ls -l /opt/offline/charts/grafana-operator-5.26.0.tgz` и
  `crictl -r unix:///run/containerd/containerd.sock images | rg grafana-operator`
  на `nuc1` → файл и образ с тегом `v5.26.0` присутствуют (после прогона
  офлайн-сборки).
- [ ] 1.4 Подготовить values оператора `k8s/monitoring/grafana-operator-values.yaml`
  по design D1 (`namespaceScope: false`, `watchNamespaces:
  "monitoring,dev-raspisatr"`, `leaderElect: true`, `crds.immutable: true`,
  `serviceMonitor.enabled: true` + `additionalLabels.release: monitoring`,
  `resources.requests 50m/96Mi`, `limits 200m/256Mi`, шапка с командами установки
  online/offline и пояснением, почему в `watchNamespaces` есть `dev-raspisatr`).
  Проверка:
  `helm template grafana-operator grafana/grafana-operator --version 5.26.0 -n monitoring -f k8s/monitoring/grafana-operator-values.yaml | rg -n 'WATCH_NAMESPACE|grafana-operator:v5.26.0|release: monitoring'`
  → в `WATCH_NAMESPACE` есть и `monitoring`, и `dev-raspisatr`, образ
  `ghcr.io/grafana/grafana-operator:v5.26.0`, метка `release: monitoring`;
  `… | rg -c '^kind: ClusterRole$'` → не меньше `1` (RBAC на оба namespace).

## 2. Основа: оператор и экземпляр Grafana

- [ ] 2.1 Установить оператора (US5):
  `helm upgrade --install grafana-operator grafana/grafana-operator --version 5.26.0 --namespace monitoring -f k8s/monitoring/grafana-operator-values.yaml`
  (в закрытом контуре — `/opt/offline/charts/grafana-operator-5.26.0.tgz`).
  Проверка: `kubectl -n monitoring get pods -l app.kubernetes.io/name=grafana-operator --no-headers`
  → `Running`, `1/1`; `kubectl get crd grafanas.grafana.integreatly.org grafanadashboards.grafana.integreatly.org grafanadatasources.grafana.integreatly.org`
  → три CRD `v1beta1`; `kubectl -n monitoring get deploy grafana-operator -o jsonpath='{.spec.template.spec.containers[0].image}'`
  → `ghcr.io/grafana/grafana-operator:v5.26.0` (с дайджестом, если он закреплён в values).
- [ ] 2.2 Создать Secret break-glass администратора (US1, `access/grafana-sso`
  «Пароль break-glass не перегенерирован оператором») — команда из design D3
  (`grafana-admin-credentials` с ключами `GF_SECURITY_ADMIN_USER`/`GF_SECURITY_ADMIN_PASSWORD`
  из `grafana-admin`). Проверка:
  `kubectl -n monitoring get secret grafana-admin-credentials -o jsonpath='{.data.GF_SECURITY_ADMIN_USER}' | base64 -d`
  → `admin`, а `shasum -a 256` пароля из `grafana-admin-credentials` и
  `grafana-admin` совпадают.
- [ ] 2.3 Создать `k8s/monitoring/grafana.yaml` — `Grafana` CR `grafana` по
  design D2: `version` = `docker.io/grafana/grafana:13.4.0-distroless@sha256:c8375d4bd9cdcf5c1fb69c501ed108a775df732778a7e1926f8570ab2b64b88c`,
  `spec.config` с `server.root_url` и `auth.generic_oauth` (перенос 1:1 из
  `kube-prometheus-stack-values.yaml`), `persistentVolumeClaim` 1Gi
  `topolvm-thin-retain`, `spec.deployment`: `nodeSelector` `nuc2`,
  `securityContext` `472:472`, тома `grafana-data` → PVC `grafana-pvc` и
  `grafana-oauth-ca` → `/etc/grafana/certs`, `envFrom` `grafana-oauth`,
  resources 100m/256Mi; метка `dashboards: grafana`. Проверка:
  `kubectl apply --dry-run=client -f k8s/monitoring/grafana.yaml` → `created (dry run)`;
  `rg -n 'client_secret\s*=\s*\S' k8s/monitoring/grafana.yaml` → совпадений нет.
- [ ] 2.4 Применить `Grafana` CR (US1): `kubectl apply -f k8s/monitoring/grafana.yaml`.
  Проверка (сценарии «Grafana CR готова», «Данные Grafana лежат на PVC»):
  `kubectl -n monitoring get grafana grafana -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}'`
  → `True`; `kubectl -n monitoring get deploy grafana-deployment -o jsonpath='{.spec.template.spec.containers[?(@.name=="grafana")].image}'`
  → `docker.io/grafana/grafana:13.4.0-distroless@sha256:…`;
  `kubectl -n monitoring get deploy grafana-deployment -o jsonpath='{.spec.template.spec.volumes[?(@.name=="grafana-data")]}'`
  → содержит `persistentVolumeClaim.claimName: grafana-pvc` и не содержит
  `emptyDir`; `kubectl -n monitoring get pvc grafana-pvc -o jsonpath='{.spec.resources.requests.storage}{" "}{.spec.storageClassName}{" "}{.status.phase}'`
  → `1Gi topolvm-thin-retain Bound`.
- [ ] 2.5 Проверить OIDC-конфигурацию и break-glass вход нового экземпляра
  (US1; сценарии `access/grafana-sso` «Конфигурация Grafana и Secret на месте»,
  «Basic auth администратора работает при включённом OIDC»):
  `kubectl -n monitoring get cm grafana-ini -o jsonpath='{.data.grafana\.ini}' | rg -A25 '\[auth.generic_oauth\]'`
  → `enabled = true`, `client_id = grafana`, `role_attribute_strict = true`,
  `tls_client_ca = /etc/grafana/certs/letsencrypt-root-x1.crt`,
  `root_url = https://grafana.homelab.rupreht.ru/`, нет
  `tls_skip_verify_insecure = true`; вход по `admin:<admin-password>` через
  `kubectl -n monitoring port-forward svc/grafana-service 3000:3000` →
  `/api/user` `200` и `"login":"admin"`, `"isGrafanaAdmin":true`.

## 3. Сценарии P1: datasource'ы (US2)

- [ ] 3.1 В `k8s/monitoring/kube-prometheus-stack-values.yaml` выключить
  сабчарт и включить CR-режим (design D4/D5): `grafana.enabled: false`,
  `grafana.forceDeployDashboards: true`, `grafana.forceDeployDatasources: true`,
  `grafana.operator.dashboardsConfigMapRefEnabled: true`,
  `grafana.operator.datasourcesEnabled: true`,
  `grafana.operator.matchLabels: {dashboards: grafana}`,
  `grafana.operator.folder: General`, `grafana.operator.resyncPeriod: 10m`,
  `grafana.sidecar.datasources.alertmanager.enabled: false`; удалить блоки
  `admin`, `envFromSecret`, `extraConfigmapMounts`, `grafana.ini`,
  `persistence`, `nodeSelector`, `resources`, `ingress`; обновить
  комментарий-шапку файла (почему Grafana переехала в `Grafana` CR). Проверка:
  `helm template monitoring prometheus-community/kube-prometheus-stack --version 96.8.1 -n monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml | rg -c 'kind: GrafanaDatasource'`
  → `3`; `… | rg -c 'kind: GrafanaDashboard'` → `28`; `… | rg -c 'kind: StatefulSet'`
  → `0` (сабчарт Grafana выключен).
- [ ] 3.2 Применить релиз (US2):
  `helm upgrade --install monitoring prometheus-community/kube-prometheus-stack --version 96.8.1 --namespace monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml`
  (в закрытом контуре — `/opt/offline/charts/kube-prometheus-stack-96.8.1.tgz`).
  Проверка (сценарий «CR datasource'ов созданы»):
  `kubectl -n monitoring get grafanadatasource --no-headers | wc -l` → `3`;
  `kubectl -n monitoring get grafanadatasource -o jsonpath='{range .items[*]}{.spec.datasource.uid}{" "}{.spec.datasource.type}{"\n"}{end}' | sort`
  → `loki loki`, `prometheus prometheus`, `tempo tempo`.
- [ ] 3.3 Убедиться, что старый экземпляр снят (US1, сценарий «Сабчарт
  Grafana выключен, сервисы только оператора»):
  `kubectl -n monitoring get statefulset grafana` → `NotFound`;
  `kubectl -n monitoring get svc grafana-service -o jsonpath='{.spec.ports[0].port}'`
  → `3000`; PVC `storage-grafana-0` остаётся `Bound` (не удалять!).
- [ ] 3.4 Проверить datasource'ы в самой Grafana (сценарий «Datasource'ы в
  Grafana совпадают с CR»):
  `kubectl -n monitoring port-forward svc/grafana-service 3000:3000` и
  `curl -s -u admin:<пароль> http://localhost:3000/api/datasources | jq -r '.[].uid' | sort`
  → `loki`, `prometheus`, `tempo` (без `alertmanager`);
  `curl -s -u admin:<пароль> http://localhost:3000/api/datasources/uid/prometheus/health`
  → `{"status":"OK",…}`; то же для `loki` и `tempo`.

## 4. Сценарии P2: дашборды (US3)

- [ ] 4.1 Проверить штатные дашборды (сценарий «Штатные дашборды — CR с
  configMapRef»): `kubectl -n monitoring get grafanadashboard -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.configMapRef.name}{"\n"}{end}' | rg -c 'monitoring-kube-prometheus-'`
  → не меньше `28`; `kubectl -n monitoring get cm -l grafana_dashboard=1 --no-headers | wc -l`
  → `32` (28 штатных + 4 Hubble, метки остались от чартов).
- [ ] 4.2 Создать `k8s/monitoring/grafana-dashboards/hubble.yaml` (US3, design
  D6): 4 CR `GrafanaDashboard` (`hubble-dashboard`, `hubble-dns-namespace`,
  `hubble-l7-http-metrics-by-workload`, `hubble-network-overview-namespace`) с
  `configMapRef` на одноимённые ConfigMap'ы (`key: <имя>.json`),
  `instanceSelector.matchLabels: {dashboards: grafana}`,
  `allowCrossNamespaceImport: true`. Проверка:
  `kubectl apply --dry-run=client -f k8s/monitoring/grafana-dashboards/hubble.yaml`
  → 4 объекта `created (dry run)`.
- [ ] 4.3 Создать `k8s/monitoring/grafana-dashboards/custom.yaml` (US3, design
  D7): 3 CR с инлайн `json` — `nuc8-bgp` (из `k8s/monitoring/bgp-dashboard.json`),
  `nuc8-network-health` (из `k8s/monitoring/network-dashboard.json`),
  `nuc8-hardware-health` (из `k8s/hw-monitoring/hw-dashboard.json`);
  `instanceSelector.matchLabels: {dashboards: grafana}`, `folder: General`.
  Дашборды `dev-raspisatr` сюда НЕ входят — они в чужом репозитории (4.7).
  Проверка: `python3`-скрипт вытаскивает каждый `spec.json` и прогоняет
  `json.loads` → без ошибок;
  `kubectl apply --dry-run=client -f k8s/monitoring/grafana-dashboards/custom.yaml`
  → 3 объекта `created (dry run)`; uid в JSON совпадают с ожидаемыми.
- [ ] 4.4 Применить дашборды (US3): `kubectl apply -f k8s/monitoring/grafana-dashboards/`
  (или через Argo CD — задача 5.2). Проверка (сценарий «ConfigMap'ы дашбордов
  созданы»): `kubectl -n monitoring get grafanadashboard -o name | rg -c 'hubble'` → `4`;
  `kubectl -n monitoring get grafanadashboard --no-headers | wc -l` → не меньше
  `35` (28 штатных + 4 Hubble + 3 кастомных; дашборды raspisatr — в
  `dev-raspisatr`, задача 4.7).
- [ ] 4.5 Проверить дашборды в Grafana (сценарии «Дашборды Hubble видны в
  Grafana», «Кастомные дашборды видны в Grafana»):
  `curl -s -u admin:<пароль> 'http://localhost:3000/api/search?type=dash-db&limit=200' | jq -r '.[].uid'`
  → содержит `nuc8-bgp`, `nuc8-network-health`, `nuc8-hardware-health`;
  `curl -s -u admin:<пароль> 'http://localhost:3000/api/search?query=Hubble' | jq -r '.[].title'`
  → не менее 4 дашбордов Hubble. Зафиксировать фактическое число дашбордов
  (ожидаемо 35, без двух из `dev-raspisatr` до задачи 4.7).
- [ ] 4.6 Удалить отработавшие источники дашбордов (US3, сценарий
  «Импорт-скриптов и JSON-файлов дашбордов нет»): убрать
  `k8s/monitoring/import-dashboard.sh`, `k8s/hw-monitoring/import-dashboard.sh`,
  `k8s/monitoring/bgp-dashboard.json`, `k8s/monitoring/network-dashboard.json`,
  `k8s/hw-monitoring/hw-dashboard.json`. Проверка:
  `rg -n 'api/dashboards/db' k8s/` → совпадений нет;
  `ls k8s/monitoring/import-dashboard.sh k8s/hw-monitoring/import-dashboard.sh 2>&1`
  → оба файла отсутствуют. Устаревший слепок `k8s/raspisatr/` (в том числе его
  CM `raspisatr-dashboard`) не трогать — живым стендом raspisatr управляет
  репозиторий raspisatr (`deploy/k8s`), см. design «Context» и «Вне области».
- [ ] 4.7 Кросс-репозиторный шаг (US3, design D7.1, сценарии «Оператор наблюдает
  оба namespace», «Дашборды raspisatr видны в Grafana»): отдельным PR в
  репозитории raspisatr (`git@lab.zaar.be:thefish/raspisatr.git`, `deploy/k8s`)
  добавить по `GrafanaDashboard` CR в `dev-raspisatr` на каждый CM-дашборд
  (`raspisatr-dashboard` → `raspisatr-overview`, `raspisatr-webui-dashboard` →
  `raspisatr-webui`): `spec.allowCrossNamespaceImport: true`,
  `spec.instanceSelector.matchLabels: {dashboards: grafana}`, `spec.configMapRef`
  на свой CM и его ключ, `spec.folder: General`; JSON не дублировать. Окно
  согласовать с владельцем репозитория (до шага два дашборда в Grafana
  отсутствуют — CM и старый PVC сохраняются). Проверка:
  `kubectl -n dev-raspisatr get grafanadashboard -o name | rg -c raspisatr` → `2`;
  `curl -s -u admin:<пароль> 'http://localhost:3000/api/search?query=raspisatr' | jq -r '.[].uid'`
  → `raspisatr-overview`, `raspisatr-webui`;
  `kubectl -n monitoring get deploy grafana-operator -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="WATCH_NAMESPACE")].value}'`
  → `monitoring,dev-raspisatr`.

## 5. Сценарии P3: доступ и GitOps (US4)

- [ ] 5.1 Перевести HTTPRoute'ы на Service оператора (US4, design D8): в
  `k8s/monitoring/monitoring-gateway.yaml` (HTTPRoute `grafana`) и
  `k8s/monitoring/grafana-external-route.yaml` (HTTPRoute `grafana-external`)
  заменить `name: grafana`, `port: 80` на `name: grafana-service`, `port: 3000`;
  обновить комментарии-шапки. Проверка:
  `kubectl apply -f k8s/monitoring/monitoring-gateway.yaml -f k8s/monitoring/grafana-external-route.yaml`
  → `configured`; `kubectl -n monitoring get httproute grafana grafana-external -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.rules[0].backendRefs[0].name}{":"}{.spec.rules[0].backendRefs[0].port}{"\n"}{end}'`
  → оба `grafana-service:3000`.
- [ ] 5.2 Добавить Argo CD Application `grafana` (design D9):
  `apps/grafana/application.yaml` (`source.path: k8s/monitoring`,
  `directory.include: '{grafana.yaml,grafana-dashboards/*.yaml}'`,
  `destination.namespace: monitoring`, синхронизация ручная) и применить
  `kubectl apply -f apps/grafana/application.yaml`; при необходимости
  `argocd app sync homelab-root`. Проверка:
  `kubectl -n argocd get application grafana -o jsonpath='{.status.health.status}{" "}{.status.sync.status}'`
  → `Healthy Synced` после `argocd app sync grafana`.
- [ ] 5.3 Проверить LAN-вход (US4, сценарий «Вход в Grafana из LAN»):
  `curl -sk -o /dev/null -w '%{http_code}' --resolve grafana.homelab.lan:443:192.168.88.212 https://grafana.homelab.lan/login`
  → `200`; `curl -sS -k -o /dev/null -w '%{http_code} %{redirect_url}' https://grafana.homelab.lan/login/generic_oauth`
  → `302` на `https://sso.homelab.rupreht.ru/realms/homelab/protocol/openid-connect/auth`
  с `client_id=grafana`; сертификат — `homelab-ca`.
- [ ] 5.4 Проверить публичный вход и SSO-сценарии (US4; `access/grafana-sso`
  «Пользователь Keycloak входит в Grafana», «Группа grafana-users даёт роль
  Viewer», «Пользователь без групп отклоняется», «Logout ведёт в Keycloak»,
  «/admin Grafana с публичного адреса»): `curl -sS -o /dev/null -w '%{http_code}' https://grafana.homelab.rupreht.ru/login`
  → `200`; `/api/user` без сессии → `401`; `/admin/users` с внешнего хоста →
  `403`; вход `gv-test` через Keycloak → `/api/user` `"login":"gv-test"`,
  `role: Viewer` в `/api/org/users`; logout → `302` на logout Keycloak.
- [ ] 5.5 Проверить, что метрики, алерты и ссылка Source не сломались (US4):
  `kubectl -n monitoring get vmrule --no-headers | rg -c 'operational'`
  → не меньше прежнего числа; `curl -s localhost:8080/api/v1/rules` (port-forward
  `svc/vmalert-ruler 8080:8080`) → все группы `health=ok`;
  `curl -sS -o /dev/null -w '%{http_code}' --resolve grafana.homelab.lan:443:192.168.88.212 'https://grafana.homelab.lan/explore?orgId=1'`
  → `200`.

## 6. Доводка (DoD)

- [ ] 6.1 Обновить `k8s/monitoring/README.md`: новый раздел «Grafana Operator»
  (Файлы, Предварительные требования — Secret `grafana-admin-credentials`,
  Установка — оператор + `Grafana` CR + `helm upgrade monitoring`, Проверка с
  «Ожидаемо: …», Удаление/откат), заменить описания sidecar'ов и
  `import-dashboard.sh` на CR, поправить таблицу «Полезные параметры» (Grafana,
  datasource, дашборды) и «Диагностика» (новые симптомы: `Grafana` CR не
  `Ready`, дашборд `status` с ошибкой, `emptyDir` вместо PVC). Проверка:
  `rg -n 'Grafana Operator|GrafanaDashboard|grafana-service' k8s/monitoring/README.md`
  → есть в разделе установки и проверки.
- [ ] 6.2 Обновить `k8s/hw-monitoring/README.md` (дашборд — `GrafanaDashboard`
  CR в `k8s/monitoring/grafana-dashboards/custom.yaml`, скрипта импорта больше
  нет), `docs/plan.md` (состав Grafana-объектов; дашборды `dev-raspisatr` — в
  репозитории raspisatr) и `docs/versions.md` (пины оператора 5.26.0 + образ по
  дайджесту, журнал проверки с фактическими выводами). `k8s/raspisatr/README.md`
  не трогать — слепок чужого репозитория. Проверка:
  `rg -n 'grafana-operator' docs/versions.md docs/plan.md` → есть.
- [ ] 6.3 Проверить идемпотентность: повторный
  `helm upgrade --install grafana-operator …`, `helm upgrade --install monitoring …`,
  `kubectl apply -f k8s/monitoring/grafana.yaml -f k8s/monitoring/grafana-dashboards/`
  → без изменений (`unchanged`/`configured` без пересоздания подов);
  `argocd app diff grafana` → пусто.
- [ ] 6.4 Проверить откат по design «Откат» (вернуть прежние values и
  маршруты, снять CR и релиз оператора) и зафиксировать результат; после
  проверки вернуть целевое состояние. Проверка:
  `kubectl -n monitoring get statefulset grafana` → снова существует;
  `curl -sk -o /dev/null -w '%{http_code}' --resolve grafana.homelab.lan:443:192.168.88.212 https://grafana.homelab.lan/login`
  → `200`; затем повторно применить целевые манифесты.
- [ ] 6.5 Закрыть чек-лист, `openspec validate grafana-operator --strict` →
  valid, закоммитить в ветку `feat/grafana-operator`, запушить и открыть PR в
  `main`.

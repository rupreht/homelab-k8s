# Tasks

## 1. Подготовка

- [x] 1.1 Проверить предусловия: `kubectl get node nuc3 -o
  jsonpath='{.spec.taints}'` → `dedicated=blocked:NoSchedule`; `kubectl get ns
  valkey --ignore-not-found` → пусто; `kubectl get crd valkeys.hyperspike.io
  --ignore-not-found` → пусто; `kubectl get ns dev-demo --ignore-not-found` →
  пусто; `kubectl get clusterrole valkey-editor --ignore-not-found` → пусто
  (трассировка: D2, D3, US1–US3). **Выполнено** 23.12.2026: все условия
  выполнены (taint `[{"effect":"NoSchedule","key":"dedicated","value":"blocked"}]`,
  объектов не было).
- [x] 1.2 Зарегистрировать пины в `docs/versions.md` (раздел 1 «Пины» и журнал
  проверок): чарт `valkey-operator` 0.6.0 (tgz sha256 `0b22a3ad…`), оператор
  `ghcr.io/hyperspike/valkey-operator:v0.6.0` (`sha256:409fd56d…`), Valkey
  `ghcr.io/hyperspike/valkey:9.2.1` (`sha256:5c008379…`), экспортёр
  `ghcr.io/hyperspike/valkey-sidecar:v0.0.51` (`sha256:54bf27d1…`) — источники
  из design.md D10. Проверка: `rg -n "valkey-operator|hyperspike" docs/versions.md`
  → 4 строки с дайджестами (трассировка: D10). **Выполнено**: строка в таблице
  «Пины» + запись журнала «2026-12-23 — Самообслуживание Valkey».

## 2. Поставка и оператор (US1)

- [x] 2.1 Добавить в `images/common/images.list` три образа с дайджестами из
  D10 (секция `# --- Valkey (openspec/changes/valkey-cache-operator) ---`).
  Проверка: `rg -c "hyperspike" images/common/images.list` → `3` (трассировка: D10).
  **Выполнено**: 3 образа, `rg -c` → 3.
- [x] 2.2 Скопировать образы в приватный registry (дайджест сохраняется):
  `crane copy ghcr.io/hyperspike/valkey-operator:v0.6.0
  192.168.88.210:5000/hyperspike/valkey-operator:v0.6.0` (и так же `valkey:9.2.1`,
  `valkey-sidecar:v0.0.51`). Проверка: `crane digest
  192.168.88.210:5000/hyperspike/valkey-operator:v0.6.0` → `sha256:409fd56d…`,
  `…hyperspike/valkey:v9.2.1` → `sha256:5c008379…`, `…valkey-sidecar:v0.0.51`
  → `sha256:54bf27d1…` (трассировка: D10). **Выполнено**: `crane copy` **без**
  `--platform` (с `--platform linux/amd64` дайджест меняется: 1f7aa234…/216549e6…);
  дайджесты совпали с пинами (409fd56d…, 5c008379…, 54bf27d1…).
- [x] 2.3 Добавить чарт в офлайн-набор: `images/onprem/build.sh`
  (`CHART_VALKEY_OPERATOR="https://github.com/hyperspike/valkey-operator/releases/download/v0.6.0/valkey-operator-0.6.0.tgz"`
  и скачивание в `${ASSETS}/charts/valkey-operator-0.6.0.tgz`),
  `images/cloud/scripts/05-assets.sh` (`CHARTS` + строка в таблице README).
  Проверка: `bash -n images/onprem/build.sh images/cloud/scripts/05-assets.sh`
  → без вывода; `sha256sum <assets>/charts/valkey-operator-0.6.0.tgz` →
  `0b22a3ad9716198aeb516ecc30faef636a159eb6fb0bab4b5aee44e93361eff9` (трассировка: D10).
  **Выполнено**: `bash -n` без вывода, sha256 скачанного tgz совпал; на нодах
  `/opt/offline/charts/valkey-operator-0.6.0.tgz` появится со следующей сборкой
  образа (сейчас оператор установлен локальным tgz из `/tmp`).
- [x] 2.4 Создать `k8s/valkey/operator-values.yaml`: образ менеджера
  `192.168.88.210:5000/hyperspike/valkey-operator` тег `v0.6.0`,
  `config.valkeyImage`/`config.exporterImage` — ссылки на приватный registry с
  дайджестами, `monitoring.enabled: true`, `monitoring.labels.release: monitoring`,
  ресурсы менеджера (requests `10m`/`64Mi`, limits `500m`/`128Mi`),
  `watchNamespaces: []`. Проверка: `helm template valkey-operator
  <chart>/valkey-operator-0.6.0.tgz -n valkey-operator-system -f
  k8s/valkey/operator-values.yaml | rg -n "image:|release:|valkeyImage|exporterImage"`
  → образ из `192.168.88.210:5000/hyperspike/valkey-operator:v0.6.0`, метка
  `release: monitoring` у ServiceMonitor и PrometheusRule (трассировка: D1, D6, D10).
  **Выполнено**: `helm template` рендерит образ `192.168.88.210:5000/hyperspike/valkey-operator:v0.6.0`,
  `valkeyImage`/`exporterImage` с дайджестами, `release: monitoring` у
  ServiceMonitor (строка 940) и PrometheusRule (1049).
- [x] 2.5 Установить оператор (идемпотентно):
  `helm upgrade --install valkey-operator /opt/offline/charts/valkey-operator-0.6.0.tgz
  --namespace valkey-operator-system --create-namespace --version 0.6.0 -f
  k8s/valkey/operator-values.yaml` (в сети с интернетом — путь к скачанному tgz).
  Проверка (сценарий US1 «Оператор запущен образом из закрытого контура»):
  `kubectl -n valkey-operator-system get deploy valkey-operator-controller-manager
  -o jsonpath='{.spec.template.spec.containers[0].image}'` → образ из
  `192.168.88.210:5000/hyperspike/valkey-operator:v0.6.0`; `kubectl -n
  valkey-operator-system get pods` → `Running`, `Ready 1/1`; `kubectl get crd -o
  name | rg hyperspike.io` → 6 CRD (`valkeys`, `valkeyusers`, `valkeybackups`,
  `valkeyglobals`, `valkeyscheduledbackups`, `valkeystreamgroups`)
  (трассировка: US1). **Выполнено**: образ
  `192.168.88.210:5000/hyperspike/valkey-operator:v0.6.0`, под
  `valkey-operator-controller-manager-674956bd5f-6lxvq 1/1 Running`, 6 CRD
  `*.hyperspike.io`; ставилось `helm upgrade --install` из `/tmp/vk.tgz`.
- [x] 2.6 Проверить идемпотентность Helm: зафиксировать UID пода менеджера
  (`kubectl -n valkey-operator-system get pods -o
  jsonpath='{.items[0].metadata.uid}'`), повторить шаг 2.5, снова прочитать UID.
  Проверка: UID совпадает, под не перезапускался (трассировка: US9).
  **Выполнено**: UID `17ab0aef-db83-47a9-bd97-28bd42781a34` до и после
  (REVISION 1 → 2, под тот же).

## 3. Самообслуживание, RBAC и метрики оператора (US2, US3, US8)

- [x] 3.1 Создать `k8s/valkey/rbac.yaml`: aggregated `ClusterRole
  valkey-editor` (метка `rbac.authorization.k8s.io/aggregate-to-edit: "true"`,
  правила `apiGroups: [hyperspike.io]`, `resources: [valkeys, valkeyusers]`,
  `verbs: ["*"]`) и применить `kubectl apply -f k8s/valkey/rbac.yaml`.
  Проверка: `kubectl get clusterrole valkey-editor -o
  jsonpath='{.metadata.labels.rbac\.authorization\.k8s\.io/aggregate-to-edit}'`
  → `true` (трассировка: US3, D3). **Выполнено**: `ClusterRole valkey-editor`
  создан, метка `true`.
- [x] 3.2 Создать `k8s/valkey/metrics-rbac.yaml`: `ClusterRoleBinding
  valkey-operator-metrics-reader` (`roleRef: ClusterRole
  valkey-operator-metrics-reader`, subject — ServiceAccount `vmagent-scraper`,
  namespace `monitoring`) и применить. Проверка: `kubectl get
  clusterrolebinding valkey-operator-metrics-reader -o
  jsonpath='{.subjects[0].namespace}{"/"}{.subjects[0].name}{" → "}{.roleRef.name}'`
  → `monitoring/vmagent-scraper → valkey-operator-metrics-reader` (трассировка: US8, D6).
  **Выполнено**: binding создан, вывод совпал.
- [x] 3.3 Подготовить временный тенантский namespace: `k8s/access/tenant.sh demo`
  → `kubectl get ns dev-demo -o
  jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}'` =
  `restricted`; проверить US3 «Тенант может создать Valkey и ValkeyUser в своём
  namespace»: `kubectl auth can-i create valkeys.hyperspike.io -n dev-demo
  --as=alice --as-group=k8s-dev-demo` → `yes`, `kubectl auth can-i delete
  valkeyusers.hyperspike.io -n dev-demo --as=alice --as-group=k8s-dev-demo` →
  `yes`; US3 «Чужой namespace и админские CRD закрыты»: `… -n monitoring …` →
  `no`, `kubectl auth can-i create valkeybackups.hyperspike.io -n dev-demo
  --as=alice --as-group=k8s-dev-demo` → `no` (трассировка: US3, D3, D7).
  **Выполнено**: `dev-demo` создан (`restricted`), can-i: `yes`, `yes`, `no`, `no`.
- [x] 3.4 Проверить US2: `kubectl -n valkey-operator-system get deploy
  valkey-operator-controller-manager -o
  jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="WATCH_NAMESPACE")].value}'`
  → пусто; `kubectl get clusterrole valkey-operator-manager-role -o name`
  существует; `kubectl get ns valkey --ignore-not-found` → пусто;
  `kubectl get valkey -A` → пусто (трассировка: US2, D2). **Выполнено**:
  WATCH_NAMESPACE пуст, `ClusterRole valkey-operator-manager-role` есть, ns
  `valkey` нет, `Valkey` в кластере до применения примера — `No resources found`.
- [x] 3.5 Проверить US8 (часть оператора): `kubectl -n valkey-operator-system get
  servicemonitor,prometheusrule -l release=monitoring` → 2 объекта; `kubectl get
  vmservicescrapes,vmrules -A -o name | rg valkey` → есть
  `VMServiceScrape`/`VMRule` с `valkey-operator` (конвертер создаёт их в том же
  namespace `valkey-operator-system`); `kubectl -n monitoring
  port-forward svc/vmselect-metrics 8481:8481` и `curl -s -G --data-urlencode
  'query=up{namespace="valkey-operator-system"}' …` → `up = 1`; `curl -s
  http://127.0.0.1:8080/api/v1/rules | jq -r '.data.groups[].name' | sort -u`
  (port-forward `svc/vmalert-ruler 8080:8080`) → группы `valkey-operator.valkeys`
  и `valkey-operator.operator` (трассировка: US8, D6). **Выполнено**:
  ServiceMonitor + PrometheusRule с `release=monitoring`, оба сконвертированы
  (`vmservicescrape`/`vmrule` `valkey-operator-*`), `up{namespace="valkey-operator-system"}=1`
  (job `valkey-operator-controller-manager-metrics-service`), группы правил в VMAlert есть.

## 4. Пример Valkey и ValkeyUser (US4–US8)

- [x] 4.1 Создать `k8s/valkey/examples/valkey.yaml` по design.md D4 (без
  `metadata.namespace`): `standalone: true`, `image`/`exporterImage` из
  приватного registry с дайджестами, `affinity.nodeAffinity`
  `kubernetes.io/hostname In [nuc1, nuc2]`, `resources` `100m/256Mi` →
  `500m/512Mi`, `exporterResources` `20m/32Mi` → `100m/64Mi`, `extraConfig` —
  строка `valkey.conf` (`maxmemory 384mb`, `maxmemory-policy noeviction`),
  `persistence.mode: rdb+aof`, `storage` PVC 1Gi `topolvm-thin-retain`,
  `persistentVolumeClaimRetentionPolicy: {whenDeleted: Retain, whenScaled: Retain}`,
  `networkPolicy` (Cilium, `clients` не задаётся, `metrics` — ns `monitoring`),
  `prometheus: true`, `serviceMonitor: true`, `prometheusLabels: {release:
  monitoring}`, без `volumePermissions`. Проверка: `kubectl -n dev-demo apply
  --dry-run=server -f k8s/valkey/examples/valkey.yaml` → `valkey.hyperspike.io/valkey
  created (server dry run)` (трассировка: US4, D4, D7). **Выполнено**: dry-run
  server чистый (по ходу поправлено: `extraConfig` — строка, а не map; юниты
  памяти Valkey — `384mb`, не `384Mi`).
- [x] 4.2 Применить пример в `dev-demo`: `kubectl -n dev-demo apply -f
  k8s/valkey/examples/valkey.yaml` и `kubectl -n dev-demo wait valkey/valkey
  --for=jsonpath='{.status.ready}'=true --timeout=10m`. Проверка (сценарий US4
  «Пример применяется в namespace тенанта и становится готовым»): `kubectl -n
  dev-demo get pod valkey-0` → `Running`, `Ready 2/2`; `kubectl -n dev-demo get
  pvc` → `Bound`, `topolvm-thin-retain`, `1Gi` (трассировка: US4, D2, D7).
  **Выполнено**: `valkey.hyperspike.io/valkey` → `ready=true`; под `valkey-0
  2/2 Running`; PVC `valkey-data-valkey-0 Bound topolvm-thin-retain 1Gi`.
- [x] 4.3 Проверить сценарий US4 «Под проходит restricted Pod Security и квоты,
  не попадает на nuc3»: `kubectl -n dev-demo get pod valkey-0 -o
  jsonpath='{.spec.containers[*].resources}{"\n"}{.spec.nodeName}{"\n"}{.spec.initContainers}'`
  → у `valkey` и `metrics` есть requests/limits, `nodeName` — `nuc1`/`nuc2`,
  `initContainers` пуст (нет `volume-permissions`) (трассировка: US4, D7).
  **Выполнено**: `valkey` requests `100m/256Mi` limits `500m/512Mi`;
  `metrics` requests `20m/32Mi` limits `100m/64Mi`; node `nuc2`; `initContainers` пуст.
- [x] 4.4 Проверить US5 «Аутентификация обязательна, пароль только в Secret»:
  `kubectl -n dev-demo exec valkey-0 -c valkey -- env -u REDISCLI_AUTH -u
  VALKEY_PASSWORD valkey-cli PING` → `NOAUTH Authentication required.`;
  `kubectl -n dev-demo get secret valkey -o jsonpath='{.data.password}' | base64
  -d` → 16 символов, `PING` с ней → `PONG`; `rg -n -i 'password|secret'
  k8s/valkey/` → только ссылки на Secret/placeholder'ы (трассировка: US5, D5).
  **Выполнено**: без пароля — `NOAUTH Authentication required.`; пароль из
  Secret — 16 символов, `PING` → `PONG`; в `k8s/valkey/` паролей нет.
- [x] 4.5 Проверить US4 «Данные лежат на PVC TopoLVM и переживают удаление
  пода»: `CONFIG GET appendonly` → `yes`; `SET persist:probe 1`; `kubectl -n
  dev-demo delete pod valkey-0`; дождаться `Ready`; `GET persist:probe` → `"1"`
  (трассировка: US4, D4). **Выполнено**: `appendonly yes`, после удаления пода
  (новый под `2/2 Running`) `GET persist:probe` → `1`.
- [x] 4.6 Проверить US7 «Сетевые ограничения Cilium»: `kubectl -n dev-demo get
  ciliumnetworkpolicies.cilium.io valkey -o yaml` → порт `6379` с
  `namespaceSelector`-семантикой своего namespace (пустой селектор) и поды
  оператора, порт `9121` — namespace `monitoring`; из пода `keycloak`
  (`busybox:1.38.0`, `nc -z -w 5 valkey.dev-demo.svc 6379`) → отказ (`rc=1`);
  `kubectl -n dev-demo get svc valkey -o
  jsonpath='{.spec.type}{" "}{.status.loadBalancer.ingress}'` → `ClusterIP` и
  пусто; `kubectl -n dev-demo get gateway,httproute` → пусто (трассировка: US7, D4).
  **Выполнено**: CNP `valkey` VALID, ingress: свои поды 6379/16379, оператор
  6379, пустой селектор (свой namespace) 6379, monitoring 9121; из keycloak
  `foreign_rc=1`; svc `ClusterIP`, Gateway/HTTPRoute нет.
- [x] 4.7 Создать `k8s/valkey/examples/valkeyuser.yaml` (`ValkeyUser` `app-user`,
  `valkeyRef.name: valkey`, `keys: ["app:*"]`, `commands: ["+@read", "+@write",
  "-@dangerous"]`), применить `kubectl -n dev-demo apply -f
  k8s/valkey/examples/valkeyuser.yaml`. Проверка (US6): `kubectl -n dev-demo get
  valkeyuser app-user -o
  jsonpath='{.status.conditions[?(@.type=="Ready")].status}'` → `True`; `kubectl
  -n dev-demo get secret app-user-valkey-user -o jsonpath='{.data}'` содержит
  `username`, `password`, `host`, `port`, `uri`; `valkey-cli -u "$URI" SET app:1
  x` → `OK`, `valkey-cli -u "$URI" SET other:1 x` → `NOPERM` (трассировка: US6, D5).
  **Выполнено**: `Ready=True` (через ~40 с: ACL-файл доезжает до пода), Secret
  с 5 ключами, `SET app:1` → `OK`, `SET other:1` → `NOPERM No permissions to access a key`.
- [x] 4.8 Проверить US8 «Метрики инстанса и оператора собираются»: `kubectl -n
  monitoring port-forward svc/vmselect-metrics 8481:8481` и `curl -s -G
  --data-urlencode 'query=valkey_cluster_ready{namespace="dev-demo",name="valkey"}'
  …` → значение `1`; `kubectl get servicemonitor,vmservicescrapes -A -o name |
  rg valkey` → ServiceMonitor инстанса (`valkey`) и оператора сконвертированы
  (трассировка: US8, D6). **Выполнено**: `valkey_cluster_ready{namespace="dev-demo",name="valkey"}=1`,
  `valkey_cluster_available=1`, `up{namespace="dev-demo"}=1` (endpoint
  `valkey-metrics:9121`), `vmservicescrape valkey` есть.

## 5. Идемпотентность и удаление (US9)

- [x] 5.1 Проверить US9 «Повторное применение не перезапускает оператор и
  инстанс»: зафиксировать UID пода менеджера и `kubectl -n dev-demo get pod
  valkey-0 -o jsonpath='{.metadata.uid}'`, повторить `helm upgrade --install`
  (шаг 2.5) и `kubectl -n dev-demo apply -f k8s/valkey/examples/valkey.yaml`,
  снова прочитать UID. Проверка: оба UID совпадают, `kubectl -n dev-demo get
  valkey valkey -o jsonpath='{.status.ready}'` = `true` (трассировка: US9).
  **Выполнено**: UID менеджера `17ab0aef-…` и пода `722aafde-…` совпали,
  `apply` → `unchanged`, `ready=true`.
- [x] 5.2 Проверить US9 «Удаление оператора оставляет CRD и CR»: `helm uninstall
  valkey-operator -n valkey-operator-system` → `kubectl get crd valkeys.hyperspike.io
  -o name` существует, `kubectl -n dev-demo get valkey valkey` существует, под
  `valkey-0` продолжает работать (`PING` с паролем → `PONG`); затем вернуть
  оператор: `helm upgrade --install` (шаг 2.5) → `status.ready` = `true`
  (трассировка: US9, «Порядок применения и откат»). **Выполнено**: после
  `helm uninstall` CRD и `valkey/valkey` на месте, `PING` → `PONG`; повторная
  установка — под менеджера `1/1 Running`, `ready=true`.
- [x] 5.3 Проверить US9 «Удаление инстанса сохраняет PVC»: `kubectl -n dev-demo
  delete valkey valkey` → `kubectl -n dev-demo get pvc` показывает PVC в
  `Bound` (политика `Retain`), Secret'ы и StatefulSet удалены (трассировка: US9, D4).
  **Выполнено**: PVC `valkey-data-valkey-0 Bound 1Gi`; StatefulSet, Service,
  CNP и Secret'ы `valkey*` удалены; остался `secret/app-user-valkey-user` (CR
  `ValkeyUser` жив).
- [x] 5.4 Убрать демо-стенд: `kubectl -n dev-demo delete pvc -l
  app.kubernetes.io/instance=valkey`, удалить оставшиеся PV демо (`kubectl get
  pv | rg dev-demo` → `kubectl delete pv <имя>`), `kubectl delete ns dev-demo`.
  Проверка: `kubectl get ns dev-demo --ignore-not-found` → пусто, `kubectl get
  pv | rg dev-demo` → пусто (в кластере не остаётся демо-объектов; оператор и
  RBAC остаются установленными) (трассировка: DoD). **Выполнено**: PV
  `pvc-5f99a4dc-…` (Released) и ns `dev-demo` удалены; `Valkey`/`ValkeyUser` в
  кластере — `No resources found`. Примечание: LV `pvc-5f99a4dc-…` на `nuc2`
  (TopoLVM, `Retain`) может остаться — снять `lvremove` на ноде при доступе
  (SSH с этой машины недоступен); в README шаг «Удаление» это описано.

## 6. Доводка

- [x] 6.1 `k8s/valkey/README.md` по шаблону `.clinerules/IaC.md`: разделы
  «Файлы», «Схема», «Предварительные требования», «Установка» (порядок: Helm
  оператора → `kubectl apply` rbac.yaml и metrics-rbac.yaml; компонент вне
  GitOps), «Как заказать Valkey» (`kubectl -n <ns> apply -f
  examples/valkey.yaml`, как открыть доступ из другого namespace), «Как выдать
  Valkey приложению» (`ValkeyUser`, перенос Secret в namespace потребителя),
  «Проверка» с фактическими выводами и «Ожидаемо: …», «Полезные параметры»
  (ресурсы, `maxmemory`, персистентность, `nodeAffinity`), «Диагностика»,
  «Удаление» с остающимися PVC и CRD. Проверка: `rg -n "Ожидаемо|Удаление|Как
  заказать|Как выдать" k8s/valkey/README.md` → все разделы на месте
  (трассировка: DoD). **Выполнено**: README создан с фактическими выводами.
- [x] 6.2 Обновить `docs/plan.md`: «Текущее состояние» (Valkey-оператор 0.6.0 /
  Valkey 9.2.1 в `valkey-operator-system`, самообслуживание через `edit`,
  платформенного инстанса нет), «Что развёрнуто» (строка компонента Valkey со
  ссылкой на `k8s/valkey/README.md`), «Ключевые решения» при необходимости.
  Проверка: `rg -n "Valkey|valkey" docs/plan.md` → строки в таблицах состояния.
  **Выполнено**: абзац «Самообслуживание Valkey (23.12.2026)» + строка таблицы
  «Что развёрнуто», в заголовок таблицы добавлена дата Valkey.
- [x] 6.3 Обновить `docs/versions.md`: пины (шаг 1.2) и запись в журнале
  проверок от даты фактической установки. Проверка: `rg -n "valkey"
  docs/versions.md` → таблица пинов + журнал. **Выполнено**: строка пинов +
  запись журнала 2026-12-23 с фактическими результатами проверки.
- [x] 6.4 Проверить `openspec validate --all --strict` → без ошибок; закрыть
  чекбоксы `tasks.md`; зафиксировать фактические выводы Scenario в README.
  **Выполнено**: `openspec validate valkey-cache-operator --strict` → valid,
  чекбоксы закрыты, выводы — в README.

## Workflow follow-up

- Архивация change: `openspec archive valkey-cache-operator` — обновляет
  `openspec/specs/cluster/valkey-operator/spec.md` и переносит change в
  `openspec/changes/archive/`.
- Коммит и Pull Request в `main` (ветка `docs/valkey-cache-operator`).

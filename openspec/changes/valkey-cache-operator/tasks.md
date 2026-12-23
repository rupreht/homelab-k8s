# Tasks

## 1. Подготовка

- [ ] 1.1 Проверить предусловия кластера: `kubectl get node nuc3 -o
  jsonpath='{.spec.taints}'` → `dedicated=blocked:NoSchedule`; `kubectl -n valkey
  get all` → namespace отсутствует (или пуст); `kubectl get crd valkeys.hyperspike.io`
  → `NotFound` (оператор ещё не установлен); `kubectl get ns monitoring -o
  jsonpath='{.metadata.labels.app\.kubernetes\.io/part-of}'` → `homelab`
  (трассировка: D3, D6, R6–R7).
- [ ] 1.2 Зарегистрировать пины в `docs/versions.md` (раздел 1 «Пины» и журнал
  проверок): чарт `valkey-operator` 0.6.0 (tgz sha256 `0b22a3ad…`), оператор
  `ghcr.io/hyperspike/valkey-operator:v0.6.0` (`sha256:409fd56d…`), Valkey
  `ghcr.io/hyperspike/valkey:9.2.1` (`sha256:5c008379…`), экспортёр
  `ghcr.io/hyperspike/valkey-sidecar:v0.0.51` (`sha256:54bf27d1…`) — источники
  из design.md D10. Проверка: `rg -n "valkey-operator|hyperspike" docs/versions.md`
  → 4 строки с дайджестами (трассировка: D10).

## 2. Поставка и оператор (US1)

- [ ] 2.1 Добавить в `images/common/images.list` три образа с дайджестами из
  D10 (секция `# --- Valkey (openspec/changes/valkey-cache-operator) ---`).
  Проверка: `rg -c "hyperspike" images/common/images.list` → `3` (трассировка: D10).
- [ ] 2.2 Скопировать образы в приватный registry (дайджест сохраняется):
  `crane copy ghcr.io/hyperspike/valkey-operator:v0.6.0
  192.168.88.210:5000/hyperspike/valkey-operator:v0.6.0` (и так же `valkey:9.2.1`,
  `valkey-sidecar:v0.0.51`). Проверка: `crane digest
  192.168.88.210:5000/hyperspike/valkey-operator:v0.6.0` → `sha256:409fd56d…`,
  `…hyperspike/valkey:v9.2.1` → `sha256:5c008379…`, `…valkey-sidecar:v0.0.51`
  → `sha256:54bf27d1…` (трассировка: D10).
- [ ] 2.3 Добавить чарт в офлайн-набор: `images/onprem/build.sh`
  (`CHART_VALKEY_OPERATOR="https://github.com/hyperspike/valkey-operator/releases/download/v0.6.0/valkey-operator-0.6.0.tgz"`
  и скачивание в `${ASSETS}/charts/valkey-operator-0.6.0.tgz`),
  `images/cloud/scripts/05-assets.sh` (`CHARTS` + строка в таблице README).
  Проверка: `bash -n images/onprem/build.sh images/cloud/scripts/05-assets.sh`
  → без вывода; `sha256sum <assets>/charts/valkey-operator-0.6.0.tgz` →
  `0b22a3ad9716198aeb516ecc30faef636a159eb6fb0bab4b5aee44e93361eff9` (трассировка: D10).
- [ ] 2.4 Создать `k8s/valkey/operator-values.yaml`: образ менеджера
  `192.168.88.210:5000/hyperspike/valkey-operator` тег `v0.6.0`,
  `config.valkeyImage`/`config.exporterImage` — ссылки на приватный registry с
  дайджестами, `monitoring.enabled: true`, `monitoring.labels.release: monitoring`,
  ресурсы менеджера (requests `10m`/`64Mi`, limits `500m`/`128Mi`),
  `watchNamespaces: []`. Проверка: `helm template valkey-operator
  <chart>/valkey-operator-0.6.0.tgz -n valkey-operator-system -f
  k8s/valkey/operator-values.yaml | rg -n "image:|release:|valkeyImage|exporterImage"`
  → образ из `192.168.88.210:5000/hyperspike/valkey-operator:v0.6.0`, метка
  `release: monitoring` у ServiceMonitor и PrometheusRule (трассировка: D1, D7, D10).
- [ ] 2.5 Установить оператор (идемпотентно):
  `helm upgrade --install valkey-operator /opt/offline/charts/valkey-operator-0.6.0.tgz
  --namespace valkey-operator-system --create-namespace --version 0.6.0 -f
  k8s/valkey/operator-values.yaml` (в сети с интернетом — путь к скачанному tgz).
  Проверка (сценарий «Оператор запущен образом из закрытого контура»):
  `kubectl -n valkey-operator-system get deploy valkey-operator-controller-manager
  -o jsonpath='{.spec.template.spec.containers[0].image}'` → образ из
  `192.168.88.210:5000/hyperspike/valkey-operator:v0.6.0`; `kubectl -n
  valkey-operator-system get pods` → `Running`, `Ready 1/1`; `kubectl get crd
  valkeys.hyperspike.io valkeyusers.hyperspike.io -o name` → оба CRD
  (трассировка: US1, D1).
- [ ] 2.6 Проверить идемпотентность Helm: зафиксировать UID пода менеджера
  (`kubectl -n valkey-operator-system get pods -o
  jsonpath='{.items[0].metadata.uid}'`), повторить шаг 2.5, снова прочитать UID.
  Проверка: UID совпадает, под не перезапускался (трассировка: US9).

## 3. Метрики оператора (US7)

- [ ] 3.1 Создать `k8s/valkey/metrics-rbac.yaml`: `ClusterRoleBinding
  valkey-operator-metrics-reader` (`roleRef: ClusterRole
  valkey-operator-metrics-reader`, subject — ServiceAccount `vmagent-scraper`,
  namespace `monitoring`). Применить: `kubectl apply -f k8s/valkey/metrics-rbac.yaml`.
  Проверка: `kubectl get clusterrolebinding valkey-operator-metrics-reader -o
  jsonpath='{.subjects[0].namespace}{"/"}{.subjects[0].name}{" → "}{.roleRef.name}'`
  → `monitoring/vmagent-scraper → valkey-operator-metrics-reader` (трассировка: D7, US7).
- [ ] 3.2 Проверить, что ServiceMonitor и PrometheusRule оператора подхвачены:
  `kubectl -n valkey-operator-system get servicemonitor,prometheusrule -l
  release=monitoring` → 2 объекта; `kubectl -n monitoring get
  vmservicescrapes,vmrules -o name | rg valkey` → есть `VMServiceScrape` и
  `VMRule` с `valkey-operator` в имени (трассировка: US7, D7).

## 4. Namespace и инстанс Valkey (US2, US3, US4, US6)

- [ ] 4.1 Создать `k8s/valkey/namespace.yaml` (Namespace `valkey`, метка
  `app.kubernetes.io/part-of: homelab`) и применить `kubectl apply -f
  k8s/valkey/namespace.yaml`. Проверка: `kubectl get ns valkey -o
  jsonpath='{.metadata.labels.app\.kubernetes\.io/part-of}'` → `homelab`
  (трассировка: D6, D8).
- [ ] 4.2 Создать `k8s/valkey/valkey.yaml` (CR `Valkey` `valkey`, ns `valkey`)
  по design.md D2–D7: `standalone: true`, `image` и `exporterImage` — приватный
  registry с дайджестами, `nodeAffinity` `kubernetes.io/hostname In [nuc1, nuc2]`,
  `resources` Valkey `100m/256Mi` → `500m/512Mi`, `exporterResources`
  `20m/32Mi` → `100m/64Mi`, `extraConfig: {maxmemory: 384Mi,
  maxmemory-policy: noeviction}`, `persistence.mode: rdb+aof`,
  `storage` PVC 1Gi `topolvm-thin-retain`,
  `persistentVolumeClaimRetentionPolicy: {whenDeleted: Retain, whenScaled: Retain}`,
  `networkPolicy` (Cilium, clients — `app.kubernetes.io/part-of: homelab`,
  metrics — ns `monitoring`), `prometheus: true`, `serviceMonitor: true`,
  `prometheusLabels: {release: monitoring}`. Применить и дождаться готовности:
  `kubectl -n valkey wait valkey/valkey --for=jsonpath='{.status.ready}'=true
  --timeout=10m`. Проверка: команда завершилась без ошибки, `kubectl -n valkey
  get pod valkey-0` → `Running`, `Ready 2/2` (valkey + экспортёр) (трассировка: D2–D7).
- [ ] 4.3 Проверить сценарии US2 «Инстанс готов и отвечает по сети кластера»,
  «Cluster mode выключен», «Наружу не публикуется»:
  `PASSWORD=$(kubectl -n valkey get secret valkey -o jsonpath='{.data.password}' | base64 -d)`;
  из пода namespace `registry`
  `valkey-cli -h valkey.valkey.svc -p 6379 -a "$PASSWORD" --no-auth-warning PING`
  → `PONG`; `kubectl -n valkey exec valkey-0 -c valkey -- valkey-cli -a
  "$PASSWORD" --no-auth-warning CLUSTER INFO` → `cluster_enabled:0`;
  `kubectl -n valkey get svc valkey -o jsonpath='{.spec.type}{" "}{.status.loadBalancer.ingress}'`
  → `ClusterIP` и пусто; `kubectl -n valkey get gateway,httproute` → пусто.
  **Выполнено**: фактические выводы — в README (трассировка: US2).
- [ ] 4.4 Проверить сценарии US3 «PVC создан и привязан», «Персистентность
  включена и данные переживают удаление пода», «Под не попадает на nuc3»:
  `kubectl -n valkey get pvc -o custom-columns='NAME:.metadata.name,SC:.spec.storageClassName,SIZE:.spec.resources.requests.storage,STATUS:.status.phase'`
  → `Bound`, `topolvm-thin-retain`, `1Gi`; `CONFIG GET appendonly` → `yes`;
  `SET persist:probe 1`, `kubectl -n valkey delete pod valkey-0`, после `Ready`
  `GET persist:probe` → `"1"`; `kubectl -n valkey get pod -l
  app.kubernetes.io/instance=valkey -o jsonpath='{.items[0].spec.nodeName}'`
  → `nuc1` или `nuc2` (трассировка: US3, D3–D4).
- [ ] 4.5 Проверить сценарии US4 «Без пароля команды отклоняются», «Пароль
  берётся из Secret и работает», «В манифестах репозитория нет паролей»:
  `kubectl -n valkey exec valkey-0 -c valkey -- valkey-cli PING` → `NOAUTH`;
  `kubectl -n valkey get secret valkey -o jsonpath='{.data.password}' | base64 -d`
  → непустая строка, `PING` с ней → `PONG`; `rg -n -i 'password|secret'
  k8s/valkey/` → только ссылки на Secret/placeholder'ы (трассировка: US4, D5).
- [ ] 4.6 Проверить сценарии US6 «Политика создана с нужными селекторами»,
  «Посторонний namespace не подключается»: `kubectl -n valkey get
  ciliumnetworkpolicies.cilium.io valkey -o yaml` → порт `6379` с
  `namespaceSelector.matchLabels.app\.kubernetes\.io/part-of: homelab` и порт
  `9121` с namespace `monitoring`; из пода `keycloak`
  `valkey-cli -h valkey.valkey.svc -p 6379 -a "$PASSWORD" --no-auth-warning PING`
  → timeout/отказ (не `PONG`); из пода `registry` → `PONG` (трассировка: US6, D6).

## 5. ACL-пользователь на приложение (US5)

- [ ] 5.1 Создать временный `ValkeyUser` `demo-app` в ns `valkey` (`keys:
  ["demo:*"]`, `commands: ["+@read", "+@write", "-@dangerous"]`) и проверить
  сценарий US5: `kubectl -n valkey get valkeyuser demo-app -o
  jsonpath='{.status.ready}'` → `true`; `kubectl -n valkey get secret
  demo-app-valkey-user -o jsonpath='{.data}'` содержит `username`, `password`,
  `host`, `port`, `uri`; `valkey-cli -u "$URI" SET demo:1 x` → `OK`, `SET other:1
  x` → `NOPERM` (трассировка: US5, D5).
- [ ] 5.2 Удалить демонстрационный объект (`kubectl -n valkey delete valkeyuser
  demo-app`) — в git пример не коммитится; проверка: `kubectl -n valkey get
  valkeyuser,secret demo-app-valkey-user` → `NotFound` (трассировка: D5).
  Пример «как выдать Valkey приложению» (ValkeyUser + перенос Secret в
  namespace потребителя) — в README (шаг 9.1).

## 6. Метрики инстанса и алерты (US7)

- [ ] 6.1 Проверить сценарий US7 «Метрики инстанса собираются»: `kubectl -n
  monitoring port-forward svc/vmselect-metrics 8481:8481` и
  `curl -s 'http://127.0.0.1:8481/select/0/prometheus/api/v1/query?query=valkey_cluster_ready{namespace="valkey",name="valkey"}'`
  → значение `1`; `…?query=up{namespace="valkey-operator-system"}==1` → хотя бы
  один результат; `kubectl -n monitoring get vmservicescrapes -o name | rg
  valkey` → ServiceMonitor Valkey и оператора (трассировка: US7, D7).
- [ ] 6.2 Проверить сценарий US7 «Правила алертов загружены в VMAlert»:
  `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080` и
  `curl -s http://127.0.0.1:8080/api/v1/rules | jq -r '.data.groups[].name' |
  sort -u` → присутствуют `valkey-operator.valkeys` и `valkey-operator.operator`;
  `curl -s --resolve alertmanager.homelab.lan:443:192.168.88.212
  https://alertmanager.homelab.lan/api/v2/alerts` → нет активных алертов
  `ValkeyUnavailable`/`ValkeyOperatorDown` (трассировка: US7).

## 7. GitOps (US8)

- [ ] 7.1 Создать `apps/valkey/application.yaml`: Application `valkey`
  (namespace `argocd`, project `homelab`, `source.repoURL
  https://github.com/rupreht/homelab-k8s.git`, `targetRevision: main`, `path:
  k8s/valkey`, `destination.namespace: valkey`, без `syncPolicy`), применить
  `kubectl apply -f apps/valkey/application.yaml` и синхронизировать `argocd app
  sync valkey`. Проверка: `kubectl -n argocd get application valkey -o
  jsonpath='{.status.sync.status}{" "}{.status.health.status}'` → `Synced
  Healthy` (трассировка: US8, D8).
- [ ] 7.2 Проверить сценарий US8 «Автосинхронизация выключена» и drift-детект:
  `kubectl -n argocd get application valkey -o jsonpath='{.spec.syncPolicy}'` →
  пусто; `argocd app get valkey` → `Synced`; изменение метки CR в кластере
  (`kubectl -n valkey label valkey valkey drift=tmp`) → `OutOfSync`, после
  `argocd app sync valkey` → `Synced` (трассировка: US8, D8).

## 8. Идемпотентность и откат (US9)

- [ ] 8.1 Проверить сценарий US9 «Повторное применение не перезапускает
  Valkey»: зафиксировать `kubectl -n valkey get pod valkey-0 -o
  jsonpath='{.metadata.uid}'`, применить `kubectl apply -f k8s/valkey/valkey.yaml`
  и `argocd app sync valkey`, снова прочитать UID. Проверка: UID совпадает,
  `status.ready` = `true` (трассировка: US9).
- [ ] 8.2 Проверить сценарий US9 «Удаление инстанса сохраняет PVC, удаление
  оператора оставляет CRD»: `kubectl -n valkey delete valkey valkey` → `kubectl
  -n valkey get pvc` показывает PVC в `Bound`; `helm uninstall valkey-operator -n
  valkey-operator-system` → `kubectl get crd valkeys.hyperspike.io -o name` всё
  ещё существует. Затем восстановить: `helm upgrade --install` (шаг 2.5),
  `argocd app sync valkey`, `status.ready` = `true` — повторная установка на
  сохранённом PVC работает (трассировка: US9, D4).

## 9. Доводка

- [ ] 9.1 `k8s/valkey/README.md` по шаблону `.clinerules/IaC.md`: разделы
  «Файлы», «Схема», «Предварительные требования», «Установка» (порядок: Helm
  оператора → RBAC метрик → sync), «Проверка» с фактическими выводами и
  «Ожидаемо: …», «Как выдать Valkey приложению» (ValkeyUser + перенос Secret),
  «Полезные параметры» (ресурсы, `maxmemory`, персистентность), «Удаление» с
  остающимися PVC и CRD. Проверка: `rg -n "Ожидаемо|Удаление|Как выдать" 
  k8s/valkey/README.md` → все три раздела на месте (трассировка: DoD).
- [ ] 9.2 Обновить `docs/plan.md`: «Текущее состояние» (Valkey-оператор 0.6.0 /
  Valkey 9.2.1, ns `valkey`, одиночный standalone, PVC 1Gi, `release=monitoring`)
  и «Что развёрнуто» (строка компонента Valkey со ссылкой на
  `k8s/valkey/README.md`), «Ключевые решения» при необходимости. Проверка:
  `rg -n "Valkey|valkey" docs/plan.md` → строки в таблицах состояния.
- [ ] 9.3 Обновить `docs/versions.md`: пины (шаг 1.2) и запись в журнале
  проверок от даты фактической установки. Проверка: `rg -n "valkey" docs/versions.md`
  → таблица пинов + журнал.
- [ ] 9.4 Проверить `openspec validate --all --strict` → без ошибок; закрыть
  чекбоксы `tasks.md`; зафиксировать фактические выводы Scenario в README.

## Workflow follow-up

- Архивация change: `openspec archive valkey-cache-operator` — обновляет
  `openspec/specs/cluster/valkey-cache/spec.md` и переносит change в
  `openspec/changes/archive/`.
- Коммит и Pull Request в `main` (ветка `docs/valkey-cache-operator`).

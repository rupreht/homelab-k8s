# Spec Delta

## Purpose

Платформенный Valkey под управлением оператора (hyperspike/valkey-operator) для приложений кластера и dev-тенантов: один одиночный инстанс в namespace `valkey` с PVC на TopoLVM и персистентностью RDB+AOF, пароль и ACL-пользователи на приложение, сетевые ограничения Cilium (доступ только из namespace'ов лаборатории), метрики и алерты в общем контуре наблюдения (`release=monitoring`), доставка через Argo CD и установка из закрытого контура.

## ADDED Requirements

### Requirement: Оператор Valkey установлен из закрытого контура

Оператор SHALL быть развёрнут в namespace `valkey-operator-system` чартом
`valkey-operator` **0.6.0** (hyperspike/valkey-operator) из офлайн-набора, а все
его поды MUST использовать образы, доступные без интернета (приватный registry
`192.168.88.210:5000` или локальный containerd по дайджесту из
`images/common/images.list`); CRD оператора (`valkeys.hyperspike.io`,
`valkeyusers.hyperspike.io`) SHALL быть установлены.

#### Scenario: Оператор запущен образом из закрытого контура

- **WHEN** выполняют
  `kubectl -n valkey-operator-system get deploy valkey-operator-controller-manager -o jsonpath='{.spec.template.spec.containers[0].image}'`
  и `kubectl -n valkey-operator-system get pods`
- **THEN** образ в выводе — `192.168.88.210:5000/hyperspike/valkey-operator:v0.6.0@sha256:…`
  (или локальный containerd по тому же дайджесту), под
  `valkey-operator-controller-manager-…` в `Running`/`Ready 1/1`

#### Scenario: CRD оператора установлены

- **WHEN** выполняют
  `kubectl get crd valkeys.hyperspike.io valkeyusers.hyperspike.io -o name`
- **THEN** вывод содержит оба CRD
  (`customresourcedefinition.apiextensions.k8s.io/valkeys.hyperspike.io`,
  `…/valkeyusers.hyperspike.io`)

### Requirement: Одиночный инстанс Valkey доступен внутри кластера

Valkey SHALL работать как один инстанс `valkey` в namespace `valkey` в режиме
одиночного сервера (`standalone: true`, cluster mode выключен, один под), с
ClusterIP Service `valkey.valkey.svc` на порту `6379`; инстанс MUST NOT
публиковаться вне кластера (нет `LoadBalancer`-сервиса, Gateway/HTTPRoute и
правил MikroTik).

#### Scenario: Инстанс готов и отвечает по сети кластера

- **WHEN** выполняют
  `kubectl -n valkey get valkey valkey -o jsonpath='{.status.ready}'`,
  `kubectl -n valkey get pod -l app.kubernetes.io/instance=valkey`
  и из пода в namespace лаборатории
  `valkey-cli -h valkey.valkey.svc -p 6379 -a "$PASSWORD" --no-auth-warning PING`
- **THEN** `status.ready` = `true`, под `valkey-0` в `Running`/`Ready 1/1`,
  команда возвращает `PONG`

#### Scenario: Cluster mode выключен

- **WHEN** выполняют
  `kubectl -n valkey exec valkey-0 -c valkey -- valkey-cli -a "$PASSWORD" --no-auth-warning CLUSTER INFO`
- **THEN** вывод содержит `cluster_enabled:0`

#### Scenario: Наружу не публикуется

- **WHEN** выполняют
  `kubectl -n valkey get svc valkey -o jsonpath='{.spec.type}{" "}{.status.loadBalancer.ingress}'`,
  `kubectl -n valkey get gateway,httproute` и
  `/ip/firewall/nat/print where dst-port=6379` на MikroTik
- **THEN** тип сервиса `ClusterIP`, `loadBalancer.ingress` пуст, Gateway и
  HTTPRoute в namespace `valkey` отсутствуют, правил dst-nat на `6379` нет

### Requirement: Данные хранятся на PVC TopoLVM и переживают рестарт пода

Инстанс SHALL иметь PVC 1Gi (`storageClassName: topolvm-thin-retain`, политика
`persistentVolumeClaimRetentionPolicy` `Retain`) с персистентностью `rdb+aof`;
под Valkey MUST NOT размещаться на `nuc3` (taint
`dedicated=blocked:NoSchedule`), допустимые ноды — `nuc1` или `nuc2`.

#### Scenario: PVC создан и привязан

- **WHEN** выполняют
  `kubectl -n valkey get pvc -o custom-columns='NAME:.metadata.name,SC:.spec.storageClassName,SIZE:.spec.resources.requests.storage,STATUS:.status.phase'`
- **THEN** в выводе есть PVC инстанса в статусе `Bound`, класс
  `topolvm-thin-retain`, размер `1Gi`

#### Scenario: Персистентность включена и данные переживают удаление пода

- **WHEN** выполняют
  `kubectl -n valkey exec valkey-0 -c valkey -- valkey-cli -a "$PASSWORD" --no-auth-warning CONFIG GET appendonly`
  и `SET persist:probe 1`, затем
  `kubectl -n valkey delete pod valkey-0` и ждут `Ready` нового пода, после чего
  выполняют `GET persist:probe`
- **THEN** `appendonly` = `yes`, после пересоздания пода `GET` возвращает `1`

#### Scenario: Под не попадает на nuc3

- **WHEN** выполняют
  `kubectl -n valkey get pod -l app.kubernetes.io/instance=valkey -o jsonpath='{.items[0].spec.nodeName}'`
- **THEN** вывод — `nuc1` или `nuc2` (не `nuc3`)

### Requirement: Аутентификация обязательна, пароль только в Secret

Valkey SHALL требовать пароль (`anonymousAuth: false`): пароль пользователя
`default` генерирует оператор и хранит в Secret `valkey` (namespace `valkey`,
ключ `password`); в git пароля MUST NOT быть, а команды без пароля MUST
отклоняться.

#### Scenario: Без пароля команды отклоняются

- **WHEN** выполняют
  `kubectl -n valkey exec valkey-0 -c valkey -- valkey-cli PING`
- **THEN** вывод содержит `NOAUTH` (код ответа — ошибка аутентификации)

#### Scenario: Пароль берётся из Secret и работает

- **WHEN** выполняют
  `kubectl -n valkey get secret valkey -o jsonpath='{.data.password}' | base64 -d`
  и с этим паролем `valkey-cli -a "$PASSWORD" --no-auth-warning PING`
- **THEN** ключ `password` есть и непуст, а `PING` возвращает `PONG`

#### Scenario: В манифестах репозитория нет паролей

- **WHEN** выполняют
  `rg -n -i 'password|secret' k8s/valkey/`
- **THEN** в выводе только ссылки на Secret/placeholder'ы (например,
  `secretKeyRef`/`servicePassword: {name, key}`), ни одного значения пароля или
  base64-строки нет

### Requirement: Отдельный ACL-пользователь на приложение через ValkeyUser

Для каждого приложения SHALL быть возможность завести собственного
ACL-пользователя объектом `ValkeyUser` в namespace `valkey`: права ограничены
указанными шаблонами ключей и командами, а реквизиты подключения (`username`,
`password`, `host`, `port`, `uri`) оператор кладёт в Secret
`<name>-valkey-user`.

#### Scenario: Пользователь создан и ограничен своими ключами

- **WHEN** применяют `ValkeyUser` `demo-app` (`keys: ["demo:*"]`,
  `commands: ["+@read", "+@write", "-@dangerous"]`) и выполняют
  `kubectl -n valkey get valkeyuser demo-app -o jsonpath='{.status.ready}'`
- **THEN** вывод `true`, а `kubectl -n valkey get secret demo-app-valkey-user -o jsonpath='{.data}'`
  содержит ключи `username`, `password`, `host`, `port`, `uri`

#### Scenario: Права ACL не выходят за пределы выданных шаблонов

- **WHEN** с реквизитами `demo-app` выполняют
  `SET demo:1 x` и `SET other:1 x` (через `valkey-cli -u "$URI"`)
- **THEN** первая команда возвращает `OK`, вторая — ошибку `NOPERM`

### Requirement: Сетевые ограничения Cilium

Оператор SHALL создать `CiliumNetworkPolicy` `valkey` в namespace `valkey`:
порт `6379` доступен только подам namespace'ов с меткой
`app.kubernetes.io/part-of: homelab` (namespace'ы приложений и `dev-*`), порт
экспортёра `9121` — только из namespace `monitoring`; подключения из прочих
источников MUST отбрасываться.

#### Scenario: Политика создана с нужными селекторами

- **WHEN** выполняют
  `kubectl -n valkey get ciliumnetworkpolicies.cilium.io valkey -o yaml`
- **THEN** в `spec.ingress` есть правило на порт `6379` с
  `namespaceSelector.matchLabels.app\.kubernetes\.io/part-of: homelab` и правило
  на порт `9121` с `namespaceSelector` namespace `monitoring`

#### Scenario: Посторонний namespace не подключается

- **WHEN** из пода в namespace без метки участия в homelab (например,
  `keycloak`) выполняют
  `valkey-cli -h valkey.valkey.svc -p 6379 -a "$PASSWORD" --no-auth-warning PING`
- **THEN** команда не получает `PONG` (timeout/отказ соединения), а из пода
  namespace `registry` (метка есть) тот же запрос возвращает `PONG`

### Requirement: Метрики и алерты Valkey в общем контуре наблюдения

Оператор SHALL публиковать ServiceMonitor и PrometheusRule с меткой
`release=monitoring` (их подхватывает существующий VMAgent `scraper` и VMAlert
`ruler`), а метрики оператора MUST быть доступны на чтение его ServiceAccount'у
VMAgent (`monitoring/vmagent-scraper`); метрики `valkey_*` MUST попадать в
VictoriaMetrics, а правила алертов — в VMAlert.

#### Scenario: ServiceMonitor и правила видны конвертеру VM

- **WHEN** выполняют
  `kubectl -n valkey-operator-system get servicemonitor,prometheusrule -l release=monitoring`
  и `kubectl -n monitoring get vmservicescrapes,vmrules -o name | rg valkey`
- **THEN** в выводе есть ServiceMonitor и PrometheusRule оператора, а также
  созданные конвертером `VMServiceScrape` и `VMRule` с `valkey` в имени

#### Scenario: Метрики инстанса собираются

- **WHEN** запрашивают
  `curl -s 'http://vmselect-metrics.monitoring.svc:8481/select/0/prometheus/api/v1/query?query=valkey_cluster_ready{namespace="valkey",name="valkey"}'`
  через port-forward и запрашивают
  `up{namespace="valkey-operator-system"} == 1`
- **THEN** первый запрос возвращает значение `1`, второй — хотя бы один
  результат (цель скрейпа оператора `UP`)

#### Scenario: Правила алертов загружены в VMAlert

- **WHEN** выполняют
  `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080` и запрашивают
  `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[].name' | sort -u`
- **THEN** в списке есть группы `valkey-operator.valkeys` и
  `valkey-operator.operator` (алерты `ValkeyUnavailable`, `ValkeyNotReady`,
  `ValkeyOperatorDown`)

### Requirement: Доставка через Argo CD (ручная синхронизация)

Манифесты Valkey (CR `Valkey`, `ValkeyUser`, namespace, values) SHALL лежать в
`k8s/valkey/`, а Application `valkey` — в `apps/valkey/application.yaml`
(AppProject `homelab`, назначение namespace `valkey`) с ручной синхронизацией
(без `syncPolicy.automated`).

#### Scenario: Application синхронизировано и здорово

- **WHEN** выполняют `argocd app sync valkey` (или кнопка Sync в UI) и затем
  `kubectl -n argocd get application valkey -o jsonpath='{.status.sync.status}{" "}{.status.health.status}'`
- **THEN** вывод `Synced Healthy`

#### Scenario: Автосинхронизация выключена

- **WHEN** выполняют
  `kubectl -n argocd get application valkey -o jsonpath='{.spec.syncPolicy}'`
- **THEN** вывод пуст (нет `automated`/`selfHeal`/`prune`)

### Requirement: Идемпотентность и предсказуемое удаление

Повторное применение (повторный `helm upgrade --install` оператора, повторный
`kubectl apply` манифестов, повторный `argocd app sync valkey`) MUST не менять
состояние работающего Valkey; удаление инстанса MUST сохранять данные (PVC
остаётся по политике `Retain`), а удаление оператора MUST оставлять CRD.

#### Scenario: Повторное применение не перезапускает Valkey

- **WHEN** фиксируют
  `kubectl -n valkey get pod valkey-0 -o jsonpath='{.metadata.uid}'`, повторно
  применяют манифесты (`kubectl apply -k`/`-f k8s/valkey/` и `argocd app sync valkey`)
  и снова читают UID
- **THEN** UID пода совпадает, `kubectl -n valkey get valkey valkey -o jsonpath='{.status.ready}'`
  = `true`

#### Scenario: Удаление инстанса сохраняет PVC, удаление оператора оставляет CRD

- **WHEN** выполняют `kubectl -n valkey delete valkey valkey`, затем
  `helm uninstall valkey-operator -n valkey-operator-system` и проверяют
  `kubectl -n valkey get pvc` и `kubectl get crd valkeys.hyperspike.io -o name`
- **THEN** PVC инстанса остаётся в статусе `Bound` (данные сохранены), а CRD
  `valkeys.hyperspike.io` по-прежнему существует (удаляется вручную)

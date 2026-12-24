# cluster/valkey-operator Specification

## Purpose

Самообслуживание Valkey в кластере: оператор hyperspike/valkey-operator
установлен из закрытого контура и обслуживает все namespace, право `edit` в
своём namespace (группа `k8s-dev-<логин>` в `dev-*`) даёт команде возможность
самой заказать `Valkey` и `ValkeyUser`; проверенный пример манифеста совместим с
`restricted` Pod Security и квотами тенанта, инстансы и оператор наблюдаемы
(`release=monitoring`), удаление оператора не теряет данные.

## Requirements

### Requirement: Оператор Valkey установлен из закрытого контура

Оператор SHALL быть развёрнут в namespace `valkey-operator-system` чартом
`valkey-operator` **0.6.0** (hyperspike/valkey-operator) из офлайн-набора, его
поды MUST использовать образы, доступные без интернета (приватный registry
`192.168.88.210:5000` или локальный containerd по дайджесту из
`images/common/images.list`), а CRD оператора SHALL быть установлены.

#### Scenario: Оператор запущен образом из закрытого контура

- **WHEN** выполняют
  `kubectl -n valkey-operator-system get deploy valkey-operator-controller-manager -o jsonpath='{.spec.template.spec.containers[0].image}'`
  и `kubectl -n valkey-operator-system get pods`
- **THEN** образ — `192.168.88.210:5000/hyperspike/valkey-operator:v0.6.0@sha256:…`
  (или локальный containerd по тому же дайджесту), под
  `valkey-operator-controller-manager-…` в `Running`/`Ready 1/1`

#### Scenario: CRD оператора установлены

- **WHEN** выполняют `kubectl get crd -o name | rg hyperspike.io`
- **THEN** вывод содержит `valkeys.hyperspike.io`, `valkeyusers.hyperspike.io`,
  `valkeybackups.hyperspike.io`, `valkeyglobals.hyperspike.io`,
  `valkeyscheduledbackups.hyperspike.io`, `valkeystreamgroups.hyperspike.io`

### Requirement: Оператор обслуживает все namespace

Оператор SHALL следить за всеми namespace кластера (`watchNamespaces` пуст,
права — `ClusterRole`), чтобы команда могла создать `Valkey` в своём namespace
без участия администратора; namespace `valkey` с платформенным инстансом MUST
NOT создаваться.

#### Scenario: Оператор не ограничен списком namespace

- **WHEN** выполняют
  `kubectl -n valkey-operator-system get deploy valkey-operator-controller-manager -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="WATCH_NAMESPACE")].value}'`
  и `kubectl get clusterrole valkey-operator-manager-role -o name`
- **THEN** значение `WATCH_NAMESPACE` пустое, а `ClusterRole`
  `valkey-operator-manager-role` существует

#### Scenario: Платформенный инстанс не создан

- **WHEN** выполняют `kubectl get ns valkey --ignore-not-found` и
  `kubectl get valkey -A`
- **THEN** namespace `valkey` отсутствует, а объектов `Valkey` в кластере нет
  (до первого заказа командой)

### Requirement: Самообслуживание через aggregated ClusterRole

Право `edit` в namespace тенанта SHALL включать управление `valkeys.hyperspike.io`
и `valkeyusers.hyperspike.io` через aggregated `ClusterRole` `valkey-editor`
(метка `aggregate-to-edit: "true"`); админские CRD (`valkeybackups`,
`valkeyglobals`, `valkeyscheduledbackups`, `valkeystreamgroups`) командам
недоступны, а чужой namespace — закрыт.

#### Scenario: Тенант может создать Valkey и ValkeyUser в своём namespace

- **WHEN** выполняют
  `kubectl auth can-i create valkeys.hyperspike.io -n dev-<логин> --as=<логин> --as-group=k8s-dev-<логин>`
  и `kubectl auth can-i delete valkeyusers.hyperspike.io -n dev-<логин> --as=<логин> --as-group=k8s-dev-<логин>`
- **THEN** обе команды отвечают `yes`

#### Scenario: Чужой namespace и админские CRD закрыты

- **WHEN** выполняют
  `kubectl auth can-i create valkeys.hyperspike.io -n monitoring --as=<логин> --as-group=k8s-dev-<логин>`
  и `kubectl auth can-i create valkeybackups.hyperspike.io -n dev-<логин> --as=<логин> --as-group=k8s-dev-<логин>`
- **THEN** обе команды отвечают `no`

### Requirement: Пример Valkey совместим с dev-тенантом

Пример `k8s/valkey/examples/valkey.yaml` SHALL описывать одиночный сервер
(`standalone: true`, один под) с явными requests/limits Valkey и экспортёра,
без `volumePermissions` (init-контейнер root нарушает `restricted`), с
`nodeAffinity` только `nuc1`/`nuc2`, PVC 1Gi `topolvm-thin-retain`,
персистентностью `rdb+aof` и политикой PVC `Retain`.

#### Scenario: Пример применяется в namespace тенанта и становится готовым

- **WHEN** выполняют `kubectl -n dev-<логин> apply -f k8s/valkey/examples/valkey.yaml`
  и `kubectl -n dev-<логин> wait valkey/valkey --for=jsonpath='{.status.ready}'=true --timeout=10m`
- **THEN** команда завершается успешно, под `valkey-0` в `Running`/`Ready`,
  создан `CiliumNetworkPolicy` и PVC в статусе `Bound`

#### Scenario: Под проходит restricted Pod Security и квоты, не попадает на nuc3

- **WHEN** выполняют
  `kubectl -n dev-<логин> get pod valkey-0 -o jsonpath='{.spec.containers[*].resources}{"\n"}{.spec.nodeName}{"\n"}{.spec.initContainers}'`
- **THEN** у контейнеров `valkey` и `metrics-exporter` заданы requests и limits,
  `nodeName` — `nuc1` или `nuc2` (не `nuc3`), в `initContainers` нет
  `volume-permissions`

#### Scenario: Данные лежат на PVC TopoLVM и переживают удаление пода

- **WHEN** выполняют
  `kubectl -n dev-<логин> get pvc -o custom-columns='SC:.spec.storageClassName,SIZE:.spec.resources.requests.storage,STATUS:.status.phase'`
  и `kubectl -n dev-<логин> exec valkey-0 -c valkey -- valkey-cli -a "$PASSWORD" --no-auth-warning CONFIG GET appendonly`,
  затем `SET persist:probe 1`, `kubectl -n dev-<логин> delete pod valkey-0` и
  после `Ready` — `GET persist:probe`
- **THEN** PVC — `Bound`, `topolvm-thin-retain`, `1Gi`; `appendonly` = `yes`;
  после пересоздания пода `GET` возвращает `1`

### Requirement: Аутентификация обязательна, пароль только в Secret

Инстанс из примера SHALL требовать пароль (`anonymousAuth: false`): пароль
пользователя `default` генерирует оператор и хранит в Secret с именем инстанса
(ключ `password`); пароля в git MUST NOT быть.

#### Scenario: Без пароля команды отклоняются

- **WHEN** выполняют
  `kubectl -n dev-<логин> exec valkey-0 -c valkey -- env -u REDISCLI_AUTH -u VALKEY_PASSWORD valkey-cli PING`
  (в контейнере оператор выставляет `REDISCLI_AUTH`, его снимаем)
- **THEN** вывод содержит `NOAUTH`

#### Scenario: Пароль берётся из Secret и работает

- **WHEN** выполняют
  `kubectl -n dev-<логин> get secret valkey -o jsonpath='{.data.password}' | base64 -d`
  и с этим паролем `valkey-cli -a "$PASSWORD" --no-auth-warning PING`
- **THEN** ключ `password` есть и непуст, а `PING` возвращает `PONG`

#### Scenario: В манифестах репозитория нет паролей

- **WHEN** выполняют `rg -n -i 'password|secret' k8s/valkey/`
- **THEN** в выводе только ссылки на Secret/placeholder'ы (`servicePassword:
  {name, key}`), ни одного значения пароля или base64-строки нет

### Requirement: ACL-пользователь на приложение по примеру

Пример `k8s/valkey/examples/valkeyuser.yaml` SHALL создавать `ValkeyUser` для
приложения: права ограничены шаблонами ключей и командами, реквизиты (`username`,
`password`, `host`, `port`, `uri`) оператор кладёт в Secret
`<name>-valkey-user`.

#### Scenario: Пользователь создан и ограничен своими ключами

- **WHEN** применяют `kubectl -n dev-<логин> apply -f k8s/valkey/examples/valkeyuser.yaml`
  и выполняют `kubectl -n dev-<логин> get valkeyuser app-user -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}'`
- **THEN** вывод `True`, а `kubectl -n dev-<логин> get secret app-user-valkey-user -o jsonpath='{.data}'`
  содержит ключи `username`, `password`, `host`, `port`, `uri`

#### Scenario: Права ACL не выходят за пределы выданных шаблонов

- **WHEN** с реквизитами `app-user` выполняют `valkey-cli -u "$URI" SET app:1 x`
  и `valkey-cli -u "$URI" SET other:1 x`
- **THEN** первая команда возвращает `OK`, вторая — ошибку `NOPERM`

### Requirement: Сетевые ограничения Cilium

Пример SHALL включать сетевую политику Cilium от оператора: порт `6379`
доступен только подам namespace'а инстанса (по умолчанию) или источникам из
`networkPolicy.clients`, порт экспортёра `9121` — только из namespace
`monitoring`; подключения из прочих namespace MUST отбрасываться, публикации
вне кластера (LoadBalancer, Gateway, dst-nat) MUST NOT быть.

#### Scenario: Политика создана с нужными селекторами

- **WHEN** выполняют
  `kubectl -n dev-<логин> get ciliumnetworkpolicies.cilium.io valkey -o yaml`
- **THEN** в `spec.ingress` есть правило на порт `6379` с `namespaceSelector`
  namespace инстанса и правило на порт `9121` с `namespaceSelector` namespace
  `monitoring`

#### Scenario: Посторонний namespace не подключается

- **WHEN** из пода в namespace `keycloak` (без метки участия в homelab) выполняют
  `valkey-cli -h valkey.dev-<логин>.svc -p 6379 -a "$PASSWORD" --no-auth-warning PING`
- **THEN** команда не получает `PONG` (timeout/отказ соединения)

#### Scenario: Наружу не публикуется

- **WHEN** выполняют
  `kubectl -n dev-<логин> get svc valkey -o jsonpath='{.spec.type}{" "}{.status.loadBalancer.ingress}'`
  и `kubectl -n dev-<логин> get gateway,httproute`
- **THEN** тип сервиса `ClusterIP`, `loadBalancer.ingress` пуст, Gateway и
  HTTPRoute отсутствуют

### Requirement: Метрики и алерты Valkey в общем контуре наблюдения

ServiceMonitor и PrometheusRule оператора SHALL иметь метку `release=monitoring`
(подхватываются VMAgent `scraper` и VMAlert `ruler`), а метрики оператора MUST
быть доступны его ServiceAccount'у VMAgent (`monitoring/vmagent-scraper`);
пример инстанса SHALL включать `prometheus: true`, `serviceMonitor: true` и
`prometheusLabels.release: monitoring`.

#### Scenario: Мониторинг оператора виден конвертеру VM и собирается

- **WHEN** выполняют
  `kubectl -n valkey-operator-system get servicemonitor,prometheusrule -l release=monitoring`
  и `kubectl get clusterrolebinding valkey-operator-metrics-reader -o jsonpath='{.subjects[0].namespace}{"/"}{.subjects[0].name}{" → "}{.roleRef.name}'`
- **THEN** в выводе ServiceMonitor и PrometheusRule оператора, а binding —
  `monitoring/vmagent-scraper → valkey-operator-metrics-reader`

#### Scenario: Метрики инстанса и оператора собираются

- **WHEN** после применения примера запрашивают
  `curl -s 'http://127.0.0.1:8481/select/0/prometheus/api/v1/query?query=valkey_cluster_ready{namespace="dev-<логин>",name="valkey"}'`
  (port-forward `svc/vmselect-metrics`) и
  `…?query=up{namespace="valkey-operator-system"}==1`
- **THEN** первый запрос возвращает значение `1`, второй — хотя бы один результат

#### Scenario: Правила алертов загружены в VMAlert

- **WHEN** выполняют `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080`
  и `curl -s http://127.0.0.1:8080/api/v1/rules | jq -r '.data.groups[].name' | sort -u`
- **THEN** в списке есть группы `valkey-operator.valkeys` и
  `valkey-operator.operator` (алерты `ValkeyUnavailable`, `ValkeyNotReady`,
  `ValkeyOperatorDown`)

### Requirement: Идемпотентность и предсказуемое удаление

Повторное применение (повторный `helm upgrade --install` оператора, повторный
`kubectl apply` примера) MUST не менять состояние работающих объектов; удаление
`Valkey` MUST сохранять PVC (`Retain`), а удаление оператора MUST оставлять CRD
и созданные командами `Valkey` с данными.

#### Scenario: Повторное применение не перезапускает оператор и инстанс

- **WHEN** фиксируют UID пода оператора
  (`kubectl -n valkey-operator-system get pods -o jsonpath='{.items[0].metadata.uid}'`)
  и UID пода инстанса
  (`kubectl -n dev-<логин> get pod valkey-0 -o jsonpath='{.metadata.uid}'`),
  повторяют `helm upgrade --install` и `kubectl apply -f k8s/valkey/examples/valkey.yaml`,
  затем читают UID снова
- **THEN** оба UID совпадают, `status.ready` инстанса = `true`

#### Scenario: Удаление инстанса сохраняет PVC, удаление оператора оставляет CRD и CR

- **WHEN** выполняют `kubectl -n dev-<логин> delete valkey valkey`, затем
  `helm uninstall valkey-operator -n valkey-operator-system` и проверяют
  `kubectl -n dev-<логин> get pvc` и `kubectl get crd valkeys.hyperspike.io -o name`
- **THEN** PVC инстанса остаётся в статусе `Bound` (данные сохранены), CRD
  `valkeys.hyperspike.io` и другие CRD по-прежнему существуют (удаляются вручную)

### Requirement: HA-пример Valkey без шардирования и без прокси

Пример `k8s/valkey/examples/valkey-ha.yaml` SHALL описывать `Valkey` с
`standalone: true` и `replicas: 1` без `sentinel` (оператор сам управляет
репликацией и failover), с явными `resources`/`exporterResources`,
`nodeAffinity` `[nuc1, nuc2]`, PVC 1Gi `topolvm-thin-retain`, `rdb+aof`,
Cilium-политикой и метриками; повторное применение не перезапускает поды, а
Service `valkey` остаётся `ClusterIP` и клиентским контрактом
`valkey.<ns>.svc:6379`.

#### Scenario: HA-пример применяется в namespace тенанта и становится готовым

- **WHEN** выполняют
  `kubectl -n dev-<логин> apply -f k8s/valkey/examples/valkey-ha.yaml` и
  `kubectl -n dev-<логин> wait valkey/valkey --for=jsonpath='{.status.ready}'=true --timeout=10m`
- **THEN** команда завершается успешно; поды `valkey-0`, `valkey-1` — `2/2`
  `Running` на разных нодах `nuc1`/`nuc2`; PVC `valkey-data-valkey-0`/`-1`
  `Bound` (`topolvm-thin-retain`, `1Gi`); `initContainers` без
  `volume-permissions`; `kubectl -n dev-<логин> get pod -l hyperspike.io/role=primary`
  возвращает один под, `-l hyperspike.io/role=replica` — один

#### Scenario: Приложение ходит по прежнему адресу на primary

- **WHEN** выполняют
  `kubectl -n dev-<логин> exec valkey-0 -c valkey -- sh -c 'valkey-cli -h valkey.dev-<логин>.svc -p 6379 SET ha:probe 1 && valkey-cli -h valkey.dev-<логин>.svc -p 6379 GET ha:probe'`
  и `kubectl -n dev-<логин> get svc valkey -o jsonpath='{.spec.type}'`
- **THEN** вывод содержит `OK` и `1`, тип сервиса `ClusterIP`; Service
  `valkey-replicas` (`:6379`) селектит под с `hyperspike.io/role=replica`

### Requirement: Плановый failover без потери записей

При удалении пода primary, drain или rollout оператор SHALL выполнить
`FAILOVER TO` синхронизированной реплики до остановки primary: подтверждённые
записи сохраняются, Service `valkey` переключается на нового primary, а
вернувшийся сервер стартует репликой.

#### Scenario: Удаление пода primary сохраняет данные и переключает Service

- **WHEN** через `valkey.<ns>.svc:6379` выполняют `SET failover:probe 1` и
  `WAIT 1 5000`, находят под с меткой `hyperspike.io/role=primary`, удаляют его
  (`kubectl -n <ns> delete pod <primary-pod>`), ждут
  `kubectl -n <ns> wait valkey/valkey --for=jsonpath='{.status.ready}'=true --timeout=5m`
- **THEN** `GET failover:probe` через `valkey.<ns>.svc:6379` возвращает `1`;
  метка `hyperspike.io/role=primary` — на другом поде (`valkey-1`), вернувшийся
  под — `hyperspike.io/role=replica`; `valkey_failovers_total{reason="stopping_primary"}`
  увеличился

### Requirement: Аварийный failover при потере primary

При внезапной потере primary (сервер не отвечает, нода недоступна) оператор
SHALL повысить реплику с наибольшим replication offset не позднее ~10 с после
исчезновения primary и переключить на неё Service; записи, не доехавшие до
реплики, MAY быть потеряны (асинхронная репликация), а вернувшийся сервер
SHALL стартовать репликой нового primary.

#### Scenario: Заморозка сервера primary приводит к повышению реплики

- **WHEN** останавливают сервер primary без graceful-хука
  (`kubectl -n <ns> exec <primary-pod> -c valkey -- sh -c 'kill -STOP 1'` или
  эквивалентная потеря пода без preStop) и ждут до 2 минут
- **THEN** `kubectl -n <ns> get pod -l hyperspike.io/role=primary` показывает
  другой под, `valkey.<ns>.svc:6379` отвечает `PING` → `PONG`, ранее
  подтверждённое (`WAIT 1 5000`) значение читается, а `status.ready` инстанса
  возвращается в `true`; `valkey_failovers_total{reason="lost_primary"}`
  увеличился

### Requirement: Оператор Valkey развёрнут в две реплики с leader election

Оператор SHALL работать в `valkey-operator-system` двумя репликами на разных
нодах (`nuc1`/`nuc2`) с leader election (Lease): реконсиляцию ведёт только
лидер, вторая реплика — горячий резерв и перехватывает лидерство при потере
пода лидера, чтобы failover Valkey не зависел от одного пода оператора.

#### Scenario: Два пода оператора на разных нодах, один лидер

- **WHEN** выполняют
  `kubectl -n valkey-operator-system get pods -l control-plane=controller-manager -o custom-columns='N:.metadata.name,NODE:.spec.nodeName'`
  и `kubectl -n valkey-operator-system get lease`
- **THEN** два пода в `Running`/`Ready 1/1` на разных нодах (`nuc1` и
  `nuc2`), Lease `4ca2c877.hyperspike.io` существует и имеет одного
  holderIdentity

#### Scenario: Потеря пода лидера не останавливает failover

- **WHEN** удаляют под-лидер (`kubectl -n valkey-operator-system delete pod <leader-pod>`),
  ждут ~30 с и затем удаляют под primary Valkey
  (`kubectl -n <ns> delete pod <primary-pod>`)
- **THEN** второй под оператора становится лидером
  (`kubectl -n valkey-operator-system get lease 4ca2c877.hyperspike.io -o jsonpath='{.spec.holderIdentity}'`
  указывает на новый под), инстанс Valkey остаётся `Ready` и переключает
  primary на реплику

### Requirement: Оператор и образы Valkey поставляются из закрытого контура

Оператор SHALL быть развёрнут чартом `valkey-operator` **0.7.0** из
офлайн-набора образом `192.168.88.210:5000/hyperspike/valkey-operator:v0.7.0`
по дайджесту, CRD оператора MUST быть обновлены из `crds/` чарта, а образы
Valkey/экспортёра — прежние пины закрытого контура; интернет при работе не
требуется.

#### Scenario: Оператор 0.7.0 и образы из приватного registry

- **WHEN** выполняют
  `kubectl -n valkey-operator-system get deploy valkey-operator-controller-manager -o jsonpath='{.spec.template.spec.containers[0].image}'`
  и `kubectl get crd valkeys.hyperspike.io -o jsonpath='{.spec.versions[0].schema.openAPIV3Schema.properties.spec.properties.replicas.description}'`
- **THEN** образ — `192.168.88.210:5000/hyperspike/valkey-operator:v0.7.0@sha256:…`
  (или локальный containerd по тому же дайджесту), а описание `replicas`
  содержит «standalone»/«replicas» (CRD v0.7.0); `images/common/images.list`
  и приватный registry содержат тег `hyperspike/valkey-operator:v0.7.0` с
  тем же дайджестом, в офлайн-наборе — `valkey-operator-0.7.0.tgz`

### Requirement: Наблюдаемость HA-инстанса

Оба сервера HA-инстанса SHALL скрейпиться VMAgent'ом `scraper` (порт `9121`,
`release=monitoring`), `valkey_cluster_ready` MUST быть `1`, а Cilium-политика
инстанса MUST открывать `6379` только подам своего namespace и `9121` — только
`monitoring`.

#### Scenario: Метрики обоих подов и сетевые ограничения

- **WHEN** запрашивают
  `curl -s 'http://127.0.0.1:8481/select/0/prometheus/api/v1/query?query=up{namespace="<ns>"}==1'`
  (port-forward `svc/vmselect-metrics`) и
  `…/query?query=valkey_cluster_ready{namespace="<ns>",name="valkey"}`
- **THEN** `up` возвращает цель для `valkey-0` и `valkey-1` (экспортёры
  `9121`), `valkey_cluster_ready` — `1`; `kubectl -n <ns> get ciliumnetworkpolicies.cilium.io valkey -o yaml`
  показывает ingress на `6379` (свой namespace) и `9121` (`namespaceSelector`
  `monitoring`), из чужого namespace `valkey.<ns>.svc:6379` недоступен

### Requirement: Перевод на HA пересозданием CR сохраняет данные

Перевод standalone-инстанса с `replicas: 0` на `replicas: 1` SHALL выполняться
пересозданием `Valkey` (`delete` + `apply`), поскольку у standalone число
реплик нельзя изменить `0 ↔ >0` после создания; PVC инстанса MUST сохраняться
(`Retain`), данные AOF MUST подхватываться новым primary, а повторное применение
HA-манифеста MUST NOT перезапускать поды.

#### Scenario: Данные переживают delete + apply HA-манифеста

- **WHEN** в standalone-инстансе выполняют `SET persist:probe 1`, затем
  `kubectl -n <ns> delete valkey valkey`, применяют HA-манифест
  (`kubectl -n <ns> apply -f k8s/valkey/examples/valkey-ha.yaml`), ждут
  `status.ready=true` и читают `GET persist:probe` через `valkey.<ns>.svc:6379`
- **THEN** PVC `valkey-data-valkey-0` (тот же UID) остаётся `Bound` и
  переиспользуется `valkey-0`, создан `valkey-data-valkey-1` `Bound`, `GET`
  возвращает `1`

#### Scenario: Повторное применение не перезапускает поды HA-инстанса

- **WHEN** фиксируют UID подов `valkey-0` и `valkey-1`
  (`kubectl -n <ns> get pods -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.metadata.uid}{"\n"}{end}'`),
  повторяют `kubectl apply -f k8s/valkey/examples/valkey-ha.yaml`, читают UID
  снова
- **THEN** оба UID совпадают, `status.ready` = `true`

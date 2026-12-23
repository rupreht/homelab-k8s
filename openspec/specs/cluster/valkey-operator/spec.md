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

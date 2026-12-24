# Spec Delta (cluster/valkey-operator)

## ADDED Requirements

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

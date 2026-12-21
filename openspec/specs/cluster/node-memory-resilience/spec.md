# cluster/node-memory-resilience Specification

## Purpose

Защита control-plane нод (в первую очередь `nuc3` с 4 CPU / ~3.9 GiB) от
нехватки памяти и page-cache thrash: резервы и пороги вытеснения kubelet,
ограничение allocatable-памяти и запрет размещения прикладных и
stateful-нагрузок на `nuc3`.

## Requirements

### Requirement: Резервы и пороги вытеснения kubelet заданы на всех нодах

Kubelet на каждой ноде SHALL использовать KubeletConfiguration с
`systemReserved` (`cpu: 250m`, `memory: 256Mi`, `ephemeral-storage: 1Gi`),
`kubeReserved` (`cpu: 500m`, `memory: 256Mi`, `ephemeral-storage: 1Gi`),
`evictionHard` (`memory.available: 200Mi`, `nodefs.available: 10%`,
`imagefs.available: 15%`), `evictionSoft` (`memory.available: 350Mi`, grace
`1m`) и `evictionPressureTransitionPeriod: 30s`.

#### Scenario: ConfigMap и конфиг kubelet содержат резервы

- **WHEN** выполняют
  `kubectl -n kube-system get cm kubelet-config -o jsonpath='{.data.kubelet}'`
  и на каждой ноде
  `sudo awk '/systemReserved|kubeReserved|evictionHard|evictionSoft|evictionPressureTransitionPeriod|memory.available|memory: 256Mi|gracePeriod|30s/' /var/lib/kubelet/config.yaml`
- **THEN** вывод содержит `memory: 256Mi` в `systemReserved` и `kubeReserved`,
  `memory.available: 200Mi` в `evictionHard`, `memory.available: 350Mi` и
  `gracePeriod: 1m` в `evictionSoft`, `evictionPressureTransitionPeriod: 30s`

### Requirement: Распределяемая память nuc3 ограничена резервами

После применения конфигурации `nuc3` SHALL предоставлять подам не более
`3217544Ki` allocatable memory, а cgroup `kubepods.slice` SHALL иметь
`memory.max` не более `3504480256` байт (ёмкость минус `systemReserved` и
`kubeReserved`).

#### Scenario: Allocatable и лимит kubepods на nuc3 соответствуют резервам

- **WHEN** выполняют
  `kubectl get node nuc3 -o jsonpath='{.status.allocatable.memory}{"\n"}'` и
  на `nuc3` — `cat /sys/fs/cgroup/kubepods.slice/memory.max`
- **THEN** вывод — `3217544Ki` и `3504480256`, а у `nuc1`/`nuc2`
  `allocatable.memory` равен `11418792Ki` и `15515076Ki`

### Requirement: Нода nuc3 не принимает прикладные и stateful-нагрузки

На `nuc3` SHALL NOT размещаться поды `vmstorage`, `tempo`, `registry`,
инстансы CNPG `keycloak-db` и под IdP `keycloak` (Deployment `keycloak`); эти
нагрузки SHALL работать только на `nuc1` и `nuc2`.

#### Scenario: VMStorage работает только на nuc1 и nuc2

- **WHEN** выполняют
  `kubectl -n monitoring get pods -l app.kubernetes.io/name=vmstorage -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
- **THEN** вывод содержит ровно две строки `Running` с `NODE` = `nuc1` и
  `nuc2`; `kubectl -n monitoring get pods -o wide --field-selector spec.nodeName=nuc3 | rg vmstorage`
  не находит совпадений

#### Scenario: Tempo и registry работают на nuc1 или nuc2

- **WHEN** выполняют
  `kubectl -n monitoring get pod tempo-0 -o jsonpath='{.spec.nodeName}'` и
  `kubectl -n registry get pods -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
- **THEN** `tempo-0` находится на `nuc2`, а под `registry` — в статусе
  `Running` на `nuc1`

#### Scenario: Инстансы keycloak-db работают только на nuc1 и nuc2

- **WHEN** выполняют
  `kubectl -n keycloak get pods -l cnpg.io/cluster=keycloak-db -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
- **THEN** вывод содержит два пода в статусе `Running` на `nuc1` и `nuc2`,
  без `nuc3`

#### Scenario: IdP Keycloak работает на nuc1 или nuc2

- **WHEN** выполняют
  `kubectl -n keycloak get pod -l app.kubernetes.io/name=keycloakx -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
  и `kubectl -n keycloak get deploy keycloak -o jsonpath='{.spec.template.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[0].matchExpressions[0]}'`
- **THEN** под `keycloak-*` в статусе `Running` с `NODE` = `nuc1` или `nuc2`
  (не `nuc3`), а `nodeAffinity` содержит `key: kubernetes.io/hostname`,
  `operator: In`, `values: [nuc1, nuc2]`

### Requirement: Перенос нагрузок сохраняет данные и доступность

VMCluster, Tempo, registry и CNPG `keycloak-db` SHALL сохранять доступность и
данные после переноса: метрики читаются, существующие трейсы и образы
registry доступны, кластер БД здоров с двумя инстансами.

#### Scenario: Метрики и трейсы доступны после переноса

- **WHEN** выполняют `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481`
  и запрос `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.status'`,
  затем `kubectl -n monitoring port-forward svc/tempo 3200:3200` и запрос
  `curl -s -o /dev/null -w '%{http_code}' localhost:3200/api/traces/<trace_id>`
  для зафиксированного до переноса `trace_id`
- **THEN** vmselect возвращает `success`, Tempo возвращает `200`, а PVC
  `storage-tempo-0` в статусе `Bound`

#### Scenario: Registry сохраняет образы после переезда

- **WHEN** до переноса фиксируют вывод
  `curl -s http://192.168.88.210:5000/v2/_catalog | jq -r '.repositories | sort[]' | sha256sum`,
  после переноса повторяют команду и проверяют
  `kubectl -n registry get deploy registry -o jsonpath='{.status.readyReplicas}'`
- **THEN** sha256 каталога совпадает с зафиксированным до переноса, а
  `readyReplicas` равно `1`

#### Scenario: Кластер БД здоров после уменьшения до двух инстансов

- **WHEN** выполняют
  `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.status.instances}{" "}{.status.readyInstances}{" "}{.status.phase}'`
  и `kubectl -n keycloak get pods -l cnpg.io/cluster=keycloak-db`
- **THEN** вывод содержит `2 2` и `Cluster in healthy state`, оба пода в
  статусе `Running`, а под `keycloak` в статусе `Running`

### Requirement: Штатная работа nuc3 не вызывает memory reclaim storm

При штатной нагрузке `kubepods.slice` на `nuc3` SHALL оставаться ниже
`memory.max`, счётчик `memory.events.local` `max` SHALL NOT увеличиваться
(иерархический `memory.events` может расти при достижении лимитов дочерними
cgroup подов), `MemAvailable` SHALL быть не менее 500 MiB, а `MemoryPressure`
SHALL оставаться `False` без вытеснения подов.

#### Scenario: Запас памяти на nuc3 сохраняется под нагрузкой

- **WHEN** на `nuc3` фиксируют
  `awk '/^max /{print $2}' /sys/fs/cgroup/kubepods.slice/memory.events.local`,
  выдерживают 5 минут под обычной нагрузкой и снимают
  `awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo`, а также
  `kubectl get node nuc3 -o jsonpath='{.status.conditions[?(@.type=="MemoryPressure")].status}'`
  и `kubectl -n monitoring get pods --field-selector spec.nodeName=nuc3 -o wide`
- **THEN** значение `max` не изменилось, `MemAvailable` ≥ `500`,
  `MemoryPressure` = `False`, среди подов `nuc3` нет `Evicted`/`Failed`,
  `systemctl is-active kubelet` возвращает `active`

### Requirement: Мониторинговые DaemonSet защищены приоритетом high-priority

DaemonSet'ы `prometheus-node-exporter` и `otel-agent-collector` SHALL иметь
`priorityClassName: high-priority` (`2000000`), чтобы при вытеснении kubelet
они уступали место только подам с меньшим приоритетом и не удалялись первыми.

#### Scenario: Поды мониторинга имеют priorityClassName high-priority

- **WHEN** выполняют
  `kubectl -n monitoring get ds monitoring-prometheus-node-exporter -o jsonpath='{.spec.template.spec.priorityClassName}'`,
  `kubectl -n monitoring get opentelemetrycollector otel-agent -o jsonpath='{.spec.priorityClassName}'`
  и `kubectl -n monitoring get pods -l app.kubernetes.io/name=otel-agent-collector -o jsonpath='{range .items[*]}{.spec.priorityClassName}{"\n"}{end}'`
- **THEN** все три вывода равны `high-priority`, а `kubectl get priorityclass
  high-priority -o jsonpath='{.value}'` печатает `2000000`

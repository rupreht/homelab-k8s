## ADDED Requirements

### Requirement: Реплики dev-raspisatr разведены по разным нодам

Deployment'ы `api`, `dialog-service` и Valkey CR `valkey` в namespace
`dev-raspisatr` SHALL иметь `podAntiAffinity` с
`requiredDuringSchedulingIgnoredDuringExecution` по
`topologyKey: kubernetes.io/hostname` (селектор — метка
`app.kubernetes.io/name` своего юнита), чтобы две реплики одного юнита не
могли быть на одной ноде.

#### Scenario: Манифесты содержат hard anti-affinity

- **WHEN** выполняют
  `kubectl kustomize k8s/raspisatr | rg -A6 'podAntiAffinity'`
- **THEN** для `api`, `dialog-service` и `valkey` в выводе есть
  `requiredDuringSchedulingIgnoredDuringExecution` с `topologyKey:
  kubernetes.io/hostname` и меткой `app.kubernetes.io/name`
  (`raspisatr-api`/`raspisatr-dialog-service`/`valkey`), а
  `preferredDuringSchedulingIgnoredDuringExecution` в `k8s/raspisatr/api.yaml`
  и `k8s/raspisatr/dialog-service.yaml` отсутствует

#### Scenario: Под api и dialog-service не садятся на одну ноду

- **WHEN** выполняют
  `kubectl -n dev-raspisatr get pods -l app.kubernetes.io/name=raspisatr-api -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
  и то же для `-l app.kubernetes.io/name=raspisatr-dialog-service`
- **THEN** в каждом выводе два пода в статусе `Running` с разными `NODE`
  (`nuc1` и `nuc2`)

#### Scenario: Valkey primary и реплика не садятся на одну ноду

- **WHEN** выполняют
  `kubectl -n dev-raspisatr get pod -l app.kubernetes.io/name=valkey -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,ROLE:.metadata.labels.hyperspike\.io/role,STATUS:.status.phase`
  и
  `kubectl -n dev-raspisatr get valkey valkey -o jsonpath='{.spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[0].topologyKey}'`
- **THEN** два пода в статусе `Running` с `NODE` = `nuc1` и `nuc2` (разные
  ноды), роли `primary` и `replica`, а `topologyKey` равен
  `kubernetes.io/hostname`

#### Scenario: Вывод ноды не приводит к co-location реплик

- **WHEN** выполняют `kubectl drain nuc1 --ignore-daemonsets` (или
  отключают ноду) и смотрят
  `kubectl -n dev-raspisatr get pods -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
- **THEN** среди `api-*`, `dialog-service-*` и `valkey-*` на `nuc2` не более
  одного пода каждого юнита, а вторая реплика (при наличии PVC на выведенной
  ноде — `valkey`) находится в статусе `Pending` и не размещается на `nuc2`
  вместе с первой

### Requirement: Valkey задаёт правило распределения на первый старт

Valkey CR `valkey` в namespace `dev-raspisatr` SHALL задавать
`topologySpreadConstraints` с `maxSkew: 1`, `topologyKey:
kubernetes.io/hostname` и `whenUnsatisfiable: DoNotSchedule`, чтобы на первом
старте primary и реплика не могли случайно сесть на одну ноду.

#### Scenario: Valkey не селятся на одну ноду с первого старта

- **WHEN** выполняют
  `kubectl -n dev-raspisatr get valkey valkey -o jsonpath='{.spec.topologySpreadConstraints[0].maxSkew}{" "}{.spec.topologySpreadConstraints[0].topologyKey}{" "}{.spec.topologySpreadConstraints[0].whenUnsatisfiable}{"\n"}'`
  и `kubectl -n dev-raspisatr get pod valkey-0 valkey-1 -o custom-columns=N:.metadata.name,NODE:.spec.nodeName`
- **THEN** вывод — `1 kubernetes.io/hostname DoNotSchedule`, а поды
  `valkey-0`/`valkey-1` — на разных нодах (`nuc1`/`nuc2`)

### Requirement: Прикладные поды dev-raspisatr не размещаются на nuc3

Deployment'ы `api`, `dialog-service` и Valkey CR `valkey` в namespace
`dev-raspisatr` SHALL иметь `nodeAffinity` с
`requiredDuringSchedulingIgnoredDuringExecution` по `kubernetes.io/hostname`
со значениями `nuc1`, `nuc2` (как у `raspisatr-db` и `vminsert`/`vmselect`).

#### Scenario: Манифесты содержат nodeAffinity nuc1 и nuc2

- **WHEN** выполняют
  `kubectl kustomize k8s/raspisatr | rg -A8 'nodeAffinity'`
- **THEN** в выводе у `api`, `dialog-service` и `valkey` есть
  `requiredDuringSchedulingIgnoredDuringExecution` с `key: kubernetes.io/hostname`,
  `operator: In`, `values: [nuc1, nuc2]`

### Requirement: RollingUpdate dev-raspisatr не залипает при hard anti-affinity

Deployment'ы `api` и `dialog-service` SHALL задавать
`spec.strategy.rollingUpdate.maxUnavailable: 1`, чтобы при hard anti-affinity
на двух доступных нодах (`nuc1`/`nuc2`) выкат новой версии образа заменял
реплики по одной и не оставался в `Pending` из-за `maxUnavailable=0`.

#### Scenario: Стратегия обновления допускает замену одной реплики

- **WHEN** выполняют
  `kubectl -n dev-raspisatr get deploy api -o jsonpath='{.spec.strategy.rollingUpdate.maxUnavailable}'`
  и то же для `deploy/dialog-service`
- **THEN** оба вывода равны `1`, а `kubectl -n dev-raspisatr rollout status
  deploy/api --timeout=180s` и `deploy/dialog-service` завершаются успешно
  (две реплики `Ready` на разных нодах)

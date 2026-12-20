# cluster/cilium-operator-ha Specification

## Purpose

`cilium-operator` отказоустойчив: две реплики на разных нодах с PDB и
requests/limits с запасом сохраняют лидера IPAM/BGP/Gateway API при отказе
одного пода или ноды.

## Requirements

### Requirement: cilium-operator имеет две реплики на разных нодах и PDB

`cilium-operator` в `kube-system` SHALL иметь две реплики, размещённые на разных
нодах (anti-affinity по `kubernetes.io/hostname`), и PodDisruptionBudget с
`minAvailable: 1`, чтобы добровольное вытеснение или отказ одной ноды не
оставляли кластер без оператора.

#### Scenario: Deployment имеет replicas 2 и оба пода Running на разных нодах

- **WHEN** выполняют
  `kubectl -n kube-system get deploy cilium-operator -o jsonpath='{.spec.replicas}'`
  и `kubectl -n kube-system get pods -l io.cilium/app=operator -o wide`
- **THEN** первая команда возвращает `2`, а вывод второй содержит два пода
  `cilium-operator-*` в статусе `Running` с `READY 1/1` на двух разных нодах
  (`NODE` различается)

#### Scenario: PodDisruptionBudget разрешает вытеснение только одного пода

- **WHEN** выполняют
  `kubectl -n kube-system get pdb cilium-operator -o custom-columns='NAME:.metadata.name,MIN:.spec.minAvailable,ALLOWED:.status.disruptionsAllowed'`
- **THEN** вывод содержит строку `cilium-operator 1 1` (`MIN` = `1`,
  `ALLOWED` = `1`)

#### Scenario: Лидер остаётся после удаления одного пода

- **WHEN** удаляют один из подов оператора
  (`kubectl -n kube-system delete pod <один-из-подов-оператора>`) и ждут
  пересоздания/выбора лидера до 120 с, затем проверяют
  `kubectl -n kube-system get lease cilium-operator-resource-lock -o jsonpath='{.spec.holderIdentity}'`
  и `cilium status | rg 'Operator'`
- **THEN** lease содержит идентификатор одного из живых подов/нод,
  `cilium status` показывает `Operator: OK`, а
  `kubectl -n kube-system get pods -l io.cilium/app=operator` — два пода
  `Running` с `READY 1/1` (новый под создан вместо удалённого)

### Requirement: cilium-operator имеет requests/limits с запасом

Контейнер `cilium-operator` SHALL задавать `requests` (`cpu: 100m`,
`memory: 128Mi`) и `limits` (`cpu: 500m`, `memory: 256Mi`), чтобы QoS был
`Burstable` с запасом по памяти над наблюдаемым потреблением (~84Mi) и по CPU
над пиками реконсиляции.

#### Scenario: Deployment содержит новые requests и limits

- **WHEN** выполняют
  `kubectl -n kube-system get deploy cilium-operator -o jsonpath='{.spec.template.spec.containers[0].resources}{"\n"}'`
- **THEN** вывод содержит `map[limits:map[cpu:500m memory:256Mi]
  requests:map[cpu:100m memory:128Mi]]`

#### Scenario: Под оператора имеет QoS Burstable и не в OOMKilled

- **WHEN** выполняют
  `kubectl -n kube-system get pods -l io.cilium/app=operator -o custom-columns='NAME:.metadata.name,QOS:.status.qosClass,LAST:.status.containerStatuses[0].lastState.terminated.reason'`
- **THEN** для обоих подов `QOS` = `Burstable`, а `LAST` пуст или не равен
  `OOMKilled`

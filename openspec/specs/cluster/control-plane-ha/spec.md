# cluster/control-plane-ha Specification

## Purpose

Отказоустойчивость control-plane: static-поды управления кластером, включая
kube-vip с VIP API `192.168.88.2:6443`, имеют системный приоритет и
гарантированные requests/limits, чтобы при давлении на ноду они не вытеснялись
раньше прикладных подов и API оставался доступен.

## Requirements

### Requirement: kube-vip static pod имеет requests/limits и системный приоритет
Static pod kube-vip на каждой control-plane ноде SHALL задавать
`resources.requests` (`cpu: 20m`, `memory: 64Mi`), `resources.limits`
(`cpu: 200m`, `memory: 128Mi`) и `priorityClassName: system-node-critical`,
чтобы QoS был `Burstable`, а приоритет совпадал с остальными control-plane
static-подами.

#### Scenario: Все поды kube-vip имеют requests, limits и QoS Burstable

- **WHEN** выполняют
  `kubectl -n kube-system get pods -o custom-columns='NAME:.metadata.name,REQ:.spec.containers[0].resources.requests,LIM:.spec.containers[0].resources.limits,QOS:.status.qosClass' | rg '^kube-vip-'`
- **THEN** вывод содержит три пода `kube-vip-nuc1`, `kube-vip-nuc2`,
  `kube-vip-nuc3`, у каждого `REQ` = `map[cpu:20m memory:64Mi]`,
  `LIM` = `map[cpu:200m memory:128Mi]`, `QOS` = `Burstable`

#### Scenario: kube-vip имеет приоритет system-node-critical

- **WHEN** выполняют
  `kubectl -n kube-system get pods -o custom-columns='NAME:.metadata.name,PRIORITYCLASS:.spec.priorityClassName,PRIORITY:.spec.priority' | rg '^kube-vip-'`
- **THEN** у всех трёх подов `PRIORITYCLASS` = `system-node-critical`,
  `PRIORITY` = `2000001000` (как у `etcd-*`, `kube-apiserver-*`)

#### Scenario: Манифест-источник содержит значения

- **WHEN** выполняют
  `rg -n 'priorityClassName|resources:|cpu: 20m|memory: 64Mi|cpu: 200m|memory: 128Mi' k8s/kube-vip/kube-vip.yaml`
- **THEN** вывод содержит `priorityClassName: system-node-critical`,
  `resources:`, `cpu: 20m`, `memory: 64Mi`, `cpu: 200m`, `memory: 128Mi`

#### Scenario: VIP и API доступны после раскатки

- **WHEN** после обновления манифеста на нодах выполняют
  `curl -k https://192.168.88.2:6443/livez`,
  `kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}'`
  и `kubectl -n kube-system get pods | rg '^kube-vip-'`
- **THEN** `livez` возвращает `ok`, `holderIdentity` — одна из нод
  `nuc1`/`nuc2`/`nuc3`, все три пода `kube-vip-*` в `Running` без роста
  `RESTARTS`, VIP висит ровно на одной ноде (лидере)

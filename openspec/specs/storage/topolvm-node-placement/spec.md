# storage/topolvm-node-placement Specification

## Purpose

Размещение подов CSI-плагина TopoLVM (DaemonSet'ы `topolvm-lvmd-0`,
`topolvm-node` и Deployment `topolvm-controller`) при taint
`dedicated=blocked:NoSchedule` на `nuc3`: платформенные DaemonSet'ы остаются
штатными подами всех трёх нод и не дают misscheduled-подов (алерт
`KubeDaemonSetMisScheduled`), а контроллер ограничен двумя репликами на
`nuc1`/`nuc2`, чтобы не добавлять нагрузку на маленькую отгороженную `nuc3`.

## Requirements

### Requirement: DaemonSet'ы TopoLVM tolerate taint dedicated на nuc3

DaemonSet'ы `topolvm-lvmd-0` и `topolvm-node` в namespace `topolvm-system`
SHALL иметь toleration на taint `dedicated=blocked:NoSchedule`
(`key: dedicated`, `operator: Exists`, `effect: NoSchedule`), чтобы поды
оставались штатно запланированными на всех трёх нодах (`nuc1`, `nuc2`,
`nuc3`) и не считались misscheduled при taint `dedicated=blocked:NoSchedule` на
`nuc3`.

#### Scenario: DaemonSet'ы TopoLVM имеют misscheduled 0 и desired 3

- **WHEN** выполняют
  `kubectl -n topolvm-system get ds -o custom-columns='NAME:.metadata.name,DESIRED:.status.desiredNumberScheduled,CURRENT:.status.currentNumberScheduled,READY:.status.numberReady,MISSCHED:.status.numberMisscheduled'`
- **THEN** для `topolvm-lvmd-0` и `topolvm-node` вывод содержит
  `DESIRED` = `3`, `CURRENT` = `3`, `READY` = `3`, `MISSCHED` = `0`

#### Scenario: Поды TopoLVM работают на всех трёх нодах

- **WHEN** выполняют
  `kubectl -n topolvm-system get pods -l 'app.kubernetes.io/component in (lvmd,node)' -o custom-columns='NAME:.metadata.name,NODE:.spec.nodeName,READY:.status.containerStatuses[*].ready'`
  и `kubectl -n topolvm-system get ds topolvm-node -o jsonpath='{.spec.template.spec.tolerations}'`
- **THEN** вывод содержит поды на `nuc1`, `nuc2` и `nuc3`, все `ready` = `true`,
  а `tolerations` содержат `{"effect":"NoSchedule","key":"dedicated","operator":"Exists"}`

#### Scenario: Алерт KubeDaemonSetMisScheduled по TopoLVM не активен

- **WHEN** выполняют
  `curl -s --resolve alertmanager.homelab.lan:443:192.168.88.212 'https://alertmanager.homelab.lan/api/v2/alerts?filter=namespace%3Dtopolvm-system' | jq length`
  и `kubectl get node nuc3 -o jsonpath='{.status.conditions[?(@.type=="MemoryPressure")].status}'`
- **THEN** первый вывод — `0` (активных алертов в `topolvm-system` нет),
  второй — `False`

### Requirement: Контроллер TopoLVM — 2 реплики на nuc1 и nuc2

Deployment `topolvm-controller` в namespace `topolvm-system` SHALL иметь
`spec.replicas: 2` (`controller.replicaCount: 2` в `k8s/storage/topolvm/values.yaml`),
а его поды SHALL работать только на `nuc1` и `nuc2` (без `nuc3`), потому что
`nuc3` отгорожена taint `dedicated=blocked:NoSchedule` и ограничена по памяти.

#### Scenario: В values и кластере контроллер имеет 2 реплики

- **WHEN** выполняют
  `rg -n 'replicaCount' k8s/storage/topolvm/values.yaml` и
  `kubectl -n topolvm-system get deploy topolvm-controller -o jsonpath='{.spec.replicas}{" "}{.status.readyReplicas}'`
- **THEN** вывод из репозитория содержит `replicaCount: 2`, а из кластера — `2 2`

#### Scenario: Поды контроллера не попадают на nuc3

- **WHEN** выполняют
  `kubectl -n topolvm-system get pods -l app.kubernetes.io/component=controller -o custom-columns='NAME:.metadata.name,NODE:.spec.nodeName'`
- **THEN** вывод содержит ровно две строки с `NODE` = `nuc1` и `nuc2`, без
  `nuc3`

#### Scenario: Образ и StorageClass не изменились

- **WHEN** выполняют
  `kubectl -n topolvm-system get pods -l app.kubernetes.io/component=controller -o jsonpath='{range .items[*]}{.spec.containers[0].image}{"\n"}{end}'`
  и `kubectl get storageclass topolvm-thin -o jsonpath='{.provisioner}{" "}{.volumeBindingMode}'`
- **THEN** все образы — `topolvm-with-sidecar:0.43.0` (с дайджестом), а
  StorageClass — `topolvm.io WaitForFirstConsumer`

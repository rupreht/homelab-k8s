# Proposal

## Why

На `nuc3` стоит taint `dedicated=blocked:NoSchedule` (защита маленькой ноды
4 CPU / ~3.9 GiB от прикладных и stateful-нагрузок). DaemonSet'ы TopoLVM
(`topolvm-lvmd-0`, `topolvm-node`) в `k8s/storage/topolvm/values.yaml` имеют
только toleration на `node-role.kubernetes.io/control-plane:NoSchedule`, поэтому
DaemonSet-контроллер считает, что поды должны работать лишь на двух нодах
(`desiredNumberScheduled: 2`), хотя старые поды на `nuc3` продолжают жить
(`numberMisscheduled: 1`). Это даёт постоянный алерт
`KubeDaemonSetMisScheduled [topolvm-system] (warning)`.

TopoLVM — платформенный CSI-демон, а не прикладная нагрузка: в каноне
`cluster/node-memory-resilience` `topolvm-node`/`topolvm-lvmd` перечислены как
штатные поды `nuc3`, а остальные платформенные DaemonSet'ы (`cilium`,
`cilium-envoy`, `node-exporter`, `otel-agent-collector`) уже tolerate все
tainty. Рассогласование появилось после ручного добавления taint на `nuc3`.

## What Changes

- `k8s/storage/topolvm/values.yaml`: в `lvmd.tolerations` и `node.tolerations`
  добавляется toleration на taint `dedicated=blocked:NoSchedule`
  (`key: dedicated`, `operator: Exists`, `effect: NoSchedule`).
- `k8s/storage/topolvm/values.yaml`: `controller.replicaCount` приводится к
  фактическому состоянию кластера — `2` (контроллер работает на `nuc1`/`nuc2`;
  третья реплика не нужна и не планируется на отгороженную `nuc3`).
- Раскатка: `helm upgrade --install` чартом `topolvm/topolvm` 17.4.0 с
  обновлёнными values (DaemonSet'ы перезапускаются по одному, `maxUnavailable: 1`).
- Спека `storage/topolvm-node-placement`: DaemonSet'ы TopoLVM tolerate taint
  `dedicated` и не дают misscheduled подов; контроллер — 2 реплики на
  `nuc1`/`nuc2`.
- Документация: `k8s/storage/topolvm/README.md`, `docs/plan.md`,
  `docs/versions.md` (запись проверки).

## Capabilities

### New Capabilities

- `storage/topolvm-node-placement`: размещение подов TopoLVM при taint
  `dedicated=blocked:NoSchedule` на `nuc3` и число реплик контроллера.

### Modified Capabilities

<!-- нет: существующие спеки не меняются -->

## Impact

- затрагиваемые пути репозитория: `k8s/storage/topolvm/values.yaml`,
  `k8s/storage/topolvm/README.md`, `docs/plan.md`, `docs/versions.md`,
  `openspec/specs/storage/topolvm-node-placement/spec.md` (через дельта-спеку
  change).
- внешние эффекты: `helm upgrade` релиза `topolvm` в `topolvm-system`;
  перезапуск подов `topolvm-lvmd-0` и `topolvm-node` по одному на ноду
  (`maxUnavailable: 1`), контроллер остаётся на 2 репликах; PVC/PV, StorageClass,
  LV и образ `topolvm-with-sidecar:0.43.0` не меняются; taint на `nuc3` не
  снимается; новых образов/чартов/LB-IP нет, закрытый контур не затрагивается.
- ёмкость: `topolvm-lvmd-0` ~15–21Mi и `topolvm-node` ~47–65Mi на `nuc3` уже
  работают (штатные платформенные поды); новых подов на `nuc3` не добавляется.

## Вне области

- Снятие или изменение taint `dedicated=blocked:NoSchedule` на `nuc3`.
- Перенос прикладных или stateful-нагрузок (`vmstorage`, `tempo`, `registry`,
  CNPG, Keycloak) на `nuc3`.
- Добавление toleration на `dedicated` контроллеру `topolvm-controller`
  (контроллер остаётся на `nuc1`/`nuc2`, 2 реплики).
- Изменение версии чарта/образа TopoLVM, thin-pool, `spare-gb`,
  `overprovision-ratio` и StorageClass.

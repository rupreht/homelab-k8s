# Design

## Context

См. `proposal.md`. Факты на 24.12.2026 (живой кластер `dev-raspisatr`):

- `api` (2 реплики) и `dialog-service` (2 реплики): в манифестах
  `podAntiAffinity.preferredDuringSchedulingIgnoredDuringExecution`
  (`weight: 100`, `topologyKey: kubernetes.io/hostname`), `nodeAffinity` нет;
  `strategy` не задан (дефолт RollingUpdate `maxUnavailable: 25%`,
  `maxSurge: 25%` → при 2 репликах `0` и `1`);
- `valkey` (CR `hyperspike.io/v1`, `standalone: true`, `replicas: 1` — итого
  2 пода: primary + replica): `spec.affinity` содержит только `nodeAffinity`
  `nuc1`/`nuc2`; CRD оператора документирует, что `affinity` **заменяет**
  дефолтный preferred anti-affinity оператора;
- после вывода `nuc1` (24.12.2026): `api` и `dialog-service` разъехались
  (preferred сработал, обе ноды доступны), а `valkey-0` и `valkey-1` оба на
  `nuc2`; PVC `valkey-data-valkey-0` и `valkey-data-valkey-1` оба привязаны к
  PV с `topology.topolvm.io/node=nuc2` (TopoLVM — локальные тома);
- `raspisatr-db` (CNPG): `enablePodAntiAffinity: true`,
  `podAntiAffinityType: required`, `topologyKey: kubernetes.io/hostname`,
  `nodeAffinity` `nuc1`/`nuc2` — уже соответствует требованию;
- доступные для прикладных подов ноды — только `nuc1` и `nuc2`: `nuc3`
  имеет taint `dedicated=blocked:NoSchedule` (4 CPU / ~3.9 GiB, см.
  `cluster/node-memory-resilience`);
- образец hard anti-affinity + `nodeAffinity` + RollingUpdate с
  `maxUnavailable: 1` в репозитории — `vminsert`/`vmselect`/`vmstorage` в
  `k8s/monitoring/victoriametrics.yaml` (комментарий про залипание выката в
  `Pending` при `maxUnavailable=0`).

## Goals / Non-Goals

**Goals:**
- Реплики `api`, `dialog-service`, `valkey` не могут быть размещены на одной
  ноде (required anti-affinity по `kubernetes.io/hostname`).
- Выкат обновлений этих Deployment'ов не залипает в `Pending` при hard
  anti-affinity на двух нодах.

**Non-Goals:**
- Использование `nuc3` для прикладных нагрузок (см. «Вне области» proposal).
- Изменение `ops`/`webui` (`replicas: 1`), `disabled-units.yaml`, CNPG.

## Decisions

### 1. `api`/`dialog-service`: required anti-affinity + `nodeAffinity` + `maxUnavailable: 1`

`k8s/raspisatr/api.yaml`, `k8s/raspisatr/dialog-service.yaml`:

```yaml
spec:
  replicas: 2
  strategy:
    rollingUpdate:
      maxUnavailable: 1
  template:
    spec:
      affinity:
        podAntiAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
            - labelSelector:
                matchLabels:
                  app.kubernetes.io/name: raspisatr-api   # или raspisatr-dialog-service
              topologyKey: kubernetes.io/hostname
        nodeAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
            nodeSelectorTerms:
              - matchExpressions:
                  - key: kubernetes.io/hostname
                    operator: In
                    values: [nuc1, nuc2]
```

- `required` вместо `preferred` — единственный способ запретить co-location:
  планировщик обязан оставить вторую реплику `Pending`, если единственная
  свободная нода занята первой репликой;
- `nodeAffinity` `nuc1`/`nuc2` — явная фиксация множества нод (как у
  `db-cluster.yaml`, `valkey.yaml`, `vminsert`/`vmselect`), не зависит от
  taint `nuc3`;
- `strategy.rollingUpdate.maxUnavailable: 1` — при дефолтном
  `maxUnavailable=0`/`maxSurge=1` новый под не может встать на занятые двумя
  репликами ноды и выкат навсегда остаётся в `Pending` (старые поды не
  удаляются, т.к. `maxUnavailable=0`). `maxUnavailable: 1` разрешает сначала
  погасить одну старую реплику, затем поднять новую на освободившейся ноде.
  Альтернатива `maxSurge: 0` тоже работает, но `maxUnavailable: 1` — уже
  принятый в репозитории паттерн (`vminsert`).

### 2. `valkey`: required anti-affinity + `topologySpreadConstraints`

`k8s/raspisatr/valkey.yaml` и `k8s/valkey/examples/valkey-ha.yaml`, в
существующий `spec.affinity` добавляется:

```yaml
  affinity:
    podAntiAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        - labelSelector:
            matchLabels:
              app.kubernetes.io/name: valkey
          topologyKey: kubernetes.io/hostname
    nodeAffinity: ...   # nuc1/nuc2 — без изменений
  topologySpreadConstraints:
    - maxSkew: 1
      topologyKey: kubernetes.io/hostname
      whenUnsatisfiable: DoNotSchedule
```

- CRD оператора: `affinity` заменяет его дефолтный preferred anti-affinity;
  добавление required-терма в тот же `spec.affinity` сохраняет `nodeAffinity`
  и делает разведение primary/реплики обязательным;
- `topologySpreadConstraints` — явное правило распределения **на первый
  старт** (и при пересоздании пода): CRD оператора документирует, что
  констрейнт без `labelSelector` селектит поды этого кластера (оператор сам
  подставляет селектор), поэтому правило не зависит от точного набора меток
  подов; `maxSkew: 1` + `DoNotSchedule` не даёт второму поду встать на ноду,
  где уже есть первый (при выводе ноды — `Pending`, а не co-location);
  применяется поверх `affinity` (не конфликтует с required anti-affinity);
- тот же дефект был в HA-примере для команд
  `k8s/valkey/examples/valkey-ha.yaml`: `spec.affinity` с одним `nodeAffinity`
  заменял дефолтный preferred anti-affinity оператора — при копировании
  примера поды могли сесть на одну ноду; правило добавлено и туда, и в
  `k8s/valkey/README.md`.

### 3. Живое применение и перенос PVC реплики Valkey

- `api`/`dialog-service`: `kubectl apply -f k8s/raspisatr/api.yaml -f
  k8s/raspisatr/dialog-service.yaml` (или `kubectl kustomize k8s/raspisatr |
  kubectl apply -f -`); RollingUpdate пересоздаёт поды по одному, каждый
  встаёт на свою ноду (`nuc1`/`nuc2`).
- `valkey`: сейчас оба PVC (`valkey-data-valkey-0`, `valkey-data-valkey-1`)
  привязаны к PV на `nuc2` (последствие вывода `nuc1` 24.12.2026). С
  required anti-affinity под `valkey-1` не сможет встать на `nuc2` (там
  `valkey-0`), а его PVC привязан к `nuc2` → бесконечный `Pending`. Поэтому
  перед/вместе с применением CR нужно пересоздать PVC **реплики**:
  1. `kubectl -n dev-raspisatr delete pod valkey-1`;
  2. `kubectl -n dev-raspisatr delete pvc valkey-data-valkey-1` (Retain:
     старый PV остаётся `Released`, данные реплики не нужны — она
     ресинкается с primary);
  3. `kubectl apply -f k8s/raspisatr/valkey.yaml` — оператор пересоздаёт
     `valkey-1` с новым PVC на `nuc1` и (при необходимости) перекатывает
     `valkey-0` (PVC на `nuc2`, остаётся primary);
  4. проверить `hyperspike.io/role=primary|replica`, `NODE` = `nuc2`/`nuc1`,
     `valkey_cluster_ready == 1`.
  Данные primary (`valkey-0`, PVC на `nuc2`) не затрагиваются; удаление PVC
  реплики и пересоздание пода `valkey-1` — согласуемая с оператором
  деструктивная операция (выполняется только после подтверждения).

### 4. Откат

- Git: revert коммита change (манифесты возвращаются к preferred
  anti-affinity / без anti-affinity у Valkey); `kubectl apply`/синк ArgoCD.
- Живой кластер: `kubectl apply` прежних манифестов перекатывает
  Deployment'ы и Valkey CR; удалённый PVC `valkey-data-valkey-1` и его
  `Released` PV остаются (PV с Retain можно удалить вручную
  `kubectl delete pv <имя>`, если нужен чистый откат).
- Остаётся после отката: `Released` PV от `valkey-data-valkey-1` (если не
  удалён), PVC `valkey-data-valkey-1` на новой ноде.

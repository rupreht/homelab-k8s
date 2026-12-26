# Proposal

## Why

В `dev-raspisatr` при выводе из работы `nuc1` или `nuc2` (drain/reboot) все
поды с двумя репликами оказываются на одной оставшейся ноде:

- `api` и `dialog-service` (`k8s/raspisatr/api.yaml`, `dialog-service.yaml`)
  используют только `preferredDuringSchedulingIgnoredDuringExecution`
  anti-affinity — планировщик «предпочитает» разводить реплики, но при
  отсутствии второй доступной ноды спокойно ставит обе на одну;
- `valkey` (`k8s/raspisatr/valkey.yaml`): `spec.affinity` оператора
  hyperspike заменяет его дефолтный preferred anti-affinity, а в CR задан
  только `nodeAffinity` (`nuc1`/`nuc2`) — в результате оба пода
  (`valkey-0` primary и `valkey-1` replica) стоят на `nuc2` (проверено
  24.12.2026 после вывода `nuc1`: оба PVC `valkey-data-valkey-0/-1` на
  `nuc2`).

Теряется весь смысл второй реплики: падение/вывод оставшейся ноды уносит и
primary, и реплику (у `valkey` — вместе с HA-контуром), а обновление образов
идёт без запаса по отказоустойчивости.

## What Changes

- `k8s/raspisatr/api.yaml`, `k8s/raspisatr/dialog-service.yaml`: preferred
  anti-affinity → **required** anti-affinity по `kubernetes.io/hostname`
  (реплики не могут оказаться на одной ноде), добавлен `nodeAffinity`
  `nuc1`/`nuc2` (как у `db-cluster.yaml`/`valkey.yaml`, `nuc3` отгорожена
  taint `dedicated=blocked`), и `strategy.rollingUpdate.maxUnavailable: 1` —
  иначе RollingUpdate при `maxUnavailable=0`/`maxSurge=1` с hard
  anti-affinity на двух нодах залипает в `Pending` (как у `vminsert`,
  `k8s/monitoring/victoriametrics.yaml`).
- `k8s/raspisatr/valkey.yaml` и `k8s/valkey/examples/valkey-ha.yaml`: в `spec.affinity` добавлен
  `podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution` по
  `app.kubernetes.io/name=valkey` и `kubernetes.io/hostname`, а также
  `topologySpreadConstraints` (`maxSkew: 1`, `topologyKey:
  kubernetes.io/hostname`, `whenUnsatisfiable: DoNotSchedule`, без
  `labelSelector` — оператор сам селектит поды кластера): явное правило на
  первый старт, primary и реплика не могут случайно сесть на одну ноду.
  Пример для команд (`k8s/valkey/examples/valkey-ha.yaml`) страдал той же
  проблемой: `affinity` с одним `nodeAffinity` заменял дефолтный preferred
  anti-affinity оператора.
- Документация: `k8s/raspisatr/README.md`, `k8s/valkey/README.md` — описание hard anti-affinity и
  `topologySpreadConstraints`, поведения при выводе ноды (вторая реплика `Pending` до возврата ноды) и
  проверок.
- Применение на живом кластере: `api`/`dialog-service` — `kubectl apply`
  (RollingUpdate пересоздаёт поды, по одному на ноду); для `valkey` — сначала
  перенос PVC реплики `valkey-data-valkey-1` на `nuc1` (сейчас оба PVC на
  `nuc2`, см. design), затем применение CR.

## Capabilities

### New Capabilities

<!-- нет: меняется существующая спека cluster/node-memory-resilience -->

### Modified Capabilities

- `cluster/node-memory-resilience`: добавляется требование жёсткого
  разведения реплик `dev-raspisatr` (`api`, `dialog-service`, `valkey`) по
  разным нодам (`nuc1`/`nuc2`) и требование RollingUpdate, не залипающего в
  `Pending` при hard anti-affinity.

## Impact

- затрагиваемые пути репозитория: `k8s/raspisatr/api.yaml`,
  `k8s/raspisatr/dialog-service.yaml`, `k8s/raspisatr/valkey.yaml`,
  `k8s/valkey/examples/valkey-ha.yaml`, `k8s/valkey/README.md`,
  `k8s/raspisatr/README.md`.
- внешние эффекты: применение обновляет Deployment'ы `api` и
  `dialog-service` в `dev-raspisatr` (кратковременный перезапуск подов,
  по одному; `maxUnavailable: 1`), Valkey CR — пересоздание подов оператором
  (нужен перенос PVC реплики `valkey-data-valkey-1` на `nuc1`, данные
  primary `valkey-0` не теряются, реплика ресинкается); новых
  образов/портов/DNS/LB-IP нет.
- доступ: не затрагивается.
- компромисс: при выводе одной из нод `nuc1`/`nuc2` вторая реплика
  `api`/`dialog-service`/`valkey` остаётся `Pending` до возврата ноды —
  это осознанная плата за запрет co-location (HA-ноды всего две: `nuc3`
  отгорожена taint `dedicated=blocked`).

## Вне области

- Разрешение прикладным нагрузкам `nuc3` (снятие taint `dedicated=blocked`) —
  отдельное решение, спека `cluster/node-memory-resilience` запрещает
  прикладные/stateful-нагрузки на `nuc3`.
- `ops` и `webui` (`replicas: 1`) — разводить нечего; `disabled-units.yaml`
  (`replicas: 0`) — не трогаем.
- `raspisatr-db` (CNPG) — уже `podAntiAffinityType: required` + `nodeAffinity`
  `nuc1`/`nuc2`, изменений не требует.
- Топология/кворум etcd (`nuc3` остаётся control-plane), репликация TopoLVM.

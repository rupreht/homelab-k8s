# Proposal

## Why

Valkey в `dev-raspisatr` хранит сессии диалога и лимит попыток входа, но
развёрнут одиночным сервером: один под и один PVC на локальном TopoLVM. Падение
пода или ноды, а также рестарт при обновлении — простой сессий и сброс лимитов
входа. Нужна отказоустойчивость **без шардирования и без прокси/Sentinel**:
реплика с автоматическим failover, прозрачная для приложений (адрес
`valkey.<ns>.svc:6379` и клиентский код не меняются). В `hyperspike/valkey-operator`
v0.7.0 (24.12.2026) появился режим `standalone: true` + `replicas: N` без
`sentinel`: оператор сам управляет репликацией и failover, а Service следует за
primary — это дешевле Sentinel+HAProxy (нет 3 сентинелов, 2 HAProxy и образа
HAProxy в закрытом контуре).

## What Changes

- **Обновление оператора `valkey-operator` 0.6.0 → 0.7.0** (чарт
  `valkey-operator-0.7.0.tgz`, app `v0.7.0`, образ
  `hyperspike/valkey-operator:v0.7.0`): CRD обновляются из `crds/` чарта
  (Helm их не апгрейдит), пины — в `images/common/images.list`,
  `docs/versions.md`, офлайн-набор (`images/onprem/build.sh`,
  `images/cloud/scripts/05-assets.sh`), образ — в приватный registry.
- **Оператор становится HA**: `controllerManager.replicas: 2` +
  `topologySpreadConstraints` по `kubernetes.io/hostname` (`nuc1`/`nuc2`) в
  `k8s/valkey/operator-values.yaml`; leader election уже в чарте
  (`--leader-elect`), перехват лидерства ~15 с — «пока оператор лежит, failover
  не происходит» перестаёт быть единой точкой отказа.
- **`Valkey` в `dev-raspisatr` переводится на `standalone: true` + `replicas: 1`**
  (без `sentinel`): 1 primary + 1 реплика, Service `valkey:6379` следует за
  меткой `hyperspike.io/role=primary`, `anonymousAuth: true` и адрес/порт
  сохраняются; **BREAKING (эксплуатационно)** — `replicas` у standalone нельзя
  перевести `0 → >0` без пересоздания CR (`delete` + `apply`, PVC `Retain`
  сохраняет данные), короткий разрыв сессий на dev-стенде.
- **HA-пример для команд** `k8s/valkey/examples/valkey-ha.yaml` (тот же режим,
  `anonymousAuth: false`, 1 реплика, ресурсы, PVC 1Gi, метрики, Cilium) и
  обновление комментариев/README: когда брать HA, а когда хватает standalone,
  риски (async-репликация, TopoLVM, зависимость failover от оператора/API).
- Наблюдаемость без новых правил: экспортёры обоих серверов (`9121`),
  `valkey_cluster_ready`, `valkey_failovers_total{reason=…}`, существующие
  алерты `ValkeyUnavailable`/`ValkeyNotReady`/`ValkeyOperatorDown`.

## Capabilities

### New Capabilities

<!-- нет: поведение расширяет существующую способность cluster/valkey-operator -->

### Modified Capabilities

- `cluster/valkey-operator`: требования к HA-режиму без шардирования и без
  прокси (operator-driven failover standalone-реплик), к HA самого оператора
  (2 реплики с leader election), к закрытому контуру и наблюдаемости,
  пересозданию CR с сохранением данных и идемпотентности.

## Impact

- Пути репозитория: `k8s/raspisatr/valkey.yaml`,
  `k8s/valkey/operator-values.yaml`, новый `k8s/valkey/examples/valkey-ha.yaml`,
  `k8s/valkey/examples/valkey.yaml` (комментарий), `k8s/valkey/README.md`,
  `k8s/raspisatr/README.md`, `images/common/images.list`,
  `images/onprem/build.sh`, `images/cloud/scripts/05-assets.sh`,
  `docs/versions.md`, `docs/plan.md`.
- Внешние эффекты: новых публикаций вне кластера нет. В namespace инстанса
  появляются `Service valkey-replicas:6379` (чтение с реплик), `ConfigMap
  valkey-primary-state`, второй PVC 1Gi (`valkey-data-valkey-1`, квота 6/60Gi
  позволяет), метки `hyperspike.io/role` на подах; в `valkey-operator-system`
  — второй под оператора (10m/64Mi) и Lease; в приватный registry загружается
  образ `hyperspike/valkey-operator:v0.7.0`, в офлайн-набор — чарт 0.7.0.
- Эксплуатация: `dev-raspisatr` пересоздаёт `Valkey` (короткий разрыв сессий);
  Argo CD Application `raspisatr` синхронизируется вручную (порядок — в
  design.md).

## Вне области

- Шардирование (`nodes > 1`, cluster mode), решардинг.
- Sentinel и HAProxy (`spec.sentinel`), Sentinel-клиенты.
- `externalAccess`, TLS/mTLS, `workloadModel: PerNode`, `takeoverPolicy`.
- `min-replicas-to-write` и синхронная репликация (осознанный выбор в пользу
  доступности; потеря последних записей при аварии фиксируется в рисках).
- S3-бэкапы, гео-репликация, HA других инстансов и платформенный инстанс.
- Автоматизация обновления CRD при helm upgrade (применяются вручную из
  `crds/` чарта, как и раньше).

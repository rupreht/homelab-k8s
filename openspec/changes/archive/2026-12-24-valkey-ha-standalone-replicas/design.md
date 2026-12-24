# Design

## Context

См. `proposal.md` — «Why». Исходное состояние и ограничения:

- Оператор `hyperspike/valkey-operator` **v0.6.0** (чарт 0.6.0) установлен
  cluster-wide в `valkey-operator-system`, `controllerManager.replicas: 1`,
  args `--leader-elect`, `LeaderElectionID: 4ca2c877.hyperspike.io`
  (`cmd/manager/main.go` v0.7.0), RBAC leader election — шаблон чарта
  `leader-election-rbac.yaml`. CRD `valkeys.hyperspike.io` v0.6.0 умеет только
  `sentinel` (HA с 3 сентинелами + 2 HAProxy и образом `haproxy:3.4.10-alpine`,
  которого нет в закрытом контуре).
- `v0.7.0` (24.12.2026, PR #554) добавляет `standalone: true` + `replicas: N`
  **без** `sentinel`: оператор метит поды `hyperspike.io/role=primary|replica`,
  Service `<name>:6379` селектит primary, `<name>-replicas:6379` — реплики,
  `ConfigMap <name>-primary-state` хранит последнего primary; failover делает
  оператор (`FAILOVER TO` при плановой остановке, promote реплики с наибольшим
  offset после `FailoverAfter = 10s` при потере primary); Sentinel/HAProxy не
  запускаются (`docs/standalone-replicas.md`, `internal/resources/replication.go`,
  `internal/controller/failover.go`).
- Инстанс `dev-raspisatr/valkey`: `standalone: true`, `replicas: 0`,
  `anonymousAuth: true`, PVC 1Gi `topolvm-thin-retain`, `rdb+aof`,
  `nodeAffinity` `[nuc1, nuc2]`, метрики `release=monitoring`; приложения ходят
  на `valkey.dev-raspisatr.svc.cluster.local:6379` без пароля.
- Ноды: `nuc1`/`nuc2` — 8 CPU / 12–16Gi; `nuc3` — 4 CPU / allocatable ~3.2Gi,
  taint `dedicated=blocked:NoSchedule`; все три — control-plane (etcd 2/3).
- `dev-raspisatr`: PSS `restricted`, квота `tenant-quota` (`pods: 30`,
  `persistentvolumeclaims: 6`, `requests.cpu/memory: 16`, `requests.storage: 60Gi`);
  requests/limits обязательны у каждого контейнера.
- Закрытый контур: приватный registry `192.168.88.210:5000`, офлайн-набор
  образов `images/common/images.list`, чарты — `images/onprem/build.sh`,
  `images/cloud/scripts/05-assets.sh`.

## Goals / Non-Goals

**Goals:**

- Автоматический failover primary → реплика без шардирования, Sentinel и HAProxy;
  клиентский адрес/код не меняются.
- Оператор не единая точка отказа: 2 реплики с leader election на разных нодах.
- Закрытый контур: чарт/образ 0.7.0 в офлайн-наборе и registry, без новых
  зависимостей кроме самого оператора (HAProxy-образ не нужен).
- HA-пример для команд + перевод `dev-raspisatr` с проверкой сценариев.

**Non-Goals:**

- Шардирование/cluster mode, Sentinel-режим (`spec.sentinel`, HAProxy).
- Синхронная репликация/`min-replicas-to-write`, TLS, `externalAccess`,
  S3-бэкапы, `workloadModel: PerNode`, `takeoverPolicy`.
- Автоматический апгрейд CRD при `helm upgrade` (применяются вручную из `crds/`).

## Целевая среда

- Кластер homelab: Kubernetes v1.36.8, Cilium 1.20.5, TopoLVM 0.43.0
  (`topolvm-thin-retain`), Argo CD (`raspisatr` — синк ручной); оператор
  `valkey-operator` **0.7.0** в `valkey-operator-system` (2 реплики).
- `dev-raspisatr` (PSS `restricted`, `tenant-quota`) — рабочий стенд;
  `dev-demo` (`k8s/access/tenant.sh demo`) — проверка HA-примера, затем удаляется.
- Серверы Valkey — только `nuc1`/`nuc2` (`nodeAffinity`), по одному на ноду
  (оператор разводит реплику с primary); `nuc3` не используется.
- `valkey-operator-system` — 2 пода оператора: `nuc1` и `nuc2`
  (`topologySpreadConstraints` по hostname, `tolerations: []` — `nuc3` под
  taint).

## Пины и поставка (закрытый контур)

| Компонент | Пин | Источник пина / поставка |
| --- | --- | --- |
| Чарт `valkey-operator` | **0.7.0**, asset `valkey-operator-0.7.0.tgz`, `sha256:e12ef4dbaff164930be1b01a385d9fee3a1f493b0fdb95f4b038c4e7ba87075d` | релиз `hyperspike/valkey-operator v0.7.0` от 24.12.2026 (PR #554 «standalone replicas with operator-driven failover, no Sentinel»); SHA-256 снят с ассета 24.12.2026; в офлайн-наборе `images/onprem/build.sh` (`CHART_VALKEY_OPERATOR`), `images/cloud/scripts/05-assets.sh` (`CHARTS`), на нодах — `/opt/offline/charts/valkey-operator-0.7.0.tgz`; CRD — из `crds/` чарта вручную (`helm` их не апгрейдит). |
| Образ оператора | `ghcr.io/hyperspike/valkey-operator:v0.7.0@sha256:9112049da88337ec61d45dc4aca4a4076e10e903af21017ce5d3c69085546817` | manifest list, `crane digest` 24.12.2026; копия в `192.168.88.210:5000/hyperspike/valkey-operator:v0.7.0` через `crane copy` **без** `--platform` (сохраняет дайджест manifest list — как в `docs/versions.md` 23.12.2026); строка в `images/common/images.list` заменяет `v0.6.0`. |
| Valkey / экспортёр | `hyperspike/valkey:9.2.1@sha256:5c008379…`, `hyperspike/valkey-sidecar:v0.0.51@sha256:54bf27d1…` | без изменений: `Dockerfile.valkey` `VALKEY_VERSION ?= 9.2.1` и `config.exporterImage` чарта 0.7.0 те же; пины `k8s/valkey/operator-values.yaml` и CR сохраняются. |
| HAProxy | — | **не нужен**: режим `standalone` + `replicas` без `sentinel` не создаёт Sentinel/HAProxy. |

## Сетевые требования

- Наружу ничего не публикуется: `valkey`, `valkey-replicas`, `valkey-headless`,
  `valkey-metrics` — `ClusterIP`/headless; `Service` оператора (метрики
  `8443`) — `ClusterIP`.
- Cilium-политика инстанса (`internal/controller/networkpolicy.go` v0.7.0, без
  `sentinel`): `6379` — поды своего namespace (клиенты + репликация между
  серверами), оператор; `9121` — только `namespaceSelector`
  `kubernetes.io/metadata.name: monitoring` (VMAgent); `externalAccess` и LB не
  включаются.
- Репликация — внутри namespace по headless-DNS
  `valkey-<n>.valkey-headless.<ns>.svc` (стабильные имена, не pod IP).

## Decisions

### D1. `standalone: true` + `replicas: 1` без `sentinel` (operator-driven failover)

Оператор 0.7.0 сам управляет репликацией (`REPLICAOF` по стабильным DNS) и
failover'ом: метки `hyperspike.io/role=primary|replica`, Service `valkey:6379`
селектит primary, `valkey-replicas:6379` — реплики для чтения, `ConfigMap
valkey-primary-state` — последний primary. Клиент по-прежнему ходит на
`valkey.<ns>.svc:6379` обычным `redis.Options{Addr}`, `anonymousAuth: true`
сохраняется; **Sentinel и HAProxy не разворачиваются** (0 дополнительных подов
прокси/сентинелов, HAProxy-образ не нужен).

Альтернативы: `spec.sentinel` + HAProxy (0.6.0) — +5 подов, ~550m/704Mi
requests и новый образ в закрытом контуре; cluster mode — шардирование, требует
cluster-клиента (отклонено ранее); ручной Sentinel вне оператора — теряет
самообслуживание. Отклонены.

### D2. Топология: 1 primary + 1 реплика на `nuc1`/`nuc2`

`replicas: 1` — минимальная отказоустойчивая пара; оператор разводит реплику с
primary по нодам (реплика на другой ноде, `nuc3` под taint). `rdb+aof`
сохраняется: упавший primary с AOF поднимается сразу со своими записями (без
AOF оператор придерживал бы его до ~45 с до promotion). Failover: плановый
(`preStop` + `FAILOVER TO`) — без потери подтверждённых записей; аварийный —
promote реплики с максимальным replication offset через `FailoverAfter = 10s`
(асинхронная репликация → последние недоехавшие записи теряются).

### D3. Перевод существующего инстанса — пересозданием CR

CRD 0.7.0 (CEL): «a standalone Valkey cannot go between 0 replicas and some
after creation» — `replicas: 0 → 1` у существующего CR запрещён. Порядок:

1. `kubectl -n dev-raspisatr delete valkey valkey` — оператор удаляет
   StatefulSet/Service/CNP/Secret'ы; PVC `valkey-data-valkey-0` остаётся
   (`persistentVolumeClaimRetentionPolicy: Retain`).
2. `kubectl -n dev-raspisatr apply -f k8s/raspisatr/valkey.yaml` (или Argo CD
   sync `raspisatr` — синк ручной; аннотация tracking-id вернётся при синке).
3. `kubectl -n dev-raspisatr wait valkey/valkey --for=jsonpath='{.status.ready}'=true --timeout=10m`.

Данные: `valkey-0` стартует с существующим PVC (AOF → сразу primary: другого
primary нет, а `primary-state` при первом старте указывает на первый под),
`valkey-1` получает новый PVC `valkey-data-valkey-1` (1Gi `topolvm-thin-retain`
на другой ноде) и полный ресинк. Разрыв для приложений ~1–3 мин (dev-стенд,
согласовано).

### D4. Оператор — 2 реплики с leader election

`k8s/valkey/operator-values.yaml`:

```yaml
controllerManager:
  replicas: 2
  topologySpreadConstraints:
    - maxSkew: 1
      topologyKey: kubernetes.io/hostname
      whenUnsatisfiable: DoNotSchedule
      nodeTaintsPolicy: Honor     # nuc3 под taint — вне доменов spread'а
      labelSelector:
        matchLabels:
          control-plane: controller-manager
```

- чарт 0.7.0 уже содержит `--leader-elect` в args, `LeaderElectionID`
  `4ca2c877.hyperspike.io` (Lease в `valkey-operator-system`), RBAC
  `leader-election-rbac.yaml`; активен только лидер, вторая реплика — горячий
  резерв; перехват ~15 с (controller-runtime defaults: Lease 15s / renew 10s /
  retry 2s), `LeaderElectionReleaseOnCancel: true` — «ослепший» лидер снимает
  менеджер (раскола нет);
- `DoNotSchedule` + `nodeTaintsPolicy: Honor` гарантируют, что поды оператора
  не окажутся на одной ноде, а `nuc3` под taint не считается доменом spread'а
  (иначе в rollout третий под висит Pending: skew по `nuc3` с 0 подами > 1) — потеря `nuc1` или `nuc2` не убивает обоих; при
  drain одного пода второй остаётся лидером, вытесненный под Pending до
  возврата ноды;
- цена: +1 под (requests `10m/64Mi`, limits `500m/128Mi`) вне тенантной квоты;
- алерты не ломаются: `ValkeyOperatorDown` — `absent(controller_runtime_reconcile_total{controller="valkey"})`
  с `for: 15m`, короткий перехват лидерства не даёт ложного срабатывания;
  `up` покажет обе цели; `kubectl get pods` — оба `Ready` (standby).

### D5. Ресурсы, квоты, PSS

- серверы Valkey: `resources` как в текущем CR (`100m/256Mi` →
  `500m/512Mi`), `exporterResources` как после `fix-valkey-exporter-throttling`
  (`50m/32Mi` → `1000m/64Mi`) — на обоих подах;
- HA-пример (команды): те же ресурсы, `anonymousAuth: false` (пароль `default`
  из Secret `<имя>`), `ValkeyUser app-user` работает как раньше;
- `volumePermissions` выключен (TopoLVM даёт доступ через fsGroup 1001);
  Valkey/экспортёр проходят `restricted` (uid 1001, RO rootfs, drop ALL,
  seccomp RuntimeDefault) — как в 0.6.0;
- бюджет `dev-raspisatr`: 2 пода Valkey + экспортёры (было 1), PVC 4/6
  (valkey-0/-1, db-1/2), requests Valkey-компонентов 300m/576Mi (квота
  16 CPU/16Gi), limits 3 CPU/1.15Gi.

### D6. Наблюдаемость

`prometheus: true`, `serviceMonitor: true`, `prometheusLabels.release: monitoring`
сохраняются: `ServiceMonitor valkey` скрейпит оба пода через `valkey-metrics`
(`9121`), `up{namespace="<ns>"}` — 2 цели; `valkey_cluster_ready` = 1;
`valkey_failovers_total{reason=stopping_primary|lost_primary|rollout}`
показывает смены primary; алерты `ValkeyUnavailable`/`ValkeyNotReady` — без
изменений; оператор — прежние ServiceMonitor/PrometheusRule + `up` по двум
подам.

### D7. Образец для команд и совместимость

- новый `k8s/valkey/examples/valkey-ha.yaml` — HA-пример (standalone,
  `replicas: 1`, без `sentinel`, `nodeAffinity` `[nuc1, nuc2]`, PVC 1Gi,
  `rdb+aof`, Cilium-политика, метрики, комментарии на русском);
- `examples/valkey.yaml` (одиночный) остаётся для кэшей/некритичных данных;
  комментарий про «HA — отдельным change» заменяется ссылкой на
  `examples/valkey-ha.yaml`;
- `k8s/valkey/README.md` — оператор 0.7.0 (2 реплики), HA-раздел (как работает
  operator failover, отличия от standalone, риски, пересоздание CR), проверка,
  диагностика, удаление; `k8s/raspisatr/README.md` — Valkey HA в dev-стенде;
  `docs/plan.md`, `docs/versions.md` — обновление.

## Risks / Trade-offs

- **Асинхронная репликация**: при аварийной потере primary теряются записи, не
  доехавшие до реплики → принято ради доступности (сессии/лимиты
  восстанавливаются); при необходимости приложения используют `WAIT`;
  `min-replicas-to-write` — вне области.
- **Failover зависит от оператора и API-сервера**: без живого оператора
  (обе реплики/лидерство) смена primary не происходит; снято частично двумя
  репликами оператора (~15 с перехват); потеря кворума etcd (2 ноды) —
  вне топологии (не выводить две ноды одновременно).
- **TopoLVM без репликации**: `valkey-data-valkey-0` и `-1` на разных нодах;
  потеря одной ноды не теряет данные целиком; вернувшийся сервер
  пересинхронизируется с primary (полный ресинк).
- **Плановый `delete valkey` + `apply`** — разрыв ~1–3 мин на dev-стенде;
  данные на PVC сохраняются; окно вне активного использования.
- **CRD обновляются вручную** из `crds/` чарта (Helm их не апгрейдит) —
  пропуск шага оставит CRD 0.6.0 без режима `standalone replicas`; порядок в
  задаче поставлен до `helm upgrade`.
- **Новый релиз 0.7.0 (24.12.2026)** — свежий: перед миграцией проверяется на
  `dev-demo` (полный набор сценариев), затем `dev-raspisatr`; откат — вернуть
  `replicas: 0` через пересоздание CR (см. ниже).
- **`nuc3` не участвует** — ёмкость/память `nuc3` не затрагиваются.

## Порядок применения и откат

**Применение:**

1. Закрытый контур: `crane copy --insecure ghcr.io/hyperspike/valkey-operator:v0.7.0 192.168.88.210:5000/hyperspike/valkey-operator:v0.7.0`
   (без `--platform`); пин образа в `images/common/images.list`;
   `images/onprem/build.sh` (`CHART_VALKEY_OPERATOR` → 0.7.0),
   `images/cloud/scripts/05-assets.sh` (`CHARTS` → `valkey-operator-0.7.0.tgz`);
   `docs/versions.md` (таблица + журнал 2026-12-24).
2. CRD из `crds/` чарта 0.7.0: `kubectl apply -f <chart>/crds/`.
3. `helm upgrade --install valkey-operator /opt/offline/charts/valkey-operator-0.7.0.tgz
   --namespace valkey-operator-system --version 0.7.0 -f k8s/valkey/operator-values.yaml`
   (или URL релиза / локальный tgz) — с `replicas: 2` и spread; проверить 2 пода
   на `nuc1`/`nuc2`, Lease, образ v0.7.0.
4. Манифесты в git: `k8s/raspisatr/valkey.yaml` (`replicas: 1`),
   `k8s/valkey/examples/valkey-ha.yaml`, комментарий `examples/valkey.yaml`.
5. Проверка на `dev-demo`: `k8s/access/tenant.sh demo`; apply HA-примера;
   сценарии спеки (готовность, `SET/GET` через сервис, failover удалением
   primary, аварийный failover, пересоздание CR, идемпотентность, метрики);
   затем удалить `dev-demo` (PVC/PV/LV по README).
6. `dev-raspisatr`: `kubectl -n dev-raspisatr delete valkey valkey` →
   `kubectl -n dev-raspisatr apply -f k8s/raspisatr/valkey.yaml` (или Argo CD
   sync `raspisatr`) → `wait valkey/valkey ... ready=true`; проверить поды,
   PVC, метрики, `SET/GET` через `valkey.dev-raspisatr.svc.cluster.local:6379`,
   failover удалением primary, поды `api`/`dialog-service` `Ready`.

**Откат:**

1. Версия оператора: `helm rollback valkey-operator -n valkey-operator-system`
   (или `helm upgrade --install` чартом 0.6.0) — CRD остаются 0.7.0 (обратная
   совместимость: новые поля не используются), затем при желании применить
   CRD 0.6.0.
2. Инстанс: `kubectl -n dev-raspisatr delete valkey valkey` → применить
   standalone-манифест из `main` (`replicas: 0`) → `wait ready=true`;
   `valkey-0` поднимается на прежнем PVC `valkey-data-valkey-0` с данными AOF.
3. Остатки после отката: PVC `valkey-data-valkey-1` и его PV (удалить вручную,
   LV `pvc-<uuid>` — `lvremove` по `k8s/valkey/README.md`); `Service
   valkey-replicas`, `ConfigMap valkey-primary-state`, метки `hyperspike.io/role`
   удаляются оператором вместе с CR; образ `valkey-operator:v0.7.0` в registry
   и строка в `images/common/images.list` остаются (безвредны).

## Проверка принципов проекта

| Гейт / принцип (`.clinerules/SDD.md`) | Как соблюдён |
| --- | --- |
| 1. Гейт proposal | `proposal.md`: Why, What Changes, Capabilities, Impact, конкретная «Вне области»; capability — существующая `cluster/valkey-operator`. |
| 2. Гейт specs | Дельта `specs/cluster/valkey-operator/spec.md` — только `## ADDED Requirements`; одно свойство на Requirement, SHALL/MUST, описания ≤500 символов, у сценариев WHEN/THEN с командами и ожидаемым выводом; `openspec validate --strict`. |
| 3. Гейт design | Есть «Целевая среда», «Пины и поставка (закрытый контур)» с источником пина (ассет релиза 24.12.2026, `crane digest`), «Сетевые требования», «Порядок применения и откат», «Риски» (etcd-кворум, TopoLVM, `nuc3`, свежий релиз), таблица принципов. Нарушений без «Учёта сложности» нет. |
| 4. Гейт tasks | `tasks.md` — checkbox-задачи с путями и командами проверки, трассировка `[US1]`…`[US7]`, фаза «Доводка». |
| 5. Гейт реализации | Закроется в apply: `openspec validate --all --strict`, README, `docs/plan.md`, `docs/versions.md`, проверенные идемпотентность и откат, архив change. |
| Spec-First | Манифесты и кластер меняются после утверждения этих артефактов. |
| Пины и воспроизводимость | Чарт 0.7.0 `sha256:e12ef4db…`, образ `v0.7.0@sha256:9112049d…` (источник — релиз GitHub / `crane digest` 24.12.2026); Valkey 9.2.1 и экспортёр v0.0.51 — прежние пины. |
| Закрытый контур | Образ оператора в registry и `images.list`, чарт — в офлайн-наборе (`build.sh`, `05-assets.sh`, `/opt/offline/charts`); HAProxy-образ не требуется. |
| Идемпотентность | `helm upgrade --install`, `kubectl apply`; сценарий «повторное применение не перезапускает поды». |
| Обратимость | Откат `helm rollback` + `delete`/`apply` standalone-манифеста; перечислено, что остаётся (PVC `valkey-data-valkey-1`, PV/LV, образ/чарт в закрытом контуре). |
| Секретов в git нет | `anonymousAuth`, Secret'ы инстанса генерирует оператор; в манифестах только ссылки. |
| Проверяемость | Каждый сценарий спеки — команда с ожидаемым выводом; фактические выводы — в README. |
| Топология | Отказ ноды в проверках не требуется (failover проверяется удалением пода/заморозкой сервера); `nuc3` не используется; две ноды одновременно не выводятся. |
| Ёмкость/хранилище | +1 PVC 1Gi (квота 6/60Gi), +1 под Valkey (квота 30) и +1 под оператора (вне квоты); TopoLVM-риск зафиксирован. |

# Valkey-оператор — самообслуживание Valkey и HA без шардирования в кластере

Оператор [hyperspike/valkey-operator](https://github.com/hyperspike/valkey-operator)
(чарт `valkey-operator` **0.7.0**, app `v0.7.0`) в namespace
`valkey-operator-system`: команды сами заказывают Valkey в своём namespace
(`dev-<логин>` или namespace приложения) объектами `Valkey` и `ValkeyUser`, а
платформа даёт RBAC самообслуживания и проверенные примеры
(`k8s/valkey/examples/`). Платформенного общего инстанса нет — каждый заказывает
свой (changes `valkey-cache-operator`, `valkey-ha-standalone-replicas`,
`openspec/changes/`).

Оператор работает **в две реплики** с leader election (Lease
`4ca2c877.hyperspike.io`, `--leader-elect` в args чарта): один под лидер,
второй — горячий резерв; поды разведены по нодам
(`topologySpreadConstraints` по `kubernetes.io/hostname`, `DoNotSchedule`,
`nodeTaintsPolicy: Honor` — `nuc3` под taint не считается доменом spread'а).
Failover Valkey не зависит от одного пода оператора.

## Файлы

| Файл | Назначение |
| --- | --- |
| `operator-values.yaml` | Helm-values оператора: образ менеджера из приватного registry (`v0.7.0`), `controllerManager.replicas: 2` + `topologySpreadConstraints` (`nuc1`/`nuc2`), дефолтные образы Valkey/экспортёра по дайджесту, `monitoring.*` (ServiceMonitor + PrometheusRule с `release=monitoring`), ресурсы, `watchNamespaces: []` (все namespace) |
| `rbac.yaml` | Aggregated `ClusterRole valkey-editor` (`aggregate-to-edit: "true"`, `hyperspike.io`: `valkeys`, `valkeyusers`) — `edit` в namespace даёт право заказать Valkey |
| `metrics-rbac.yaml` | `ClusterRoleBinding valkey-operator-metrics-reader` → ServiceAccount `monitoring/vmagent-scraper` (VMAgent читает метрики оператора) |
| `examples/valkey.yaml` | Пример `Valkey` для namespace команды (одиночный сервер): `standalone`, PVC 1Gi `topolvm-thin-retain`, `rdb+aof`, `nodeAffinity` `nuc1`/`nuc2`, ресурсы + `exporterResources`, Cilium-политика, метрики `release=monitoring` |
| `examples/valkey-ha.yaml` | HA-пример без шардирования и без прокси: `standalone: true` + `replicas: 1` (1 primary + 1 реплика, operator-driven failover: метки `hyperspike.io/role=primary|replica`, `Service valkey:6379` → primary, `valkey-replicas:6379` → реплики; Sentinel/HAProxy не запускаются), hard `podAntiAffinity` + `topologySpreadConstraints` (реплики не на одной ноде с первого старта), PVC 1Gi на под (`valkey-data-valkey-0/-1`), Cilium-политика, метрики `release=monitoring` |
| `examples/valkeyuser.yaml` | Пример `ValkeyUser` `app-user`: ACL-пользователь на приложение (`keys: app:*`, `+@read +@write -@dangerous`) |
| `README.md` | этот документ |

Пины образов и чарта — [`../../docs/versions.md`](../../docs/versions.md),
дайджесты — `images/common/images.list`; чарт попадает в офлайн-набор
`/opt/offline/charts/valkey-operator-0.7.0.tgz`
(`images/onprem/build.sh`, `images/cloud/scripts/05-assets.sh`).

## Схема (HA-режим: `standalone` + `replicas`)

```
 приложения (api, dialog-service, …) → valkey.<ns>.svc.cluster.local:6379
                │ (обычный клиент, без Sentinel/cluster-протокола)
                ▼
 Service valkey (ClusterIP :6379), selector hyperspike.io/role=primary
                │
   ┌────────────┴────────────┐
   ▼                          ▼
 pod valkey-0              pod valkey-1
 primary (role=primary)    replica (role=replica)   ◄── REPLICAOF (async) ──┐
 (nuc1 или nuc2)           (другая нода)                                  │
 PVC valkey-data-valkey-0  PVC valkey-data-valkey-1                        │
        ▲                                                                 │
        └─────────────────────────────────────────────────────────────────┘
 Service valkey-replicas:6379 (role=replica, только чтение)
 Service valkey-headless:6379/16379 (стабильные DNS-имена pod-ов)
 Service valkey-metrics:9121 (экспортёры обоих подов; CNP: только monitoring)

 оператор valkey-operator-system (Deployment, 2 реплики, leader election):
   ├─ метит поды hyperspike.io/role=primary|replica и перевешивает метку при failover
   ├─ planned failover: preStop + FAILOVER TO синхронизированной реплики (без потерь)
   ├─ lost primary: promote реплики с max offset через FailoverAfter = 10 с
   ├─ ConfigMap <имя>-primary-state — последний primary
   └─ ServiceMonitor/PrometheusRule release=monitoring (ValkeyOperatorDown и др.)
```

- **Плановый failover** (delete пода, drain, rollout): `preStop` primary просит
  `FAILOVER TO` → реплика догоняет offset (пауза записи ~мс), метка primary
  переезжает, Service переключает endpoints, клиенты переподключаются по тому же
  адресу; вернувшийся сервер стартует репликой.
- **Аварийный failover** (сервер/нода потеряны): оператор ждёт `FailoverAfter`
  (10 с; не повышает, пока у реплики живой линк к primary) и promotes реплику с
  наибольшим replication offset; записи, не доехавшие до реплики (async), теряются.
  Упавший primary с AOF поднимается сразу со своими записями и становится
  репликой нового primary.
- **Пока оператор недоступен** (обе реплики/лидерство) failover не происходит —
  это цена mode без Sentinel; закрывается двумя репликами оператора (перехват
  ~15 с, в тесте ≤5 с из-за `LeaderElectionReleaseOnCancel`).
- **Пересоздание CR**: `replicas` у `standalone` неизменяем `0 ↔ >0`
  (CEL «a standalone Valkey cannot go between 0 replicas and some after
  creation»): перевод standalone → HA только `delete valkey` + `apply`; PVC с
  `Retain` сохраняет данные, AOF подхватывается новым primary, вторая реплика
  получает новый PVC и полный ресинк.

## Предварительные требования

1. Кластер поднят, 3 ноды `Ready` (v1.36.8); `nuc3` отгорожена taint
   `dedicated=blocked:NoSchedule` — Valkey-поды и поды оператора размещаются на
   `nuc1`/`nuc2` ([`../../docs/plan.md`](../../docs/plan.md)).
2. Приватный registry `192.168.88.210:5000` содержит образы оператора
   `hyperspike/valkey-operator:v0.7.0` (manifest list по дайджесту из
   `images/common/images.list`), Valkey и экспортёра; чарт — в
   `/opt/offline/charts/valkey-operator-0.7.0.tgz` (или скачать релиз
   `valkey-operator-0.7.0.tgz`).
3. TopoLVM 0.43.0 с StorageClass `topolvm-thin-retain`; Cilium 1.20.5 (политики);
   VictoriaMetrics Operator (VMAgent `scraper`, VMAlert `ruler`, конвертер
   `ServiceMonitor`/`PrometheusRule`).
4. Для namespace тенанта — `k8s/access/tenant.sh <логин>` (namespace
   `dev-<логин>` с `restricted`, `edit`, квотой и LimitRange).

## Установка

Порядок важен: сначала CRD из `crds/` чарта и оператор, затем RBAC, затем
команды применяют свои `Valkey`. Компонент вне GitOps — ставится вручную,
идемпотентно.

```bash
# 0. Чарт 0.7.0 (в закрытом контуре — /opt/offline/charts или локальный tgz;
#    в сети — URL релиза) и CRD: Helm CRD не апгрейдит — применяем вручную
tar xzf /opt/offline/charts/valkey-operator-0.7.0.tgz    # каталог valkey-operator/
kubectl apply -f valkey-operator/crds/

# 1. Оператор (2 реплики, leader election, nuc1/nuc2)
helm upgrade --install valkey-operator \
  /opt/offline/charts/valkey-operator-0.7.0.tgz \
  --namespace valkey-operator-system --create-namespace \
  --version 0.7.0 -f k8s/valkey/operator-values.yaml
# в сети с интернетом вместо пути:
#   https://github.com/hyperspike/valkey-operator/releases/download/v0.7.0/valkey-operator-0.7.0.tgz

# 2. RBAC самообслуживания и чтения метрик VMAgent'ом
kubectl apply -f k8s/valkey/rbac.yaml -f k8s/valkey/metrics-rbac.yaml
```

Проверка установки (ожидаемо — см. «Проверка» ниже): 2 пода оператора `1/1
Running` на `nuc1`/`nuc2` образом `v0.7.0`, CRD `valkeys.hyperspike.io` с
полем `replicas` (0.7.0), Lease `4ca2c877.hyperspike.io` с одним holder, у
ServiceMonitor/PrometheusRule метка `release=monitoring`.

Обновление оператора (идемпотентно): применить `crds/` нового чарта →
`helm upgrade --install ... --version <новая> -f k8s/valkey/operator-values.yaml`.
После rollout проверить размещение подов: при обновлении с изменением
`replicas` оба пода могут временно оказаться на одной ноде — тогда удалить под
на перегруженной ноде (`kubectl -n valkey-operator-system delete pod <под>`) и
scheduler поставит его на вторую (`DoNotSchedule`).

## Доступ разработчика (Keycloak)

Отдельная группа для Valkey не нужна — достаточно обычной группы разработчика
**`k8s-dev-<логин>`** в realm `homelab` (например, `k8s-dev-alice`):

- `k8s/access/tenant.sh <логин>` даёт этой группе `ClusterRole edit` в namespace
  `dev-<логин>`;
- `ClusterRole valkey-editor` (`k8s/valkey/rbac.yaml`) агрегирован в `edit`
  (`aggregate-to-edit: "true"`, `hyperspike.io`: `valkeys`, `valkeyusers`) —
  права на `Valkey`/`ValkeyUser` в своём namespace появляются автоматически.

В консоли Keycloak (realm `homelab`):

1. Groups → создать группу `k8s-dev-<логин>`, если её ещё нет (имя строго
   `k8s-dev-<логин>`, без префикса `/`; для существующих тенантов группы уже
   импортированы из `k8s/keycloak/realm-homelab.json`).
2. Users → пользователь → Groups → добавить его в `k8s-dev-<логин>`.
3. Пользователь перелогинивается (группы попадают в токен при входе).

Проверка:

```bash
kubectl auth whoami -o yaml            # в groups — k8s-dev-<логин> без префикса
kubectl auth can-i create valkeys.hyperspike.io -n dev-<логин>   # → yes
```

Смежные группы (не для Valkey): `k8s-postgresql-cnpg-clients` — просмотр/правка
объектов CNPG в `dev-*`; `k8s-admins` — `cluster-admin` (администратор,
для повседневного заказа Valkey не нужен). Без созданного тенанта
(`k8s/access/tenant.sh <логин>` → namespace `dev-<логин>`) группа даст `edit`,
но применять `Valkey` будет некуда.

## Как заказать Valkey

Одиночный сервер (кэш/некритичные данные; простой при отказе допустим):

```bash
kubectl -n dev-<логин> apply -f k8s/valkey/examples/valkey.yaml
kubectl -n dev-<логин> wait valkey/valkey --for=jsonpath='{.status.ready}'=true --timeout=10m
```

HA без шардирования (1 primary + 1 реплика, operator-driven failover, без
Sentinel/HAProxy — рекомендуется для сессий/лимитов/данных, где простой
нежелателен):

```bash
kubectl -n dev-<логин> apply -f k8s/valkey/examples/valkey-ha.yaml
kubectl -n dev-<логин> wait valkey/valkey --for=jsonpath='{.status.ready}'=true --timeout=10m
```

Что получится в HA-режиме: поды `valkey-0`, `valkey-1` (`2/2 Running`, на разных
нодах `nuc1`/`nuc2`; у одного метка `hyperspike.io/role=primary`, у другого
`replica`), Service `valkey.<ns>.svc:6379` (ClusterIP, endpoints = primary),
`valkey-replicas.<ns>.svc:6379` (чтение с реплики), `valkey-metrics:9121`,
PVC `valkey-data-valkey-0`/`-1` 1Gi `topolvm-thin-retain`, `CiliumNetworkPolicy`
`valkey`, Secret `valkey` с паролем пользователя `default` (для примеров с
`anonymousAuth: false`); `ConfigMap valkey-primary-state`.

```bash
PASSWORD=$(kubectl -n dev-<логин> get secret valkey -o jsonpath='{.data.password}' | base64 -d)
kubectl -n dev-<логин> exec valkey-0 -c valkey -- \
  valkey-cli -a "$PASSWORD" --no-auth-warning SET hello world
kubectl -n dev-<логин> exec valkey-0 -c valkey -- \
  valkey-cli -a "$PASSWORD" --no-auth-warning GET hello
```

Параметры примеров и почему так: в `examples/valkey.yaml` — `standalone` (один
под); в `examples/valkey-ha.yaml` — `standalone: true` + `replicas: 1` без
`sentinel` (оператор сам управляет репликацией/failover); явные
`resources`/`exporterResources` (`ResourceQuota dev-*` требует requests/limits
у каждого контейнера; лимит CPU экспортёра 1000m — чтобы скрейп-всплеск не
троттлился), без `volumePermissions` (root-init нарушает `restricted`),
`maxmemory 384mb` + `noeviction`, `rdb+aof`, PVC 1Gi, `nodeAffinity`
`nuc1`/`nuc2`, hard `podAntiAffinity` + `topologySpreadConstraints`
(`maxSkew: 1`, `whenUnsatisfiable: DoNotSchedule` по `kubernetes.io/hostname`)
— `spec.affinity` заменяет дефолтный preferred anti-affinity оператора, без
явного правила на первом старте оба пода могут сесть на одну ноду; Cilium-политика (6379 — только свой namespace и оператор, 9121 —
`monitoring`), метрики `release=monitoring`. Доступ из **другого** namespace
открывается добавлением в `spec.networkPolicy.clients` (например
`namespaceSelector.matchLabels.kubernetes.io/metadata.name: <ns>`) — по умолчанию
порт 6379 закрыт для чужих namespace.

Перевод существующего standalone-инстанса на HA (нельзя `replicas: 0 → 1`
правкой CR):

```bash
kubectl -n dev-<логин> delete valkey valkey           # PVC остаётся (Retain)
kubectl -n dev-<логин> apply -f k8s/valkey/examples/valkey-ha.yaml
kubectl -n dev-<логин> wait valkey/valkey --for=jsonpath='{.status.ready}'=true --timeout=10m
```

## Как выдать Valkey приложению

Отдельный ACL-пользователь на приложение (пример — `examples/valkeyuser.yaml`):

```bash
kubectl -n dev-<логин> apply -f k8s/valkey/examples/valkeyuser.yaml
kubectl -n dev-<логин> get valkeyuser app-user
kubectl -n dev-<логин> get secret app-user-valkey-user \
  -o jsonpath='{.data.uri}' | base64 -d     # redis://app-user:<пароль>@valkey:6379
```

`ValkeyUser` действует только на `Valkey` **в том же namespace**; в Secret
`<имя>-valkey-user` оператор кладёт `username`, `password`, `host`, `port`,
`uri`. Пароль ротируется сменой Secret (`passwordSecret`), grace-период 5 м.
Приложению в другом namespace нужно: (1) открыть доступ в `networkPolicy.clients`
инстанса и (2) перенести Secret в свой namespace (например,
`kubectl -n dev-<логин> get secret app-user-valkey-user -o yaml | kubectl -n <ns> apply -f -`
после замены `metadata.namespace`) — автоматического копирования секретов нет.

## Проверка

Фактические выводы 24.12.2026 (оператор — чарт 0.7.0, Valkey 9.2.1; HA-пример
проверялся в `dev-demo`, затем удалён; `dev-raspisatr` переведён на HA):

```bash
# Оператор 0.7.0: CRD, две реплики, leader election
kubectl get crd valkeys.hyperspike.io -o jsonpath='{.spec.versions[0].schema.openAPIV3Schema.properties.spec.properties.replicas.description}'
→ … With standalone, it is the number of replicas of the one primary …
kubectl -n valkey-operator-system get pods -l control-plane=controller-manager \
  -o custom-columns='N:.metadata.name,NODE:.spec.nodeName,READY:.status.containerStatuses[0].ready'
→ valkey-operator-controller-manager-…-62m9w   nuc1   true
  valkey-operator-controller-manager-…-qw6bt   nuc2   true
kubectl -n valkey-operator-system get lease 4ca2c877.hyperspike.io \
  -o jsonpath='{.spec.holderIdentity}'
→ valkey-operator-controller-manager-…-62m9w_<uuid>   (один лидер)
kubectl -n valkey-operator-system get deploy valkey-operator-controller-manager \
  -o jsonpath='{.spec.template.spec.containers[0].image}'
→ 192.168.88.210:5000/hyperspike/valkey-operator:v0.7.0
# удаление пода-лидера: Lease переходит на второй под за ≤5 с
#   (LeaderElectionReleaseOnCancel), Valkey остаётся Ready, failover работает

# HA-пример в dev-demo (k8s/access/tenant.sh demo)
kubectl -n dev-demo apply -f k8s/valkey/examples/valkey-ha.yaml
kubectl -n dev-demo wait valkey/valkey --for=jsonpath='{.status.ready}'=true --timeout=10m
kubectl -n dev-demo get pod -o custom-columns='N:.metadata.name,NODE:.spec.nodeName,ROLE:.metadata.labels.hyperspike\.io/role'
→ valkey-0   nuc2   primary
  valkey-1   nuc1   replica
kubectl -n dev-demo get pvc → valkey-data-valkey-0/-1   Bound   topolvm-thin-retain   1Gi
kubectl -n dev-demo get pod valkey-0 -o jsonpath='{.spec.initContainers}' → (пусто)
kubectl -n dev-demo get svc valkey -o jsonpath='{.spec.type}' → ClusterIP
kubectl -n dev-demo get svc valkey-replicas -o jsonpath='{.spec.selector}' → …hyperspike.io/role:replica…
kubectl -n dev-demo exec valkey-0 -c valkey -- sh -c \
  'valkey-cli -h valkey.dev-demo.svc -p 6379 SET ha:probe 1 && valkey-cli -h valkey.dev-demo.svc -p 6379 GET ha:probe'
→ OK / 1

# Плановый failover: delete пода primary
kubectl -n dev-demo exec valkey-0 -c valkey -- sh -c \
  'valkey-cli -h valkey.dev-demo.svc -p 6379 SET failover:probe 1; valkey-cli -h valkey.dev-demo.svc -p 6379 WAIT 1 5000'   → OK / 1
kubectl -n dev-demo get pod -l hyperspike.io/role=primary -o jsonpath='{.items[0].metadata.name}'   # valkey-0
kubectl -n dev-demo delete pod valkey-0
→ wait ready=true за ~9 с; primary → valkey-1; вернувшийся valkey-0 — replica; GET failover:probe → 1;
  valkey_failovers_total{reason="stopping_primary"}=1

# Аварийный failover (имитация потери primary: cordon ноды пода + force delete)
kubectl cordon nuc1      # primary valkey-1 на nuc1; PVC -1 закреплён за нодой → новый под Pending
kubectl -n dev-demo delete pod valkey-1 --grace-period=0 --force
→ через ~12 с событие Failover: «Promoting valkey-0: the primary valkey-1 was missing for 12s; valkey-0 has the most data»
  метка primary → valkey-0 (nuc2), PING через svc → PONG, crash:probe → 1, запись после failover → OK
kubectl uncordon nuc1
→ valkey-1 поднялся репликой (master_link_status:up), GET-данные целы, status.ready=true;
  valkey_failovers_total{reason="lost_primary"}=1

# Пересоздание CR: данные на PVC сохраняются, UID PVC тот же
kubectl -n dev-demo get pvc valkey-data-valkey-0 -o jsonpath='{.metadata.uid}'   # UID
kubectl -n dev-demo exec valkey-0 -c valkey -- valkey-cli SET persist:probe 1
kubectl -n dev-demo delete valkey valkey && kubectl -n dev-demo apply -f k8s/valkey/examples/valkey-ha.yaml
→ PVC -0 UID тот же, PVC -1 Bound, GET persist:probe → 1
# идемпотентность: повторный apply → UID подов valkey-0/valkey-1 совпадают, status.ready=true

# Сеть и метрики
kubectl -n dev-demo get ciliumnetworkpolicies.cilium.io valkey -o yaml
→ ingress: 6379/16379 — поды своего namespace; 6379 — оператор; 9121 — namespaceSelector monitoring
kubectl -n keycloak run netprobe-valkey-ha --rm -i --restart=Never \
  --image=192.168.88.210:5000/library/busybox:1.38.0 --command -- sh -c 'nc -z -w 5 valkey.dev-demo.svc 6379; echo "foreign_rc=$?"'
→ foreign_rc=1
curl -s 'http://127.0.0.1:8481/select/0/prometheus/api/v1/query?query=up{namespace="dev-demo"}==1'   # valkey-0, valkey-1 (9121)
curl -s '…/query?query=valkey_cluster_ready{namespace="dev-demo",name="valkey"}' → 1

# dev-raspisatr после перевода
kubectl -n dev-raspisatr get pod -o custom-columns='N:.metadata.name,NODE:.spec.nodeName,ROLE:.metadata.labels.hyperspike\.io/role'
→ valkey-0   nuc1   primary
  valkey-1   nuc2   replica
kubectl -n dev-raspisatr get pvc → valkey-data-valkey-0 (UID сохранён) и valkey-data-valkey-1 Bound 1Gi
kubectl -n dev-raspisatr exec valkey-0 -c valkey -- sh -c \
  'valkey-cli -h valkey.dev-raspisatr.svc.cluster.local -p 6379 GET migration:probe'   → 1 (данные сохранены)
# delete пода primary → ~9 с, данные целы; up по обоим подам, valkey_cluster_ready=1
# откат: delete valkey + standalone-манифест из main → PING/PONG, данные целы;
#   PVC valkey-data-valkey-1/PV/LV удалить; вернуть HA-манифест → Ready=true
```

Ожидаемо: все команды выше дают указанные выводы; в кластере после проверки нет
демо-объектов (`kubectl get ns dev-demo` → `NotFound`), PV/LV `dev-demo` удалены.

## Полезные параметры `Valkey`

| Поле | Значение в примерах | Зачем |
| --- | --- | --- |
| `spec.standalone` | `true` | один сервер, cluster mode выключен (обычные клиентские библиотеки); неизменяемо после создания |
| `spec.replicas` | `0` (одиночный) / `1` (HA) | у `standalone` — число реплик одного primary; `0 ↔ >0` неизменяемо после создания (перевод — пересозданием CR); с `replicas > 0` оператор сам делает failover (метки `hyperspike.io/role`, Service → primary) — Sentinel/HAProxy не нужны |
| `spec.sentinel` | не используется | альтернатива: Sentinel + HAProxy (3 сентинела + 2 HAProxy + образ haproxy) — дороже, нужна только для Sentinel-клиентов; в этом кластере не применяется |
| `spec.storage` | PVC 1Gi `topolvm-thin-retain` | у HA — по PVC на под (`valkey-data-valkey-0/-1`, на разных нодах); шаблон PVC неизменяем после создания |
| `spec.persistence.mode` | `rdb+aof` | RDB-снапшоты + AOF; с AOF упавший primary поднимается сразу со своими записями (без AOF — hold до promotion) |
| `spec.extraConfig` | `maxmemory 384mb`, `maxmemory-policy noeviction` | строка `valkey.conf` (юниты — `mb`, не `Mi`!); потолок ниже memory-лимита контейнера |
| `spec.resources` / `exporterResources` | `100m/256Mi`→`500m/512Mi`, `50m/32Mi`→`1000m/64Mi` | обязательны при `ResourceQuota` namespace |
| `spec.affinity.nodeAffinity` | `kubernetes.io/hostname In [nuc1, nuc2]` | `nuc3` отгорожена taint; оператор разводит primary и реплику по разным нодам |
| `spec.networkPolicy` | `type: Cilium`, `clients` не задан, `metrics` — `monitoring` | 6379 — свой namespace и оператор, 9121 — только мониторинг |
| `spec.prometheus` / `serviceMonitor` / `prometheusLabels` | `true` / `true` / `release: monitoring` | метрики обоих серверов и оператора в VictoriaMetrics |
| `spec.persistentVolumeClaimRetentionPolicy` | `Retain` | удаление CR не удаляет данные на PVC |

## Диагностика

- **Под `CrashLoopBackOff`, в логах `FATAL CONFIG FILE ERROR … argument must be a
  memory value`.** В `extraConfig` единицы памяти Valkey — `384mb`/`1gb`, а не
  Kubernetes `384Mi`. Исправить CR и повторить `kubectl apply` — оператор
  перекатит под.
- **`kubectl apply` с изменением `replicas` у существующего `standalone` отклонён**
  (`a standalone Valkey cannot go between 0 replicas and some after creation`).
  Перевод standalone ↔ HA — только `kubectl delete valkey <имя>` + `apply`
  нового манифеста (PVC с `Retain` сохраняет данные).
- **Valkey-под отклонён Pod Security `restricted`.** `volumePermissions: true`
  (root-init `chown`) в `dev-*` включать нельзя; TopoLVM даёт доступ через
  `fsGroup 1001`.
- **`ValkeyUser` долго не `Ready` (`Applying`: «waiting for the Valkey to write
  the user into its ACL file»).** Оператор обновляет Secret `valkey.auth-conf`,
  kubelet синхронизирует его в под ≤ ~1 мин — подождать; после `Ready` проверить
  `ACL GETUSER <имя>`.
- **`valkey-cli PING` в поде отвечает `PONG` без пароля.** В контейнере задан
  `REDISCLI_AUTH` (оператор) — для проверки аутентификации снять:
  `env -u REDISCLI_AUTH -u VALKEY_PASSWORD valkey-cli PING` → `NOAUTH`.
- **Не видно, кто primary / failover не сработал.** Смотреть
  `kubectl get pod -l hyperspike.io/role=primary`, `kubectl get valkey <имя> -o jsonpath='{.status.nodes}'`,
  события CR (`kubectl get events --field-selector involvedObject.name=<имя>`):
  `Failover`, `PrimaryChanged`, `FailoverTimeout`; `ConfigMap <имя>-primary-state`
  хранит последнего primary. Если оба пода `valkey` на одной ноде/под `Pending` —
  проверить `nodeAffinity` и PVC (`kubectl get pvc`), у HA-подов PVC закреплён
  за нодой (TopoLVM).
- **Failover не происходит, оператор не лидирует.** Проверить
  `kubectl -n valkey-operator-system get pods -l control-plane=controller-manager`
  (должно быть 2 `Ready` на `nuc1`/`nuc2`) и Lease
  `4ca2c877.hyperspike.io` (`holderIdentity`); после rollout операторов при
  обоих подах на одной ноде — удалить под, `DoNotSchedule` переселит на вторую.
- **Метрики оператора `403` / ложный `ValkeyOperatorDown`.** Нет
  `ClusterRoleBinding valkey-operator-metrics-reader` на
  `monitoring/vmagent-scraper` — применить `k8s/valkey/metrics-rbac.yaml`.
  `ValkeyOperatorDown` (`absent(controller_runtime_reconcile_total{controller="valkey"})`,
  `for: 15m`) короткий перехват лидерства не ловит.
- **Нет доступа из соседнего namespace.** Порт 6379 по умолчанию открыт только
  своему namespace — добавить источник в `spec.networkPolicy.clients` инстанса.
- **Аварийный promote ждёт дольше 10 с.** Оператор не повышает реплику, пока у
  неё живой линк к primary (вдруг оператор просто потерял его из виду, а
  primary пишет); при мгновенном исчезновении пода promote был через ~12 с.

## Удаление

```bash
# 1. Инстансы команд (по одному на namespace)
kubectl -n <ns> delete valkey <имя>            # StatefulSet/Service/CNP/Secret'ы уходят
#    PVC остаётся (Retain) — данные сохраняются; удалить вместе с данными:
kubectl -n <ns> get pvc -l app.kubernetes.io/instance=<имя>
kubectl -n <ns> delete pvc -l app.kubernetes.io/instance=<имя>   # в HA — оба PVC (-0 и -1)
kubectl get pv | rg <ns>                       # PV после Retain остаётся Released
kubectl delete pv <имя>                        # LV pvc-<uuid> на ноде удаляется TopoLVM
                                               # (проверить: sudo lvs | grep pvc — пусто, иначе lvremove)

# 2. RBAC самообслуживания и метрик
kubectl delete -f k8s/valkey/rbac.yaml -f k8s/valkey/metrics-rbac.yaml

# 3. Оператор (CRD остаются — Helm их не удаляет)
helm uninstall valkey-operator -n valkey-operator-system
kubectl delete crd valkeys.hyperspike.io valkeyusers.hyperspike.io \
  valkeybackups.hyperspike.io valkeyglobals.hyperspike.io \
  valkeyscheduledbackups.hyperspike.io valkeystreamgroups.hyperspike.io
kubectl delete ns valkey-operator-system --ignore-not-found
```

После отката: `ClusterRole valkey-editor` и binding удалены (`edit` больше не
включает `valkeys`/`valkeyusers`), CRD удаляются только вручную, PVC/PV
удалённых инстансов с `Retain` остаются до ручной очистки (вместе с локальным
LV `pvc-<uuid>` на ноде).

Откат HA-инстанса на одиночный (без удаления оператора): `kubectl delete valkey
<имя>` → применить standalone-манифест (`replicas: 0`) → `wait ready=true`
(данные на PVC `<имя>-data-<имя>-0` сохраняются); PVC `…-1`, его PV и LV после
отката удалить вручную (см. выше).

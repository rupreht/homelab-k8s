# Valkey-оператор — самообслуживание Valkey в кластере

Оператор [hyperspike/valkey-operator](https://github.com/hyperspike/valkey-operator)
(чарт `valkey-operator` **0.6.0**, app `v0.6.0`) в namespace
`valkey-operator-system`: команды сами заказывают Valkey в своём namespace
(`dev-<логин>` или namespace приложения) объектами `Valkey` и `ValkeyUser`, а
платформа даёт RBAC самообслуживания и проверенный пример
(`k8s/valkey/examples/`). Платформенного общего инстанса нет — каждый заказывает
свой (change `valkey-cache-operator`, `openspec/changes/archive/`).

## Файлы

| Файл | Назначение |
| --- | --- |
| `operator-values.yaml` | Helm-values оператора: образ менеджера из приватного registry, дефолтные образы Valkey/экспортёра по дайджесту, `monitoring.*` (ServiceMonitor + PrometheusRule с `release=monitoring`), ресурсы, `watchNamespaces: []` (все namespace) |
| `rbac.yaml` | Aggregated `ClusterRole valkey-editor` (`aggregate-to-edit: "true"`, `hyperspike.io`: `valkeys`, `valkeyusers`) — `edit` в namespace даёт право заказать Valkey |
| `metrics-rbac.yaml` | `ClusterRoleBinding valkey-operator-metrics-reader` → ServiceAccount `monitoring/vmagent-scraper` (VMAgent читает метрики оператора) |
| `examples/valkey.yaml` | Пример `Valkey` для namespace команды: `standalone`, PVC 1Gi `topolvm-thin-retain`, `rdb+aof`, `nodeAffinity` `nuc1`/`nuc2`, ресурсы + `exporterResources`, Cilium-политика, метрики `release=monitoring` |
| `examples/valkeyuser.yaml` | Пример `ValkeyUser` `app-user`: ACL-пользователь на приложение (`keys: app:*`, `+@read +@write -@dangerous`) |
| `README.md` | этот документ |

Пины образов и чарта — [`../../docs/versions.md`](../../docs/versions.md),
дайджесты — `images/common/images.list`; чарт попадает в офлайн-набор
`/opt/offline/charts/valkey-operator-0.6.0.tgz`
(`images/onprem/build.sh`, `images/cloud/scripts/05-assets.sh`).

## Схема

```
 команда (dev-<логин>, namespace приложения)
   kubectl apply -f k8s/valkey/examples/valkey.yaml   (edit → valkey-editor → valkeys/valkeyusers)
        │
        ▼
 namespace команды: Valkey CR ──► оператор (valkey-operator-system, cluster-wide)
        │                              │
        │                              ├─ StatefulSet valkey-0 (образ 192.168.88.210:5000/hyperspike/valkey:9.2.1)
        │                              ├─ Service valkey:6379 (ClusterIP) + valkey-metrics:9121
        │                              ├─ Secret valkey (пароль default) / valkey.auth-conf (внутренние)
        │                              ├─ PVC valkey-data-valkey-0 1Gi (topolvm-thin-retain, nuc1/nuc2)
        │                              └─ CiliumNetworkPolicy valkey (6379 — свой ns, 9121 — monitoring)
        ▼
 VMAgent scraper (release=monitoring) ──► VictoriaMetrics; VMAlert: алерты valkey-operator.valkeys / .operator
```

## Предварительные требования

1. Кластер поднят, 3 ноды `Ready` (v1.36.8); `nuc3` отгорожена taint
   `dedicated=blocked:NoSchedule` — инстансы Valkey и оператор размещаются на
   `nuc1`/`nuc2` ([`../../docs/plan.md`](../../docs/plan.md)).
2. Приватный registry `192.168.88.210:5000` запущен и содержит три образа
   (дайджесты — `images/common/images.list`), чарт — в
   `/opt/offline/charts/valkey-operator-0.6.0.tgz` (или сеть с интернетом для
   URL релиза).
3. TopoLVM 0.43.0 с StorageClass `topolvm-thin-retain`; Cilium 1.20.5 (политики);
   VictoriaMetrics Operator (VMAgent `scraper`, VMAlert `ruler`, конвертер
   `ServiceMonitor`/`PrometheusRule`).
4. Для namespace тенанта — `k8s/access/tenant.sh <логин>` (namespace
   `dev-<логин>` с `restricted`, `edit`, квотой и LimitRange).

## Установка

Порядок важен: сначала оператор (его CRD), затем RBAC, затем команды применяют
свои `Valkey`. Компонент вне GitOps — ставится вручную, идемпотентно.

```bash
# 1. Оператор (в закрытом контуре — локальный tgz; в сети — URL релиза)
helm upgrade --install valkey-operator \
  /opt/offline/charts/valkey-operator-0.6.0.tgz \
  --namespace valkey-operator-system --create-namespace \
  --version 0.6.0 -f k8s/valkey/operator-values.yaml
# в сети с интернетом вместо пути:
#   https://github.com/hyperspike/valkey-operator/releases/download/v0.6.0/valkey-operator-0.6.0.tgz

# 2. RBAC самообслуживания и чтения метрик VMAgent'ом
kubectl apply -f k8s/valkey/rbac.yaml -f k8s/valkey/metrics-rbac.yaml
```

Проверка установки (ожидаемо — см. «Проверка» ниже): под оператора `1/1 Running`
образом из `192.168.88.210:5000`, CRD `*.hyperspike.io` установлены, у
ServiceMonitor/PrometheusRule метка `release=monitoring`.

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

Команда применяет пример в своём namespace (для тенанта — `dev-<логин>`):

```bash
kubectl -n dev-<логин> apply -f k8s/valkey/examples/valkey.yaml
kubectl -n dev-<логин> wait valkey/valkey --for=jsonpath='{.status.ready}'=true --timeout=10m
```

Что получится: один под `valkey-0` (Valkey + сайдкар-экспортёр), Service
`valkey.<ns>.svc:6379` (ClusterIP, только внутри кластера), PVC 1Gi
`topolvm-thin-retain`, `CiliumNetworkPolicy` `valkey`, Secret `valkey` с
паролем пользователя `default`:

```bash
PASSWORD=$(kubectl -n dev-<логин> get secret valkey -o jsonpath='{.data.password}' | base64 -d)
kubectl -n dev-<логин> exec valkey-0 -c valkey -- \
  valkey-cli -a "$PASSWORD" --no-auth-warning SET hello world
kubectl -n dev-<логин> exec valkey-0 -c valkey -- \
  valkey-cli -a "$PASSWORD" --no-auth-warning GET hello
```

Параметры примера и почему так: `standalone: true` (обычные клиентские
библиотеки, без cluster mode), явные `resources`/`exporterResources`
(`ResourceQuota dev-*` требует requests/limits у каждого контейнера), без
`volumePermissions` (root-init нарушает `restricted`), `maxmemory 384mb` +
`noeviction`, `rdb+aof`, PVC 1Gi, `nodeAffinity` `nuc1`/`nuc2`, Cilium-политика
(6379 — только свой namespace, 9121 — `monitoring`), метрики
`release=monitoring`. Доступ из **другого** namespace открывается добавлением в
`spec.networkPolicy.clients` (например
`namespaceSelector.matchLabels.kubernetes.io/metadata.name: <ns>`) — по умолчанию
порт 6379 закрыт для чужих namespace.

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

Фактические выводы 23.12.2026 (оператор — чарт 0.6.0, Valkey 9.2.1; пример
проверялся в `dev-demo`, затем удалён):

```bash
# Оператор из закрытого контура и CRD
kubectl -n valkey-operator-system get deploy valkey-operator-controller-manager \
  -o jsonpath='{.spec.template.spec.containers[0].image}'
→ 192.168.88.210:5000/hyperspike/valkey-operator:v0.6.0
kubectl -n valkey-operator-system get pods
→ valkey-operator-controller-manager-674956bd5f-6lxvq   1/1   Running   0
kubectl get crd -o name | rg hyperspike.io
→ valkeybackups, valkeyglobals, valkeys, valkeyscheduledbackups,
  valkeystreamgroups, valkeyusers .hyperspike.io
kubectl -n valkey-operator-system get deploy valkey-operator-controller-manager \
  -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="WATCH_NAMESPACE")].value}'
→ (пусто — все namespace)

# RBAC самообслуживания (после k8s/access/tenant.sh demo)
kubectl get clusterrole valkey-editor \
  -o jsonpath='{.metadata.labels.rbac\.authorization\.k8s\.io/aggregate-to-edit}'
→ true
kubectl auth can-i create valkeys.hyperspike.io -n dev-demo --as=alice --as-group=k8s-dev-demo
→ yes
kubectl auth can-i delete valkeyusers.hyperspike.io -n dev-demo --as=alice --as-group=k8s-dev-demo
→ yes
kubectl auth can-i create valkeys.hyperspike.io -n monitoring --as=alice --as-group=k8s-dev-demo
→ no
kubectl auth can-i create valkeybackups.hyperspike.io -n dev-demo --as=alice --as-group=k8s-dev-demo
→ no

# Инстанс из примера (namespace dev-demo)
kubectl -n dev-demo get valkey valkey -o jsonpath='{.status.ready}' → true
kubectl -n dev-demo get pod valkey-0
→ valkey-0   2/2   Running   (nodeName nuc2; initContainers пуст)
kubectl -n dev-demo get pvc
→ valkey-data-valkey-0   Bound   topolvm-thin-retain   1Gi
kubectl -n dev-demo exec valkey-0 -c valkey -- \
  env -u REDISCLI_AUTH -u VALKEY_PASSWORD valkey-cli PING
→ NOAUTH Authentication required.     (в контейнере REDISCLI_AUTH задаёт оператор)
kubectl -n dev-demo exec valkey-0 -c valkey -- \
  valkey-cli -a "$PASSWORD" --no-auth-warning PING → PONG
kubectl -n dev-demo exec valkey-0 -c valkey -- \
  valkey-cli -a "$PASSWORD" --no-auth-warning CONFIG GET appendonly → appendonly yes
# персистентность: SET persist:probe 1 → kubectl -n dev-demo delete pod valkey-0 → GET persist:probe → 1

# Сеть (CiliumNetworkPolicy valkey в namespace инстанса)
→ ingress: 6379 — свои поды Valkey, поды valkey-operator-system и пустой селектор
  (свой namespace); 16379 — свои поды; 9121 — namespace monitoring
kubectl -n keycloak run netprobe-foreign --restart=Never \
  --image=192.168.88.210:5000/library/busybox:1.38.0 --command -- \
  sh -c 'nc -z -w 5 valkey.dev-demo.svc 6379; echo "foreign_rc=$?"'
→ foreign_rc=1 (из чужого namespace недоступно)
kubectl -n dev-demo get svc valkey -o jsonpath='{.spec.type}{" "}{.status.loadBalancer.ingress}'
→ ClusterIP (пусто — наружу не публикуется)

# ACL-пользователь (examples/valkeyuser.yaml → app-user)
kubectl -n dev-demo get valkeyuser
→ app-user   valkey   app-user   app-user-valkey-user   True   (Ready-условие True)
kubectl -n dev-demo get secret app-user-valkey-user -o jsonpath='{.data}' → host, port,
  username, password, uri
valkey-cli -u "$URI" SET app:1 x → OK ;  SET other:1 x → NOPERM No permissions to access a key

# Метрики и алерты (VMAgent следит за release=monitoring во всех namespace)
kubectl get servicemonitor -A -l release=monitoring -o name | rg -i valkey
→ valkey (инстанс) и valkey-operator-controller-manager-metrics-monitor (оператор)
kubectl get vmservicescrapes -A -o name | rg valkey → оба сконвертированы
valkey_cluster_ready{namespace="dev-demo",name="valkey"} → 1
up{namespace="valkey-operator-system"} → 1 ; up{namespace="dev-demo"} → 1 (9121)
VMAlert /api/v1/rules → группы valkey-operator.valkeys и valkey-operator.operator

# Идемпотентность и удаление
повторный helm upgrade --install → REVISION++, UID пода менеджера и pod valkey-0 не меняются
helm uninstall valkey-operator → CRD и Valkey CR остаются, PING → PONG
kubectl -n dev-demo delete valkey valkey → PVC остаётся Bound (Retain), StatefulSet/
  Service/CNP/Secret'ы удалены
```

Ожидаемо: все команды выше дают указанные выводы; в кластере после проверки нет
демо-объектов (`kubectl get ns dev-demo` → `NotFound`).

## Полезные параметры `Valkey`

| Поле | Значение в примере | Зачем |
| --- | --- | --- |
| `spec.standalone` | `true` | один сервер, cluster mode выключен (обычные клиентские библиотеки) |
| `spec.storage` | PVC 1Gi `topolvm-thin-retain` | данные переживают под; шаблон PVC неизменяем после создания |
| `spec.persistence.mode` | `rdb+aof` | RDB-снапшоты + AOF (fsync everysec) |
| `spec.extraConfig` | `maxmemory 384mb`, `maxmemory-policy noeviction` | строка `valkey.conf` (юниты — `mb`, не `Mi`!); потолок ниже memory-лимита контейнера |
| `spec.resources` / `exporterResources` | `100m/256Mi`→`500m/512Mi`, `20m/32Mi`→`100m/64Mi` | обязательны при `ResourceQuota` namespace |
| `spec.affinity.nodeAffinity` | `kubernetes.io/hostname In [nuc1, nuc2]` | `nuc3` отгорожена taint |
| `spec.networkPolicy` | `type: Cilium`, `clients` не задан, `metrics` — `monitoring` | 6379 — свой namespace, 9121 — только мониторинг |
| `spec.prometheus` / `serviceMonitor` / `prometheusLabels` | `true` / `true` / `release: monitoring` | метрики инстанса в VictoriaMetrics |
| `spec.persistentVolumeClaimRetentionPolicy` | `Retain` | удаление CR не удаляет данные на PVC |

## Диагностика

- **Под `CrashLoopBackOff`, в логах `FATAL CONFIG FILE ERROR … argument must be a
  memory value`.** В `extraConfig` единицы памяти Valkey — `384mb`/`1gb`, а не
  Kubernetes `384Mi`. Исправить CR и повторить `kubectl apply` — оператор
  перекатит под.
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
- **Метрики оператора `403` / ложный `ValkeyOperatorDown`.** Нет
  `ClusterRoleBinding valkey-operator-metrics-reader` на
  `monitoring/vmagent-scraper` — применить `k8s/valkey/metrics-rbac.yaml`.
- **Нет доступа из соседнего namespace.** Порт 6379 по умолчанию открыт только
  своему namespace — добавить источник в `spec.networkPolicy.clients` инстанса.

## Удаление

```bash
# 1. Инстансы команд (по одному на namespace)
kubectl -n <ns> delete valkey <имя>            # StatefulSet/Service/CNP/Secret'ы уходят
#    PVC остаётся (Retain) — данные сохраняются; удалить вместе с данными:
kubectl -n <ns> delete pvc -l app.kubernetes.io/instance=<имя>
kubectl get pv | rg <ns>                       # PV после Retain остаётся Released
kubectl delete pv <имя>                        # LV pvc-<uuid> на ноде удаляется вручную (lvremove)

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

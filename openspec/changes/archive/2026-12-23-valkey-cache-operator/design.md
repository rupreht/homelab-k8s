# Design

## Context

См. `proposal.md` — «Why». Ниже состояние кластера и ограничения, которые
определяют решение (сверено с живым кластером, чартом 0.6.0 и исходниками
оператора `v0.6.0` 23.12.2026):

- Кластер: 3 ноды (все control-plane+worker, etcd-кворум 2/3), Kubernetes
  v1.36.8; CNI Cilium 1.20.5; CSI TopoLVM 0.43.0; приватный registry
  `192.168.88.210:5000`.
- `nuc3` отгорожена taint `dedicated=blocked:NoSchedule` (allocatable
  `3250m`/`3217544Ki`); рабочие ноды — `nuc1` и `nuc2`.
- TopoLVM: StorageClass `topolvm-thin-retain` (`reclaimPolicy: Retain`,
  `volumeBindingMode: WaitForFirstConsumer`, xfs); репликации томов нет — PV
  живёт на одной ноде.
- Тенант `dev-<логин>` (`k8s/access/tenant.sh`): метка
  `app.kubernetes.io/part-of: homelab`, Pod Security `restricted` (enforce),
  `RoleBinding` группы `k8s-dev-<логин>` → ClusterRole `edit`,
  `ResourceQuota` (`requests/limits`: `16` CPU / `16Gi`, `pods: 30`,
  `persistentvolumeclaims: 6`, `requests.storage: 60Gi`), запрет
  `high-priority`, `LimitRange` (`defaultRequest 100m/256Mi`,
  `default 500m/512Mi`). Namespace `dev-alice` в кластере сейчас нет.
- Наблюдаемость: VictoriaMetrics Operator v0.76.0 (VMAgent `scraper` ×2,
  VMAlert `ruler` ×2); VMAgent выбирает `ServiceMonitor`/`PrometheusRule` по
  метке `release=monitoring` во всех namespace; VMAgent-поды работают под
  ServiceAccount `monitoring/vmagent-scraper`; конвертер VM-оператора делает
  `VMServiceScrape`/`VMRule`; алерты идут в Alertmanager → `tg-relay`.
- Закрытый контур: чарты — в `/opt/offline/charts` (`images/onprem/build.sh`,
  `images/cloud/scripts/05-assets.sh`), образы — в `images/common/images.list`
  и приватном registry по дайджесту.
- Исходники оператора `v0.6.0` (проверено): под Valkey и сайдкар-экспортёр
  получают `securityContext` (`runAsNonRoot`, `runAsUser/Group/FSGroup 1001`,
  `capabilities.drop: [ALL]`, `allowPrivilegeEscalation: false`,
  `readOnlyRootFilesystem: true`, `seccompProfile: RuntimeDefault`) —
  совместимы с `restricted`; `volumePermissions: true` добавляет init-контейнер
  от root (`chown`) — с `restricted` несовместим; дефолтные ресурсы заданы
  (сервер ~`100m`/`128Mi`…`150m`/`192Mi`, экспортёр `50m`/`64Mi` →
  `100m`/`128Mi`).

## Goals / Non-Goals

**Goals:**

- Платформа даёт команде всё, чтобы заказать Valkey самостоятельно: оператор
  cluster-wide, права в `edit`, проверенный пример под ограничения тенанта.
- Оператор воспроизводим из закрытого контура и наблюдаем в общем контуре.
- Пример не нарушает `restricted` Pod Security, `ResourceQuota`/`LimitRange` и
  не размещается на `nuc3`.

**Non-Goals:**

- Платформенный общий инстанс Valkey / namespace `valkey`.
- HA (реплики/Sentinel/HAProxy, cluster mode), TLS, S3-бэкапы.
- Публикация в LAN/WAN и DNS-MikroTik; доставка через Argo CD.
- Правки `k8s/access/tenant.sh`, квот тенанта, прав на админские CRD оператора.

## Decisions

### D1. Оператор: hyperspike/valkey-operator 0.6.0

Выбран **hyperspike/valkey-operator** (чарт `valkey-operator` 0.6.0, релиз
`v0.6.0` от 22.12.2026). Альтернативы:

- *официальный `valkey-io/valkey-operator` 0.10.1* — README помечает как
  «EARLY DEVELOPMENT … not ready for production use», единственный CRD
  `ValkeyCluster` (только cluster mode, scale-out требует Valkey 9.0+), нет
  standalone-режима и `ValkeyUser` (ACL-пользователей на приложение).
- *официальный Helm-чарт `valkey` 1.1.1 без оператора* — команда получает
  StatefulSet+Sentinel вручную: нет самообслуживания CRD-объектами, ACL-пользователей
  с генерацией Secret, ServiceMonitor/правил и Cilium-политики «из коробки».

Почему hyperspike: самообслуживание через `Valkey`/`ValkeyUser`, standalone-режим
(обычные клиентские библиотеки), пароль/ротация в Secret, нативные Cilium-политики,
ServiceMonitor+PrometheusRule в чарте, подписанные образы/чарт.

### D2. Только оператор + пример: команды заказывают сами

Платформа устанавливает только оператор (`valkey-operator-system`), даёт RBAC
самообслуживания и пример манифестов; платформенный инстанс и namespace `valkey`
не создаются. Оператор работает cluster-wide (`watchNamespaces: []` → один
`ClusterRole` `valkey-operator-manager-role`). Альтернатива — общий инстанс на
все команды — отклонена заказчиком: изоляция, свои квоты и свой ACL у каждой
команды важнее экономии подов.

### D3. RBAC самообслуживания: aggregated `ClusterRole` `valkey-editor`

`k8s/valkey/rbac.yaml`:

```yaml
kind: ClusterRole
metadata:
  name: valkey-editor
  labels:
    rbac.authorization.k8s.io/aggregate-to-edit: "true"
rules:
  - apiGroups: ["hyperspike.io"]
    resources: ["valkeys", "valkeyusers"]
    verbs: ["*"]
```

Почему так: в `dev-*` уже выдан `ClusterRole edit` (`k8s/access/tenant.sh`) —
агрегация даёт тенантам `Valkey`/`ValkeyUser` в своём namespace без правки
`tenant.sh` и без персональных RoleBinding. Админские CRD (`valkeybackups`,
`valkeyglobals`, `valkeyscheduledbackups`, `valkeystreamgroups`) не агрегируются —
остаются у администраторов (`backup`/restore — вне области, `ValkeyGlobal` —
мультикластер, `ValkeyStreamGroup` — сервисная надстройка). Альтернатива —
RoleBinding на каждую группу `k8s-dev-*` — требует правки `tenant.sh` и
дублирования; отклонена.

### D4. Пример Valkey (`k8s/valkey/examples/valkey.yaml`)

```yaml
apiVersion: hyperspike.io/v1
kind: Valkey
metadata:
  name: valkey
spec:
  standalone: true                  # cluster mode выключен, один под
  image: 192.168.88.210:5000/hyperspike/valkey:9.2.1@sha256:5c008379…
  exporterImage: 192.168.88.210:5000/hyperspike/valkey-sidecar:v0.0.51@sha256:54bf27d1…
  affinity:
    nodeAffinity:                   # nuc3 — taint dedicated=blocked:NoSchedule
      requiredDuringSchedulingIgnoredDuringExecution: … [nuc1, nuc2]
  resources:
    requests: {cpu: 100m, memory: 256Mi}
    limits:   {cpu: 500m, memory: 512Mi}
  exporterResources:
    requests: {cpu: 20m, memory: 32Mi}
    limits:   {cpu: 100m, memory: 64Mi}
  extraConfig: |                    # строка valkey.conf, не map
    maxmemory 384mb
    maxmemory-policy noeviction
  persistence: {mode: rdb+aof}
  storage:                          # шаблон PVC (spec.storage.spec)
    spec:
      storageClassName: topolvm-thin-retain
      resources: {requests: {storage: 1Gi}}
  persistentVolumeClaimRetentionPolicy: {whenDeleted: Retain, whenScaled: Retain}
  networkPolicy:
    enabled: true
    type: Cilium
    metrics:
      - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: monitoring}}
  prometheus: true
  serviceMonitor: true
  prometheusLabels: {release: monitoring}
```

Обоснование параметров:

- **`standalone: true`** — клиенты работают обычными библиотеками, один Service
  `valkey.<ns>.svc:6379`; HA (Sentinel/Cluster) — отдельный change.
- **Ресурсы явно, `volumePermissions` не включаем**: `ResourceQuota` `dev-*`
  требует requests/limits у каждого контейнера (дефолты оператора есть, но
  пример не должен зависеть от них); `volumePermissions` добавляет root
  init-контейнер и отклоняется `restricted` (TopoLVM не нуждается — fsGroup
  1001 делает том доступным).
- **`maxmemory: 384Mi`, `maxmemory-policy: noeviction`** — потолок данных ниже
  memory-лимита контейнера (RDB/AOF форк), `noeviction` не вытесняет чужие
  ключи молча: приложения получают явную ошибку записи.
- **PVC 1Gi `topolvm-thin-retain`, `rdb+aof`, `Retain`** — при `maxmemory 384Mi`
  AOF-перезапись (старый+новый файл) и RDB укладываются в 1Gi; дефолт оператора
  8Gi (`docs/storage.md`) зря расходует `nuc-vg/topolvm_thinpool`; 512Mi мало
  под rewrite; шаблон PVC неизменяем (`StorageSynced`), поэтому размер сразу 1Gi.
- **`nodeAffinity` `[nuc1, nuc2]`** — `nuc3` отгорожена taint и мала
  (`3.1GiB`); TopoLVM всё равно закрепляет PV за нодой первого планирования.
- **`networkPolicy` Cilium**: `clients` не задаём — по умолчанию оператор
  открывает `6379` только подам namespace'а инстанса (наименьшие права);
  `metrics` — `9121` из `monitoring`. Как открыть доступ другому namespace —
  в README (`networkPolicy.clients`).
- **`prometheus` + `serviceMonitor` + `prometheusLabels.release: monitoring`** —
  ServiceMonitor инстанса подхватывается VMAgent'ом; метрики оператора
  (`valkey_cluster_*` с метками `namespace`/`name`) уже покрывают алерты
  `ValkeyUnavailable`/`ValkeyNotReady` для любого инстанса.
- **Образы по дайджесту из приватного registry** — пример не зависит от
  дефолтов чарта (`config.valkeyImage`).

### D5. Аутентификация и ACL

- `anonymousAuth: false` (дефолт); пароль `default` оператор генерирует в Secret
  `valkey` (namespace инстанса, ключ `password`) — в git секретов нет.
- Приложениям — отдельный `ValkeyUser` (`k8s/valkey/examples/valkeyuser.yaml`,
  пользователь `app-user`, `keys: ["app:*"]`, `commands: ["+@read", "+@write",
  "-@dangerous"]`): оператор генерирует Secret `app-user-valkey-user`
  (`username/password/host/port/uri`), ротация с grace 5m. Внутренние
  пользователи (`_operator`, `_replication`, `_exporter`) — в Secret
  `<name>.auth-conf`.

### D6. Наблюдаемость

- Чарт: `monitoring.enabled=true`, `monitoring.labels.release: monitoring` →
  ServiceMonitor оператора (HTTPS `8443`, `bearerTokenFile`,
  `insecureSkipVerify`, `honorLabels: true`) и PrometheusRule
  (`valkey-operator.valkeys`, `valkey-operator.operator`: `ValkeyUnavailable`,
  `ValkeyNotReady`, `ValkeyReshardFailing`, `ValkeyPaused`, `ValkeyOperatorDown`,
  `ValkeyOperatorReconcileErrors`).
- RBAC: `ClusterRoleBinding valkey-operator-metrics-reader` (роль чарта,
  `nonResourceURLs: [/metrics]`) → ServiceAccount `monitoring/vmagent-scraper`;
  без него VMAgent получает `403` (менеджер проверяет токен TokenReview +
  SubjectAccessReview).
- Конвертер VM-оператора превращает ServiceMonitor/PrometheusRule в
  `VMServiceScrape`/`VMRule`; правила алертов `severity: critical|warning|info`
  идут в существующий маршрут Alertmanager → `tg-relay` без правок.

### D7. Совместимость примера с `dev-*` (restricted + квоты)

Проверено по исходникам оператора `v0.6.0`: `statefulset.go` задаёт pod/container
`securityContext` (`runAsNonRoot`, UID/GID/fsGroup `1001`, `capabilities.drop:
[ALL]`, `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`,
`seccompProfile: RuntimeDefault`), `containers.go` — то же для экспортёра →
`restricted` выполняется, пока `volumePermissions` выключен. `ResourceQuota`
`dev-*` требует requests/limits у каждого контейнера — пример задаёт и
`resources`, и `exporterResources`; суммарный запрос пода ~`120m`/`288Mi` и
1 PVC 1Gi укладываются в квоту тенанта (`30` подов, `6` PVC, `60Gi`, `16`
CPU/`16Gi`). `LimitRange` тенанта сработает только на контейнерах без
requests/limits — в примере таких нет. `Pod Security` `restricted` также требует
запрета `hostNetwork/hostPath/privileged` — оператор их не использует.

### D8. Состав файлов и порядок поставки

| Файл | Содержимое |
| --- | --- |
| `k8s/valkey/operator-values.yaml` | values чарта `valkey-operator` 0.6.0: образ менеджера из приватного registry, `config.valkeyImage`/`config.exporterImage` по дайджесту, `monitoring.*`, ресурсы менеджера, `watchNamespaces: []` |
| `k8s/valkey/rbac.yaml` | aggregated `ClusterRole valkey-editor` (`aggregate-to-edit: "true"`, `valkeys`/`valkeyusers`) |
| `k8s/valkey/metrics-rbac.yaml` | `ClusterRoleBinding valkey-operator-metrics-reader` → `monitoring/vmagent-scraper` |
| `k8s/valkey/examples/valkey.yaml` | пример `Valkey` (D4); без `metadata.namespace` — применяется в namespace команды |
| `k8s/valkey/examples/valkeyuser.yaml` | пример `ValkeyUser` `app-user` к `Valkey` `valkey` (D5) |
| `k8s/valkey/README.md` | шаблон `.clinerules/IaC.md`: Файлы, Предварительные требования, Установка (оператор, RBAC), Как заказать Valkey, Как выдать приложению, Проверка, Удаление |

Компонент — вне GitOps (как CNPG, VictoriaMetrics, OTel, Cilium): ни Helm-релиз,
ни манифесты не ведутся Application'ом в `apps/`. Порядок: Helm оператора →
`kubectl apply -f k8s/valkey/rbac.yaml -f k8s/valkey/metrics-rbac.yaml` → пример
применяет команда сама в своём namespace (CR попадает в кластер только после
установки CRD — в README «Порядок важен»).

### D9. Приоритет подов — не задаётся

CRD `Valkey` 0.6.0 не имеет поля `priorityClassName`, чарт не параметризует
`priorityClassName` менеджера: поды Valkey/экспортёра и менеджер получают
приоритет `0`. Патч шаблона отклонён (оператор перезапишет при reconcile).
Митигация: малые requests, `nodeAffinity` на `nuc1`/`nuc2` с запасом памяти;
в `dev-*` запрещён только `high-priority`.

### D10. Пины версий и поставка (закрытый контур)

| Компонент | Пин | Где закреплено | Источник |
| --- | --- | --- | --- |
| Чарт `valkey-operator` | **0.6.0** (app `v0.6.0`), tgz `sha256:0b22a3ad9716198aeb516ecc30faef636a159eb6fb0bab4b5aee44e93361eff9` | `k8s/valkey/operator-values.yaml` (команда `--version 0.6.0`), `images/onprem/build.sh` (`CHART_VALKEY_OPERATOR`), `images/cloud/scripts/05-assets.sh` (`CHARTS`), `/opt/offline/charts/valkey-operator-0.6.0.tgz` | релиз `hyperspike/valkey-operator` `v0.6.0` от 22.12.2026 (`api.github.com/repos/hyperspike/valkey-operator/releases/tags/v0.6.0`, asset `valkey-operator-0.6.0.tgz`), OCI `oci://ghcr.io/hyperspike/charts/valkey-operator` версии 0.6.0 |
| Оператор | `ghcr.io/hyperspike/valkey-operator:v0.6.0@sha256:409fd56d431fc160e2a6fea60051f307a25b83453f11a4a3558db36c2bb09a08` | `operator-values.yaml` (`controllerManager.manager.image`), `images/common/images.list`, `docs/versions.md` | GHCR registry API (manifest list) 23.12.2026 |
| Valkey | `ghcr.io/hyperspike/valkey:9.2.1@sha256:5c0083798a591b1bd33440465684207e9bd4d370a599abbe69cdbcf0143cf4b6` | `examples/valkey.yaml` (`spec.image`), `operator-values.yaml` (`config.valkeyImage`), `images/common/images.list` | дефолт `VALKEY_VERSION ?= 9.2.1` в `Makefile` тега `v0.6.0` и `config/manager/manager.yaml` (`valkeyImage: ghcr.io/hyperspike/valkey:9.2.1`); дайджест — GHCR API 23.12.2026 |
| Экспортёр | `ghcr.io/hyperspike/valkey-sidecar:v0.0.51@sha256:54bf27d19fc3225b2d39ba6c07ebc456411ddb1df767a98c0a578c49a9f0f2ba` | `examples/valkey.yaml` (`spec.exporterImage`), `operator-values.yaml` (`config.exporterImage`), `images/common/images.list` | дефолт `config.exporterImage` в `values.yaml`/`config/manager/manager.yaml` чарта 0.6.0; дайджест — GHCR API 23.12.2026 |

Поставка без интернета: три образа копируются в приватный registry
`192.168.88.210:5000` (`crane copy` сохраняет дайджест) по путям
`192.168.88.210:5000/hyperspike/{valkey-operator,valkey,valkey-sidecar}`;
чарт — в `/opt/offline/charts/valkey-operator-0.6.0.tgz` и в `05-assets.sh`.
В values/примере образы указываются ссылками на приватный registry с тем же
дайджестом (тег + `@sha256:…`); оператор допускает digest-пин (определение
версии для version-gated конфига отключается, такие директивы не используем).

## Сетевые требования

| Направление | Источник | Порт | Правило |
| --- | --- | --- | --- |
| Клиенты инстанса | поды namespace'а инстанса (`networkPolicy.clients` не задан) | `6379` | разрешено CNP `valkey` (создаёт оператор по примеру) |
| Метрики инстанса | namespace `monitoring` | `9121` | разрешено CNP `valkey` |
| Метрики оператора | VMAgent `monitoring/vmagent-scraper` | `8443` HTTPS | ServiceMonitor + `ClusterRoleBinding valkey-operator-metrics-reader` |
| Свои поды инстанса | поды Valkey | `6379`/`16379` | разрешено политикой оператора |
| LAN/WAN | вне кластера | любой | недоступно: Service только ClusterIP, нет LB-IP/Gateway/dst-nat |

## Порядок применения и откат

Порядок (идемпотентно на каждом шаге):

1. Пины и поставка: `images/common/images.list` (+3 образа), `crane copy` в
   `192.168.88.210:5000`, `images/onprem/build.sh` (`CHART_VALKEY_OPERATOR`),
   `images/cloud/scripts/05-assets.sh` (+ чарт в офлайн-набор), `docs/versions.md`.
2. Оператор: `helm upgrade --install valkey-operator /opt/offline/charts/valkey-operator-0.6.0.tgz
   --namespace valkey-operator-system --create-namespace --version 0.6.0
   -f k8s/valkey/operator-values.yaml` (в сети с интернетом — чарт из
   `https://github.com/hyperspike/valkey-operator/releases/download/v0.6.0/valkey-operator-0.6.0.tgz`).
3. RBAC: `kubectl apply -f k8s/valkey/rbac.yaml -f k8s/valkey/metrics-rbac.yaml`.
4. Проверки из `k8s/valkey/README.md` (сценарии спеки на временном `dev-*`,
   затем удалить демо-объекты), фактические выводы — в README; обновить
   `docs/plan.md`.

Откат (обратный порядок; что остаётся):

1. Удалить созданные командами инстансы (`kubectl -n <ns> delete valkey <имя>`) —
   уходят StatefulSet, Service, `CiliumNetworkPolicy`, Secret'ы (ownerReferences),
   **PVC/PV остаются** (`Retain`); удаление данных — вручную
   (`kubectl -n <ns> delete pvc -l app.kubernetes.io/instance=<имя>`, затем PV).
2. `kubectl delete -f k8s/valkey/rbac.yaml -f k8s/valkey/metrics-rbac.yaml` —
   уходят aggregated `ClusterRole` и binding (права `edit` перестают включать
   `valkeys`/`valkeyusers`).
3. `helm uninstall valkey-operator -n valkey-operator-system` — **CRD остаются**
   (Helm не удаляет CRD); удаление вручную (`kubectl delete crd
   valkeys.hyperspike.io valkeyusers.hyperspike.io valkeybackups.hyperspike.io
   valkeyglobal.hyperspike.io valkeyscheduledbackups.hyperspike.io
   valkeystreamgroups.hyperspike.io`) — только после удаления CR-объектов, иначе
   данные PVC останутся без владельца.
4. Откат пинов (`images.list`, скрипты, `docs/versions.md`).
5. `helm uninstall` — namespace `valkey-operator-system` удаляется вручную
   (`kubectl delete ns valkey-operator-system`), если он больше не нужен.

## Риски / компромиссы

- **TopoLVM без репликации (теперь на стороне команды).** PV живёт на ноде пода
  (`nuc1`/`nuc2`); при потере ноды под `Pending`, данные недоступны до возврата
  ноды. Митигация: пример фиксирует 1Gi `topolvm-thin-retain` и `rdb+aof`;
  риск и отсутствие бэкапов — в README; бэкапы (S3) — отдельный change.
- **Ёмкость `nuc3`.** `nuc3` — `3250m`/`3217544Ki` и taint
  `dedicated=blocked:NoSchedule`: оператор и пример не планируются туда (у
  оператора — маленький Deployment `10m`/`64Mi`; пример — `nodeAffinity`
  `[nuc1, nuc2]`). Если команда уберёт `nodeAffinity` из своего CR, taint всё
  равно не пустит под на `nuc3`, пока taint не снят администратором.
- **Кворум etcd 2/3.** Установка не требует рестарта нод и control-plane; CR
  команд создают по одному поду Valkey — на кворум не влияет.
- **Свежесть релиза оператора.** `v0.6.0` от 22.12.2026 (накануне), основное
  изменение — Sentinel+HAProxy (не используется); предыдущий `v0.5.5` — та же
  ветка. Митигация: пин, проверка всех Scenario; при регрессиях — откат Helm на
  `v0.5.5` (поля `standalone`/ACL/persistence совместимы).
- **Приоритет 0 у подов.** CRD/чарт не дают задать `priorityClassName`: при
  нехватке памяти под инстанса может быть вытеснен подом с `medium-priority`
  (в `dev-*` разрешён `medium-priority`). Митигация: малые requests, запас
  памяти `nuc1`/`nuc2`, риск в README; постоянное решение — admission-политика
  (вне области).
- **RBAC: `edit` даёт Valkey.** Любой с `edit` в namespace может создать
  `Valkey`/`ValkeyUser` (это и есть цель самообслуживания); границы — квота
  namespace (`dev-*` ограничивает CPU/память/PVC) и `restricted` Pod Security.
  В прочих namespace (`keycloak` и т.п.) права остаются у администраторов.
- **Права на чтение метрик оператора.** Без `ClusterRoleBinding` на
  `monitoring/vmagent-scraper` ServiceMonitor оператора даёт `403` и ложные
  `ValkeyOperatorDown`. Митигация: шаг 3 порядка применения и проверка
  `up{namespace="valkey-operator-system"} == 1`.
- **Секреты вне git.** Пароль `default` и пароли ACL-пользователей — только в
  Secret'ах namespace инстанса; при удалении CR Secret'ы удаляются, пароли
  генерируются заново.

## Проверка принципов проекта

| Гейт / принцип (`.clinerules/SDD.md`) | Как выполняется |
| --- | --- |
| Спека раньше реализации | change `valkey-cache-operator`: proposal → spec → design → tasks; реализация после ревью |
| Воспроизводимость и пины | D10: чарт 0.6.0 + три образа по дайджесту с источником (GHCR API 23.12.2026), без плавающих тегов; пример пинит образы |
| Закрытый контур | чарт в `/opt/offline/charts`, образы в `images/common/images.list` и приватном registry `192.168.88.210:5000`, digest-ссылки в values/примере |
| Идемпотентность | `helm upgrade --install`, `kubectl apply`; сценарий спеки «Повторное применение не перезапускает оператор и инстанс» |
| Обратимость | раздел «Порядок применения и откат»: PVC остаётся, CRD и CR остаются после `helm uninstall`, RBAC снимается |
| Проверяемость | каждый Scenario — команда и ожидаемый вывод; фактические выводы — в README |
| Документация на русском, без секретов | `k8s/valkey/README.md` по шаблону `.clinerules/IaC.md`; в git только ссылки на Secret'ы/placeholder'ы |
| Топология и кворум etcd | оператор и поды Valkey — `nuc1`/`nuc2`; ноды не выводятся из строя, рестарт control-plane не требуется |
| TopoLVM без репликации | риск локального тома зафиксирован (README, «Риски»); пример — 1Gi `topolvm-thin-retain` |
| Ёмкость `nuc3` | `nuc3` отгорожена taint и исключена `nodeAffinity` примера |
| IP-план | новых адресов нет: ClusterIP Service, без LB-IP, без DNS/MikroTik |

Нарушений принципов нет — «Учёт сложности» не требуется.

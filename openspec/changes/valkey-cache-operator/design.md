# Design

## Context

См. `proposal.md` — «Why». Ниже только состояние кластера и ограничения, которые
определяют решение (сверено с живым кластером и репозиторием 23.12.2026):

- Кластер: 3 ноды (все control-plane+worker, etcd-кворум 2/3), Kubernetes
  v1.36.8; CNI Cilium 1.20.5 (Gateway API v1.6.3, LB IPAM, BGP); CSI TopoLVM
  0.43.0; приватный registry `192.168.88.210:5000`; Argo CD v3.6.7 (чарт
  `argo-cd` 10.20.12) с app-of-apps `apps/` и ручной синхронизацией.
- `nuc3` отгорожена taint `dedicated=blocked:NoSchedule` (allocatable
  `3250m`/`3217544Ki`); рабочие для нагрузок — `nuc1` (`11418792Ki` allocatable,
  занято ~6.6Gi) и `nuc2` (`15515076Ki`, занято ~7.9Gi).
- TopoLVM: StorageClass `topolvm-thin-retain` (`reclaimPolicy: Retain`,
  `volumeBindingMode: WaitForFirstConsumer`, xfs, device-class `lvm-thin`);
  репликации томов нет — PV живёт на одной ноде и получает её topology.
- Наблюдаемость: VictoriaMetrics Operator v0.76.0 (VMAgent `scraper` ×2,
  VMAlert `ruler` ×2); VMAgent выбирает `ServiceMonitor`/`PrometheusRule` по
  метке `release=monitoring` во всех namespace; VMAgent-поды работают под
  ServiceAccount `monitoring/vmagent-scraper` (проверено `pods_get`); конвертер
  VM-оператора превращает `ServiceMonitor`→`VMServiceScrape`,
  `PrometheusRule`→`VMRule`; доставка алертов — Alertmanager → `tg-relay`.
- Namespace'ы лаборатории несут метку `app.kubernetes.io/part-of: homelab`
  (`argocd`, `monitoring`, `registry`, `public-gateway`, а также `dev-*` из
  `k8s/access/tenant.sh`); namespace `keycloak` метки не имеет.
- Закрытый контур: чарты — в `/opt/offline/charts` (`images/onprem/build.sh`,
  `images/cloud/scripts/05-assets.sh`), образы — в
  `images/common/images.list` и в приватном registry по дайджесту.
- Приоритеты: `high-priority`/`medium-priority`/`low-priority` (в dev-* запрещён
  `high-priority`).

## Goals / Non-Goals

**Goals:**

- Один управляемый Valkey-инстанс, пригодный для приложений кластера и
  dev-тенантов: обычные клиентские библиотеки (не Cluster-протокол), пароль и
  отдельные ACL-пользователи на приложение.
- Полная воспроизводимость из закрытого контура и наличие в GitOps-контуре
  (drift-детект Argo CD).
- Наблюдаемость и сетевые ограничения «из коробки» оператора: ServiceMonitor,
  PrometheusRule, CiliumNetworkPolicy.
- Данные (кэш/сессии) переживают пересоздание пода и штатный рестарт.

**Non-Goals:**

- HA (реплики/Sentinel/HAProxy, многошардовый cluster mode) — отложено в
  отдельный change.
- TLS внутри кластера (`rediss://`) — ограничиваемся сетевыми политиками.
- Бэкапы в S3 (`ValkeyBackup`, MinIO) — отдельный change.
- Публикация в LAN/WAN и DNS-MikroTik.
- Автоматическое копирование Secret'ов приложений в их namespace.

## Decisions

### D1. Оператор: hyperspike/valkey-operator 0.6.0

Выбран **hyperspike/valkey-operator** (чарт `valkey-operator` 0.6.0, релиз
`v0.6.0` от 22.12.2026).

Альтернативы:

- *официальный `valkey-io/valkey-operator` 0.10.1 (app v0.10.0)* — README
  прямо помечает как «EARLY DEVELOPMENT … not ready for production use», и CRD
  только один (`ValkeyCluster`, cluster mode; scale-out требует Valkey 9.0+).
  Нет одиночного standalone-режима и ACL-объекта `ValkeyUser`.
- *официальный Helm-чарт `valkey` 1.1.1 без оператора* — StatefulSet+Sentinel
  вручную: нет декларативных ACL-пользователей, ServiceMonitor/правил,
  Cilium-политики; больше ручных манифестов и больше расхождений с операторным
  стилем кластера (CNPG, VictoriaMetrics, OTel).

Почему hyperspike: покрывает требуемое CRD-объектами (`Valkey`, `ValkeyUser`),
есть standalone-режим, ACL-пользователи с генерацией Secret и `uri`, TLS/ACL/
бэкапы на будущее, нативные Cilium-политики, ServiceMonitor+PrometheusRule в
чарте, образы и чарт подписаны (cosign/attestations). Риск свежести релиза —
см. «Риски».

### D2. Топология: одиночный сервер (`standalone: true`)

CR `Valkey` `valkey` в namespace `valkey`:

```yaml
spec:
  standalone: true          # cluster mode выключен; одна нода-под, nodes игнорируется
  persistentVolumeClaimRetentionPolicy:
    whenDeleted: Retain
  persistence:
    mode: rdb+aof
  networkPolicy:
    enabled: true
    type: Cilium
    clients:
      - namespaceSelector:
          matchLabels:
            app.kubernetes.io/part-of: homelab
    metrics:
      - namespaceSelector:
          matchLabels:
            kubernetes.io/metadata.name: monitoring
  prometheus: true
  serviceMonitor: true
  prometheusLabels:
    release: monitoring
```

Почему `standalone: true` (вариант C, согласовано с оператором): клиенты
работают обычными библиотеками (один Service `valkey.valkey.svc:6379`, без
Moved-редиректов Cluster-протокола), ресурсы — один под Valkey + сайдкар
экспортёра на `nuc1`/`nuc2`. Альтернативы A (standalone + 2 реплики + 3 Sentinel +
2 HAProxy: +5–7 подов, +кворум, +HAProxy) и B (cluster mode 3 шарда × 1 реплика:
6 подов Valkey, клиент обязан понимать Valkey Cluster) отклонены как избыточные
для решения «кэш для приложений», их можно добавить отдельным change (Sentinel
требует `standalone`+`replicas`, задаётся только при создании — потому
фиксируем сейчас явно).

### D3. Размещение: только `nuc1`/`nuc2`, без `nuc3`

`spec.nodeSelector` не хардкодит ноду; используется affinity-список
`kubernetes.io/hostname In [nuc1, nuc2]` (как в `k8s/keycloak/db-cluster.yaml`):
`nuc3` имеет taint `dedicated=blocked:NoSchedule` и allocatable `3.1GiB` —
нагрузка туда не планируется. Строгий пин на одну ноду отклонён: свободная
память на `nuc1`/`nuc2` меняется, а PV TopoLVM всё равно закрепляется за нодой
первого планирования (`WaitForFirstConsumer`).

Ресурсы (по образцу `k8s/databases/cnpg/values.yaml`, малые):

- Valkey: requests `100m`/`256Mi`, limits `500m`/`512Mi`.
- экспортёр (сайдкар): `exporterResources` requests `20m`/`32Mi`, limits
  `100m`/`64Mi`.
- `extraConfig: {maxmemory: 384Mi, maxmemory-policy: noeviction}` — потолок
  данных чуть ниже memory-лимита контейнера (RDB/AOF форк и служебные
  структуры), а `noeviction` (дефолт Valkey) не даёт молча вытеснять чужие
  ключи: приложения получают явную ошибку записи.

### D4. Хранилище и персистентность

PVC **1Gi**, `storageClassName: topolvm-thin-retain`, `persistence.mode: rdb+aof`
(`aof.fsync: everysec`), `persistentVolumeClaimRetentionPolicy` — `Retain`
(дефолт). Данные переживают пересоздание пода и рестарт контейнера. TopoLVM без
репликации: том живёт на ноде пода — риск зафиксирован ниже. Альтернатива
`emptyDir`/`persistence.mode: none` отклонена: общий кэш/сессии не должны
обнуляться при каждом rollout пода.

Почему 1Gi, а не дефолт оператора 8Gi (docs `storage.md`: «8Gi by default», задаётся
`spec.storage`): при `maxmemory: 384Mi` (D3) объём данных — сотни MiB, а на
момент AOF-перезаписи одновременно живут старый и новый файл (~2× данных) плюс
RDB-снапшот — всё укладывается в 1Gi с запасом; 8Gi на TopoLVM расходовал бы
thin-pool `nuc-vg/topolvm_thinpool` без пользы. 1Gi — тот же размер, что у PVC
CNPG (`keycloak-db`) и Alertmanager в лаборатории. Альтернатива 512Mi отклонена:
запас под AOF-rewrite+RDB слишком мал (риск `ENOSPC` и остановки записи AOF).
Шаблон PVC неизменяем после создания (`StorageSynced`), поэтому размер
фиксируется сразу.

### D5. Аутентификация и ACL

- `anonymousAuth: false` (дефолт); пароль пользователя `default` генерирует
  оператор в Secret `valkey` (namespace `valkey`, ключ `password`, 16+ символов),
  в git секрета нет. `spec.servicePassword` не задаём: свой Secret — лишний
  ручной шаг и ещё один секрет вне оператора.
- Приложениям рекомендуется отдельный пользователь: `ValkeyUser` в namespace
  `valkey` (`keys`, `channels`, `commands`), оператор генерирует Secret
  `<name>-valkey-user` с ключами `username/password/host/port/uri`; ротация
  пароля пользователя — с grace-периодом (дефолт 5m). В README — пример «как
  выдать Valkey приложению» и как перенести Secret в namespace потребителя
  (вручную/скриптом — вне области change).
- Внутренние пользователи (`_operator`, `_replication`, `_exporter`) и их
  пароли — в Secret `<name>.auth-conf`, создаёт оператор.

### D6. Сеть

- `Service valkey` (ClusterIP, `6379`) в namespace `valkey`, DNS
  `valkey.valkey.svc.cluster.local`. Никаких `LoadBalancer`/`Gateway`/`HTTPRoute`,
  изменений MikroTik и DNS нет.
- `spec.networkPolicy` (`type: Cilium`) — оператор создаёт
  `CiliumNetworkPolicy valkey` в namespace `valkey`: `6379` — подам
  namespace'ов с меткой `app.kubernetes.io/part-of: homelab` (приложения и
  `dev-*`), `9121` — из namespace `monitoring` (namespace `keycloak` метки не
  имеет и доступа не получает); egress не ограничивается. Собственные поды
  Valkey и поды оператора политика пропускает сама.
- Альтернатива `type: Kubernetes` отклонена: CNI — Cilium, нативная CNP даёт
  явную семантику и консистентна с `CiliumClusterwideNetworkPolicy` проекта.

### D7. Наблюдаемость

- Чарт: `monitoring.enabled=true`, `monitoring.labels.release: monitoring` →
  ServiceMonitor оператора (HTTPS `8443`, `bearerTokenFile`, `insecureSkipVerify`,
  `honorLabels: true`) и PrometheusRule (`valkey-operator.valkeys`,
  `valkey-operator.operator`: `ValkeyUnavailable`, `ValkeyNotReady`,
  `ValkeyReshardFailing`, `ValkeyPaused`, `ValkeyOperatorDown`,
  `ValkeyOperatorReconcileErrors`).
- RBAC: `ClusterRoleBinding valkey-operator-metrics-reader` (роль создаёт чарт,
  `nonResourceURLs: [/metrics]`) на ServiceAccount `monitoring/vmagent-scraper` —
  без него VMAgent получит `403` (менеджер проверяет токен через TokenReview +
  SubjectAccessReview).
- Инстанс: `spec.prometheus: true` (сайдкар-экспортёр на `9121`),
  `spec.serviceMonitor: true`, `spec.prometheusLabels: {release: monitoring}` —
  ServiceMonitor Valkey тоже подхватывается VMAgent'ом; конвертер VM-оператора
  даёт `VMServiceScrape`/`VMRule`.
- Правила алертов используют `severity: critical|warning|info` и попадают в
  существующий маршрут Alertmanager → `tg-relay` без правок маршрутов.

### D8. GitOps и состав файлов

| Файл | Содержимое |
| --- | --- |
| `k8s/valkey/namespace.yaml` | Namespace `valkey` (`app.kubernetes.io/part-of: homelab`) |
| `k8s/valkey/operator-values.yaml` | values чарта `valkey-operator` 0.6.0: образ оператора из приватного registry, `config.valkeyImage`/`config.exporterImage` по дайджесту, `monitoring.*`, ресурсы менеджера |
| `k8s/valkey/valkey.yaml` | CR `Valkey valkey` (D2–D7) |
| `k8s/valkey/metrics-rbac.yaml` | ClusterRoleBinding `valkey-operator-metrics-reader` → `monitoring/vmagent-scraper` |
| `k8s/valkey/README.md` | шаблон `.clinerules/IaC.md`: Файлы, Предварительные требования, Установка, Проверка, Как выдать приложению, Удаление |
| `apps/valkey/application.yaml` | Application `valkey` (AppProject `homelab`, `source.path: k8s/valkey`, `destination.namespace: valkey`, без `syncPolicy`) |

Helm-релиз оператора — вне GitOps (как CNPG, VictoriaMetrics, OTel, Cilium):
`k8s/valkey/README.md` фиксирует порядок «Helm оператора → RBAC метрик →
`argocd app sync valkey`». CR `Valkey` в `k8s/valkey/valkey.yaml` попадёт в
кластер только после установки CRD оператора (в README — «Порядок важен»).

### D9. Приоритет подов — не задаётся

CRD `Valkey` 0.6.0 не имеет поля `priorityClassName`, а чарт не параметризует
`priorityClassName` менеджера: поды Valkey/экспортёра получают приоритет `0`,
менеджер оператора — `0`. Патч Deployment/StatefulSet после применения
отклонён (оператор перезапишет шаблон при reconcile). Принято как ограничение;
митигация — малые requests и размещение на `nuc2`/`nuc1` с запасом памяти.
Отдельная admission-политика для priority — вне области.

### D10. Пины версий и поставка (закрытый контур)

| Компонент | Пин | Где закреплено | Источник |
| --- | --- | --- | --- |
| Чарт `valkey-operator` | **0.6.0** (app `v0.6.0`), tgz `sha256:0b22a3ad9716198aeb516ecc30faef636a159eb6fb0bab4b5aee44e93361eff9` | `k8s/valkey/operator-values.yaml` (команда `--version 0.6.0`), `images/onprem/build.sh` (`CHART_VALKEY_OPERATOR`), `images/cloud/scripts/05-assets.sh` (`CHARTS`), `/opt/offline/charts/valkey-operator-0.6.0.tgz` | релиз `hyperspike/valkey-operator` `v0.6.0` от 22.12.2026 (`api.github.com/repos/hyperspike/valkey-operator/releases/tags/v0.6.0`, asset `valkey-operator-0.6.0.tgz`), OCI `oci://ghcr.io/hyperspike/charts/valkey-operator` версии 0.6.0 |
| Оператор | `ghcr.io/hyperspike/valkey-operator:v0.6.0@sha256:409fd56d431fc160e2a6fea60051f307a25b83453f11a4a3558db36c2bb09a08` | `operator-values.yaml` (`controllerManager.manager.image`), `images/common/images.list`, `docs/versions.md` | `crane digest` / GHCR registry API (manifest list) 23.12.2026 |
| Valkey | `ghcr.io/hyperspike/valkey:9.2.1@sha256:5c0083798a591b1bd33440465684207e9bd4d370a599abbe69cdbcf0143cf4b6` | `k8s/valkey/valkey.yaml` (`spec.image`), `operator-values.yaml` (`config.valkeyImage`), `images/common/images.list` | дефолт `VALKEY_VERSION ?= 9.2.1` в `Makefile` тега `v0.6.0` и `config/manager/manager.yaml` (`valkeyImage: ghcr.io/hyperspike/valkey:9.2.1`); дайджест — GHCR API 23.12.2026 |
| Экспортёр | `ghcr.io/hyperspike/valkey-sidecar:v0.0.51@sha256:54bf27d19fc3225b2d39ba6c07ebc456411ddb1df767a98c0a578c49a9f0f2ba` | `k8s/valkey/valkey.yaml` (`spec.exporterImage`), `operator-values.yaml` (`config.exporterImage`), `images/common/images.list` | дефолт `config.exporterImage` в `values.yaml`/`config/manager/manager.yaml` чарта 0.6.0; дайджест — GHCR API 23.12.2026 |

Поставка без интернета: три образа копируются в приватный registry
`192.168.88.210:5000` (`crane copy` сохраняет дайджест) по путям
`192.168.88.210:5000/hyperspike/{valkey-operator,valkey,valkey-sidecar}`;
чарт — в `/opt/offline/charts/valkey-operator-0.6.0.tgz` и в `05-assets.sh`.
В values/CR образы указываются ссылками на приватный registry с тем же
дайджестом (тег + `@sha256:…`); оператор допускает digest-пин (определение
версии для version-gated конфига отключается, но такие директивы мы не
используем).

## Сетевые требования

| Направление | Источник | Порт | Правило |
| --- | --- | --- | --- |
| Клиенты Valkey | поды namespace'ов с `app.kubernetes.io/part-of: homelab` (включая `dev-*`) | `6379` | разрешено (CNP `valkey`) |
| Метрики Valkey | namespace `monitoring` | `9121` | разрешено (CNP `valkey`) |
| Метрики оператора | VMAgent `monitoring/vmagent-scraper` | `8443` HTTPS | ServiceMonitor + ClusterRoleBinding `valkey-operator-metrics-reader` |
| Cilium-агент/оператор | свои поды Valkey | `6379`/`16379` | разрешено политикой оператора |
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
3. RBAC метрик: `kubectl apply -f k8s/valkey/metrics-rbac.yaml`.
4. Namespace и CR: `argocd app sync valkey` (или `kubectl apply -f k8s/valkey/valkey.yaml
   -f k8s/valkey/namespace.yaml`); проверить `Ready=true`.
5. Проверки из `k8s/valkey/README.md` (все Scenario спеки), фактические выводы —
   в README; обновить `docs/plan.md`.

Откат (обратный порядок; что остаётся):

1. `kubectl -n valkey delete valkey valkey` — удаляются StatefulSet, Service,
   `CiliumNetworkPolicy`, сгенерированные Secret'ы (ownerReferences), при этом
   **PVC/PV остаются** (`Retain`) — данные можно переиспользовать или удалить
   вручную (`kubectl -n valkey delete pvc -l app.kubernetes.io/instance=valkey`).
2. `kubectl delete -f k8s/valkey/metrics-rbac.yaml` (уходит ClusterRoleBinding;
   сам ClusterRole создан чартом и удалится с релизом).
3. `helm uninstall valkey-operator -n valkey-operator-system` — **CRD остаются**
   (Helm не удаляет CRD); удаление — вручную (`kubectl delete crd
   valkeys.hyperspike.io valkeyusers.hyperspike.io valkeybackups.hyperspike.io
   valkeyglobal.hyperspike.io valkeyscheduledbackups.hyperspike.io
   valkeystreamgroups.hyperspike.io`) после удаления CR.
4. `argocd app delete valkey` (или удаление `apps/valkey/application.yaml`) и
   откат пинов (`images.list`, скрипты, `docs/versions.md`).
5. `kubectl -n valkey delete namespace valkey` — если namespace больше не нужен.

## Риски / компромиссы

- **TopoLVM без репликации.** PV живёт на ноде пода (`nuc1` или `nuc2`); при
  потере этой ноды под остаётся `Pending`, данные недоступны до возврата ноды
  (другой ноды у тома нет). Митигация: риск зафиксирован в README, режим
  `rdb+aof` сохраняет данные на диске; резервные копии (S3) — отдельный change;
  для критичных к доступности приложений — отдельный change с HA (Sentinel).
- **Ёмкость `nuc3`.** `nuc3` — 4 CPU / ~3.1GiB allocatable и taint
  `dedicated=blocked:NoSchedule`: Valkey и оператор туда не планируются;
  оператор — маленький Deployment (requests `10m`/`64Mi`, limits `500m`/`128Mi`),
  Valkey — один под (`100m`/`256Mi`) на `nuc1`/`nuc2`, где есть запас памяти.
- **Кворум etcd 2/3.** Установка не требует рестарта нод и control-plane;
  одновременно выводится из строя не более одной ноды (rolling пода Valkey —
  одна нода). Риск не меняется относительно текущего состояния.
- **Свежесть релиза оператора.** `v0.6.0` опубликован 22.12.2026 (накануне
  планирования), основное изменение — Sentinel+HAProxy (в этом change не
  используется); предыдущий `v0.5.5` — та же ветка. Митигация: пин, проверка
  всех Scenario после установки; при регрессиях — откат Helm на `v0.5.5`
  (CRD `Valkey` совместимы по полям standalone/ACL/persistence).
- **Приоритет 0 у подов.** CRD/чарт не дают задать `priorityClassName`:
  при нехватке памяти на `nuc2` под Valkey может быть вытеснен подом с
  `medium-priority`. Митигация: малые requests, запас памяти `nuc2`, риск
  задокументирован в README; постоянное решение (admission-политика) — вне
  области.
- **Права на чтение метрик оператора.** Без ClusterRoleBinding на
  `monitoring/vmagent-scraper` ServiceMonitor оператора даёт `403` и алерты
  `ValkeyOperatorDown` ложно срабатывают. Митигация: шаг 3 порядка применения
  и проверка `up{namespace="valkey-operator-system"} == 1`.
- **Секреты вне git.** Пароль `default` и пароли ACL-пользователей живут только
  в Secret'ах namespace `valkey`; при удалении CR Secret'ы удаляются — пароли
  придётся генерировать заново (данные в Valkey не зависят от пароля).

## Проверка принципов проекта

| Гейт / принцип (`.clinerules/SDD.md`) | Как выполняется |
| --- | --- |
| Спека раньше реализации | change `valkey-cache-operator`: proposal → spec → design → tasks; реализация после ревью |
| Воспроизводимость и пины | D10: чарт 0.6.0 + три образа по дайджесту с источником (GHCR API 23.12.2026), без плавающих тегов |
| Закрытый контур | чарт в `/opt/offline/charts`, образы в `images/common/images.list` и приватном registry `192.168.88.210:5000`, digest-ссылки в values/CR |
| Идемпотентность | `helm upgrade --install`, `kubectl apply`, `argocd app sync`; сценарий спеки «Повторное применение не перезапускает Valkey» |
| Обратимость | раздел «Порядок применения и откат»: PVC остаётся, Secret'ы и CNP уходят с CR, CRD остаются |
| Проверяемость | каждый Scenario — команда и ожидаемый вывод; фактические выводы — в README |
| Документация на русском, без секретов | `k8s/valkey/README.md` по шаблону `.clinerules/IaC.md`; в git только ссылки на Secret'ы/placeholder'ы |
| Топология и кворум etcd | Valkey и оператор — поды на `nuc1`/`nuc2`; ноды не выводятся из строя, рестарт control-plane не требуется |
| TopoLVM без репликации | риск локального тома зафиксирован (D4, «Риски», README) |
| Ёмкость `nuc3` | `nuc3` отгорожена taint и исключена affinity; нагрузки малы (requests `120m`/`288Mi` суммарно) |
| IP-план | новых адресов нет: ClusterIP Service, без LB-IP, без DNS/MikroTik |

Нарушений принципов нет — «Учёт сложности» не требуется.

# Design: Централизованная наблюдаемость (OpenTelemetry + Grafana-стек)

## Context

См. `proposal.md` — мотивация. Текущее состояние и ограничения, влияющие на
решения:

- В кластере установлен только `metrics-server` (чарт 3.14.0 / app 0.9.0); в
  `k8s/metrics-server/values.yaml` уже есть выключенные `metrics.enabled` и
  `serviceMonitor.enabled` с пометкой «включить после установки
  kube-prometheus-stack». Prometheus/Alertmanager/Grafana/Loki/Tempo/OTel в
  кластере отсутствуют.
- `docs/plan.md` в Observability и `k8s/monitoring/` уже планирует
  kube-prometheus-stack; `k8s/priority-classes/README.md` относит namespace
  `monitoring` к системным, где разрешён `high-priority` (метка
  `priority.homelab.io/allow-high-priority=true`, `ResourceQuota`
  `deny-high-priority` там не создаётся).
- Хранилище — TopoLVM 0.43.0 (локальные LV в thin-pool
  `nuc-vg/topolvm_thinpool`, репликации нет). Для данных мониторинга есть
  StorageClass `topolvm-thin-retain` (`reclaimPolicy: Retain`,
  `WaitForFirstConsumer`); PV привязан к ноде, под с RWO-томом не переезжает на
  другую ноду без потери данных.
- Закрытый контур: новые чарты — в офлайн-набор (`images/onprem/build.sh`,
  `images/cloud/scripts/05-assets.sh`), новые образы — в
  `images/common/images.list` (с дайджестами) либо в приватный registry
  `192.168.88.210:5000`.
- Ёмкость: самая маленькая нода `nuc3` — 4 CPU / 3.75 GiB allocatable
  (фактически занято ~1.9 GiB, свободно ~1.8 GiB); `nuc1` — 8 CPU / 11.5 GiB,
  `nuc2` — 8 CPU / 15.4 GiB. Все три ноды control-plane, etcd-кворум 2/3.
- Фактические thin-pool на 18.12.2026: `nuc1` 43.3 GiB (занято LV 4 GiB,
  свободно под новые PVC ~29.3 GiB с учётом `spare-gb: 10GiB`), `nuc2`
  50.5 GiB (занято 24 GiB, свободно ~16.5 GiB), `nuc3` 386.6 GiB (занято
  24 GiB, свободно ~352.6 GiB).
- В namespace `lens-metrics` уже работает стек Lens (Prometheus v2.55.1 с PVC
  20Gi `topolvm-thin` на `nuc2`, retention 2d/5GiB, node-exporter ×3,
  kube-state-metrics v2.11.0) — дубликат нашего стека, который занимает 20 GiB
  на `nuc2`. Замер по нему: 107 113 активных серий (~6.9k samples/s при 15 с),
  994 MiB блоков за ~2 суток, RSS Prometheus 712 MiB. Согласовано с оператором:
  перед установкой `lens-metrics` удаляется (и отключается resource stack в
  Lens, чтобы namespace не пересоздавался).
- На машине, где готовится change, нет выхода в интернет: версии чартов не
  выдумываются, а проверяются на шаге 1.1 `tasks.md` командами `helm search
  repo ... --versions` и фиксируются в `docs/versions.md` и values.

## Goals / Non-Goals

**Goals:**

- Одна точка приёма телеметрии внутри кластера: OTLP для метрик/логов/трейсов
  приложений и агент сбора логов подов на каждой ноде.
- Долговременное (15d метрики, 7d логи/трейсы) хранение на локальных PVC с
  предсказуемым retention и декларативными datasources Grafana.
- Границы отказа и стоимость ресурсов, помещающиеся в 3×NUC (включая `nuc3`).
- Воспроизводимая офлайн-поставка и откат.

**Non-Goals (дизайн-уровень):**

- HA/репликация Prometheus/Loki/Tempo, внешний object storage и бэкап данных
  мониторинга.
- Публикация Grafana/Prometheus/OTLP в WAN; SSO Grafana; мультитенантность.
- Замена metrics-server и автоматическое инструментирование приложений.
- Сбор journald, аудита API-сервера, Events и трейсов Cilium/Hubble.

## Целевая среда

Все компоненты — в новом namespace `monitoring` (метка
`priority.homelab.io/allow-high-priority=true`), Helm-релизы с пинованными
версиями и локальными values в `k8s/monitoring/`.

| Компонент | Чарт / режим | PVC (topolvm-thin-retain) | Размещение | Порты/сервисы |
| --- | --- | --- | --- | --- |
| `kube-prometheus-stack` (Prometheus, Alertmanager, Grafana, node-exporter, kube-state-metrics, prometheus-operator) | `prometheus-community/kube-prometheus-stack`, release `monitoring` | Prometheus 15Gi, Alertmanager 1Gi (оба `nuc1`), Grafana 1Gi (`nuc2`) | Prometheus+Alertmanager — `nuc1`, Grafana — `nuc2`; node-exporter — DaemonSet на всех нодах; kube-state-metrics и operator — без PVC | Prometheus :9090 (ClusterIP, remote-write receiver вкл., retention 15d/12GiB), Alertmanager :9093, Grafana :80 |
| `opentelemetry-operator` | `open-telemetry/opentelemetry-operator`, release `opentelemetry-operator` | нет | Deployment в `monitoring`, cluster-wide CRD | webhook :9443 |
| `otel-agent` (CR `OpenTelemetryCollector`) | mode `daemonset` | нет (hostPath `/var/log/pods` ro) | под на каждой ноде, tolerations control-plane | :8888 внутренние метрики |
| `otel-gateway` (CR `OpenTelemetryCollector`) | mode `deployment`, 1 реплика | нет | любая нода, предпочтительно не `nuc1` (не критично) | Service `otel-gateway`: OTLP gRPC :4317, HTTP :4318, метрики :8888 (ClusterIP) |
| Loki | `grafana/loki`, single-binary, 1 реплика | 10Gi | `nuc2` | Service `loki` :3100 (ClusterIP) |
| Tempo | `grafana/tempo`, single-binary, 1 реплика | 10Gi | `nuc3` | Service `tempo` :3200 (query API), :4317 (OTLP от gateway), ClusterIP |
| Grafana Gateway/HTTPRoute | Cilium Gateway `grafana-gateway` + HTTPRoute | нет | — | LB-IP `192.168.88.212`, HTTPS 443, hostname `grafana.homelab.lan` |

Retention и защита от заполнения тома:

- Prometheus: `--storage.tsdb.retention.time=15d` + жёсткий предел
  `size=12GiB` (`prometheusSpec.retentionSize: 12GiB`) на PVC 15Gi;
  `scrapeInterval: 30s` задаётся явно. Оценка: ~110–130k активных серий при
  30 с дают ~0.25–0.35 GiB/день → 15 дней ≈ 4–6 GiB + WAL/компакция, предел
  12 GiB не даст забить пул.
- Loki: `limits_config.retention_period: 168h`, PVC 10Gi; compactor с
  `retention_enabled: true` и `delete_request_store: filesystem`; лимиты
  `ingestion_rate_mb: 10`, `ingestion_burst_size_mb: 20`,
  `max_streams_per_user: 5000` от crash-loop источников. Оценка: ~10–50 MiB/день
  на диске (сжатие), 7 дней < 0.5 GiB; худший случай ограничен квотами.
- Tempo: `compactor.compaction.block_retention: 168h`, PVC 10Gi; лимит
  `ingestion_rate_limit_bytes`; оценка после сжатия ~50–300 MiB/день, 7 дней
  ≈ 0.5–2 GiB; в приложениях рекомендуется head-sampling.
- Alertmanager 1Gi (силенсы/состояние, реально <100 MiB), Grafana 1Gi (БД,
  реально <100 MiB); retention не требуется.

При переполнении — увеличить PVC (`allowVolumeExpansion: true`) или сократить
retention.

Ресурсы (requests, оценка по фактическому замеру 107k серий: RSS Prometheus
712 MiB): Prometheus 500m/1Gi, Alertmanager 50m/128Mi, Grafana 100m/256Mi,
prometheus-operator 100m/128Mi, kube-state-metrics 50m/128Mi, node-exporter
30m/64Mi ×3, OTel operator 100m/128Mi, otel-agent 50m/64Mi ×3, otel-gateway
100m/192Mi, Loki 250m/512Mi, Tempo 200m/256Mi (для Tempo на `nuc3` — limit
512Mi). Суммарно ~1.8 CPU / ~3.2 GiB requests на три ноды; на `nuc3` из
stateful-компонентов только Tempo (плюс мелкие DaemonSet'ы), что оставляет
запас по RAM (~1.4 GiB) и не создаёт OOM-риска для apiserver/etcd.

## Пины и поставка (закрытый контур)

**Пины версий.** Версии не выдумываются: на шаге 1.1 `tasks.md` они
определяются на машине с интернетом и фиксируются в `docs/versions.md` и в
шапках values:

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts
helm repo add grafana https://grafana.github.io/helm-charts
helm repo update
helm search repo prometheus-community/kube-prometheus-stack --versions | head -3
helm search repo open-telemetry/opentelemetry-operator --versions | head -3
helm search repo grafana/loki --versions | head -3
helm search repo grafana/tempo --versions | head -3
```

Берутся последние стабильные версии чартов (не pre-release), совместимые с
Kubernetes 1.36.x; команда установки в README и values содержит `--version`.
Образы фиксируются дайджестами после `helm template <chart> --version <V> -f
values.yaml`, полученными `crane digest` (перечень — минимально необходимые:
prometheus, prometheus-operator, prometheus-config-reloader, alertmanager,
grafana, node-exporter, kube-state-metrics, opentelemetry-operator, collector,
loki, tempo, а также образы sidecar'ов, которые реально рендерятся). 
Необязательные компоненты отключаются, чтобы не тащить лишние образы и не
тратить ёмкость: `prometheus-adapter`, `prometheus-node-exporter` остаётся,
`grafana.sidecar` дашбордов остаётся (нужен минимальный образ, если он есть),
`loki.gateway`, `loki.lokiCanary`, `loki.chunksCache`, `loki.resultsCache`,
`tempo.memcached*`, `tempo.gateway` — выключить; kube-prometheus-stack
`ingress-nginx`/`prometheus-adapter` — выключить (у нас нет ingress-nginx, а
HPA работает через metrics-server).

**Поставка без интернета:**

- чарты `*.tgz` — в `images/onprem/build.sh` (переменные `CHART_*` и список
  загрузки в `assets/offline/charts`) и в `images/cloud/scripts/05-assets.sh`
  (`CHARTS`);
- образы — в `images/common/images.list` (с `@sha256:`), откуда их забирает
  `images/cloud/scripts/04-images.sh` (и пресeed-сборка `onprem`);
- запасной путь для нод текущего кластера — приватный registry
  `192.168.88.210:5000` (загрузка `docker push`/`crane copy`);
- в raw-манифестах/CR `imagePullPolicy: IfNotPresent`, тег = digest.

## Сетевые требования

Внутрикластерные адреса (только ClusterIP, наружу не публикуются):

- `otel-gateway.monitoring.svc:4317` (OTLP gRPC), `:4318` (OTLP HTTP) — приём
  телеметрии приложений и агента; `:8888` — метрики самого Collector (scrape
  Prometheus);
- `prometheus-operated.monitoring.svc:9090` — Prometheus (remote-write receiver
  и запросы); `prometheus-operated` и `alertmanager-operated` — стандартные
  сервисы kube-prometheus-stack;
- `loki.monitoring.svc:3100` — Loki HTTP/OTLP; `tempo.monitoring.svc:4317` —
  OTLP-приём Tempo, `:3200` — query API.

LAN:

- Cilium Gateway `grafana-gateway` (GatewayClass `cilium`) с аннотацией
  `lbipam.cilium.io/ips: "192.168.88.212"` (пул `.200–240`) и меткой
  `bgp: advertise`; listener HTTPS 443 `grafana.homelab.lan` с Secret
  `grafana-tls` (сертификат от лабораторного CA `homelab-ca`, выпускается
  вне git по образцу `k8s/keycloak/tls/issue-cert.sh`, имя `grafana.homelab.lan`);
  listener HTTP 80 + HTTPRoute-редирект 301 на HTTPS (как у Keycloak).
- HTTPRoute `grafana` → Service Grafana в `monitoring`.
- A-запись `grafana.homelab.lan → 192.168.88.212` на MikroTik добавляется
  идемпотентным скриптом `mikrotik/dns-static-grafana.rsc` (копия подхода
  `mikrotik/dns-static.rsc` с `SETTINGS` и sanity-проверкой).
- WAN не затрагивается: на `.212` нет dst-nat MikroTik; публичный Gateway
  (`192.168.88.220`, hostname `sso.homelab.rupreht.ru`) остаётся единственным
  входом из интернета.
- Секреты: `monitoring/grafana-admin` (`admin-user`, `admin-password`) и
  `monitoring/grafana-tls` создаются оператором вручную; в git — только
  команды с placeholder'ами.

## Decisions

### 1. Состав стека: kube-prometheus-stack + OTel Collector + Loki + Tempo + Grafana

Метрики и алерты закрывает `kube-prometheus-stack` (уже в плане, зрелые CRD
ServiceMonitor/PodMonitor, Alertmanager, дашборды и Grafana «из коробки»).
Единый приём приложений — OpenTelemetry Operator/Collector (OTLP + filelog).
Логи и трейсы — Loki и Tempo в single-binary режиме. Так мы получаем
централизованный сбор метрик, логов и трейсов без зоопарка агентов.

Альтернативы: (a) только kube-prometheus-stack — нет логов/трейсов и OTLP;
(b) «чистый OTel» + Mimir/ClickHouse — тяжелее и сложнее для 3×NUC, OTel не
даёт TSDB/PromQL/алертинга; (c) VictoriaMetrics/VictoriaLogs — меньше образов,
но выпадает из уже заложенного в `docs/plan.md` kube-prometheus-stack и
графового стека. Выбран компромисс: стандартный Grafana-стек + OTel как
транспорт/агент.

### 2. Топология OTel: агент (DaemonSet) + шлюз (Deployment)

`otel-agent` (DaemonSet) читает `/var/log/pods/*/*/*.log` через `filelog`
receiver (hostPath ro, tolerations control-plane), обогащает метаданными через
`k8sattributes` и отправляет OTLP на `otel-gateway` (ClusterIP) — не напрямую в
бэкенды, чтобы приложения и агент имели одну неизменяемую точку входа.
`otel-gateway` (Deployment, 1 реплика) принимает OTLP от приложений и агента и
маршрутизирует: метрики → `prometheusremotewrite` в Prometheus
(`--web.enable-remote-write-receiver`), логи → Loki OTLP
(`/otlp/v1/logs`, при необходимости — `loki` exporter на `/loki/api/v1/push`),
трейсы → Tempo OTLP :4317. Метрики нод/кластера не дублируются через OTel:
их собирают node-exporter/kube-state-metrics и kubelet/APIServer/CoreDNS
ServiceMonitor'ы через Prometheus.

Альтернативы: один gateway без DaemonSet — не собрать логи подов; только
DaemonSet без gateway — каждый под приложения ходит на Service DaemonSet'а,
сложнее масштабировать и менять маршрутизацию. Двухзвенная схема — стандарт
OTel и проще в отладке.

### 3. Хранилище: TopoLVM `topolvm-thin-retain`, локальные PVC и распределение по нодам

Все хранимые бэкенды — одна реплика на PVC `topolvm-thin-retain` (данные
переживают удаление пода/`helm uninstall`, но привязаны к ноде). Раскладка:
Prometheus 15Gi и Alertmanager 1Gi — `nuc1`; Loki 10Gi и Grafana 1Gi — `nuc2`;
Tempo 10Gi — `nuc3` (`nodeSelector` по `kubernetes.io/hostname`, как у registry
в `k8s/registry/`). Это не даёт HA, но не позволяет потере одной ноды унести
все три сигнала сразу и уважает ёмкость каждой ноды.

**Почему не «все PVC на `nuc3`».** В thin-pool `nuc3` действительно огромный
запас (~352 GiB свободно), но TopoLVM — локальное хранилище: PVC на `nuc3`
означает, что и под с ним навсегда привязан к `nuc3`. На `nuc3` всего 3.75 GiB
allocatable RAM, из которых уже занято ~1.9 GiB (apiserver, etcd, Cilium,
registry, БД), свободно ~1.8 GiB. Prometheus (фактически ~712 MiB RSS при 107k
сериях, плюс пики компакции), Loki (~300–500 MiB), Tempo (~250–400 MiB),
Grafana и Alertmanager в сумме требуют ~1.5–2.2 GiB фактической памяти — все
PVC на `nuc3` привели бы к memory pressure и OOM-риску, в том числе для
apiserver/etcd на этой ноде. Поэтому на `nuc3` вынесен только самый лёгкий по
памяти stateful-компонент — Tempo (limit 512Mi); Prometheus/Alertmanager и
Loki/Grafana живут на `nuc1`/`nuc2`, где свободно ~8 и ~11 GiB RAM и есть
место в thin-pool (после удаления `lens-metrics` на `nuc2` освобождается
20 GiB).

Арифметика пула перед установкой (с `spare-gb: 10GiB` и уже занятыми LV):
`nuc1` 4 + 16 + 10 = 30 из 43.3 GiB (запас ~13 GiB); `nuc2` после удаления
`lens-metrics` 4 + 11 + 10 = 25 из 50.5 GiB (запас ~25 GiB); `nuc3`
24 + 10 + 10 = 44 из 386.6 GiB (запас ~342 GiB). Проверка порогов — задача 1.3
(`sudo lvs`/`kubectl get pv`): свободно на `nuc1` ≥ 26 GiB, на `nuc2` ≥ 21 GiB,
на `nuc3` ≥ 20 GiB и ≥ 1.5 GiB свободной RAM на `nuc3`.

Альтернативы: все PVC на `nuc3` — см. выше (упирается в RAM `nuc3`);
`emptyDir`/hostPath — потеря истории при рестарте пода; MinIO/S3 — нет в
кластере (появляется отдельным change `keycloak-db-backup-s3`); NFS/Ceph — вне
контура; HA-реплики Prometheus/Loki/Tempo — избыточны для лаборатории и не
влезают в ёмкость/без shared storage.

### 3.1. Удаление дублирующего стека `lens-metrics`

Lens развернул собственный resource stack (`lens-metrics`): Prometheus v2.55.1
с PVC 20Gi `topolvm-thin` на `nuc2` (retention 2d, size cap 5GiB),
node-exporter ×3 и kube-state-metrics v2.11.0. Он дублирует наши node-exporter,
kube-state-metrics и Prometheus, конфликтует по именам/нагрузке и занимает
20 GiB thin-pool `nuc2`. Решение (согласовано с оператором): удалить namespace
`lens-metrics` до установки стека (`kubectl delete namespace lens-metrics`,
PVC `Delete` удалит LV сам) и отключить resource stack в приложении Lens,
чтобы namespace не пересоздавался. Потеря данных — 2 дня метрик без правил
алертов, ценности нет; после установки kube-prometheus-stack история начнётся
заново.

### 4. Loki и Tempo: single-binary с filesystem storage

Loki: `deploymentMode: SingleBinary`, `auth_enabled: false`, schema v13 (tsdb,
filesystem, replication_factor 1), retention 168h через compactor, кэши
(memcached) и canary/gateway отключены — минимум подов и образов. Tempo:
single-binary, `storage.trace.backend: local` + PVC, retention 168h через
compactor, memcached отключён. Если выбранная версия Helm-чарта Tempo не
поддерживает single-binary через values (проверяется `helm show values` в
шаге 1.1), Tempo разворачивается raw-манифестами из того же закреплённого
образа; это не меняет спеку и остальные решения.

### 5. Grafana: datasources декларативно, LAN-вход через Cilium Gateway

Grafana ставится сабчартом kube-prometheus-stack с персистентностью (1Gi,
`topolvm-thin-retain`), администратор — из Secret `grafana-admin`
(`grafana.admin.existingSecret`, ключи `admin-user`/`admin-password`).
Datasources: Prometheus создаёт чарт; Loki и Tempo добавляются через
`grafana.additionalDataSources` (ClusterIP-адреса). Правила алертов — штатные
kube-prometheus-stack (`PrometheusRule`) плюс место для прикладных правил.
LAN-вход — отдельные Gateway/HTTPRoute в `k8s/monitoring/` по образцу Keycloak
(LB-IP `.212`, TLS `homelab-ca`, редирект HTTP→HTTPS). Grafana не публикуется
в WAN (нет правила MikroTik), OTLP/Prometheus/Loki/Tempo — только ClusterIP.

### 6. metrics-server остаётся и подключается к Prometheus

`metrics-server` не заменяется (нужен для Metrics API/HPA). После установки
kube-prometheus-stack в `k8s/metrics-server/values.yaml` включаются
`metrics.enabled: true` и `serviceMonitor.enabled: true`, выполняется
`helm upgrade --install` того же релиза и проверяется, что Prometheus видит
метрики metrics-server.

## Риски / Trade-offs

- **[TopoLVM без репликации: нода с PVC мониторинга упала → соответствующая
  история недоступна до возврата ноды]** → распределили бэкенды по разным
  нодам, PVC `Retain`; HA-репликация — отдельный change при появлении
  распределённого хранилища. При потере одной ноды etcd-кворум 2/3 сохраняется,
  API и приложения работают.
- **[Ёмкость RAM: `nuc3` 4 CPU / 3.75 GiB allocatable, свободно ~1.8 GiB]** →
  на `nuc3` размещён только Tempo (limit 512Mi) и мелкие DaemonSet'ы; при
  OOM/давлении — снизить limit/перенести Tempo на `nuc1`/`nuc2` (после удаления
  `lens-metrics` там есть запас) или уменьшить retention. Проверка
  фактического потребления — в README «Проверка».
- **[Тонкий пул: расчёт 16Gi `nuc1` + 11Gi `nuc2` + 10Gi `nuc3` = 37Gi новых
  PVC + существующие LV + `spare-gb: 10GiB`]** → фактические размеры замерены
  18.12.2026 (`nuc1` 43.3Gi — свободно ~29Gi, `nuc2` 50.5Gi — свободно ~16.5Gi
  до удаления `lens-metrics` и ~36Gi после, `nuc3` 386.6Gi — свободно ~352Gi);
  задача 1.3 проверяет пороги перед установкой, при нехватке — `lvextend` пула
  или уменьшение PVC/retention; `spare-gb: 10GiB` остаётся резервом.
- **[Prometheus remote-write receiver без аутентификации внутри кластера]** →
  сервис только ClusterIP, доверенная сеть кластера; прикладные namespace уже
  ограничены RBAC, сетевые политики — отдельный change.
- **[Retention не удаляет данные (compactor/retention не работает) → рост PVC
  и заполнение пула]** → проверка retention-конфигурации и фактического размера
  томов в README; алерт на заполнение PVC — в следующих changes.
- **[Ручной TLS `homelab-ca` (365 дней) и ручные Secret'ы]** → тот же порядок,
  что у Keycloak: скрипт перевыпуска, ключи вне git; продление — по runbook.
- **[OTel Collector/Operator добавляет образы и сложность в закрытый контур]** →
  минимальный набор образов из `helm template`, отключение необязательных
  компонентов, пины дайджестами в `images.list`; проверка установки без
  интернета — в задаче 2.x/7.x.
- **[Версии чартов не проверены при планировании (нет интернета)]** → шаг 1.1
  фиксирует версии командами `helm search`/`helm template`; без пина установка
  не начинается, выдуманных версий нет.

## Migration Plan

Порядок применения:

1. Удалить дублирующий `lens-metrics` (`kubectl delete namespace lens-metrics`)
   и отключить resource stack в Lens; убедиться, что LV 20Gi на `nuc2` исчез и
   namespace не пересоздаётся.
2. Проверить свободное место thin-pool на `nuc1`/`nuc2`/`nuc3` (пороги: ≥26/21/20
   GiB свободно с учётом `spare-gb`; на `nuc3` ≥1.5 GiB свободной RAM).
3. Зафиксировать пины (задача 1.1), добавить чарты в офлайн-сборки, образы — в
   `images/common/images.list` и приватный registry.
4. Создать namespace `monitoring` (с меткой `priority.homelab.io/allow-high-priority=true`),
   руками Secret'ы `grafana-admin` и `grafana-tls`.
5. Установить `kube-prometheus-stack` (`helm upgrade --install ... --version ...
   -n monitoring`), дождаться готовности Prometheus/Alertmanager/Grafana/CRD.
   Применить Gateway/HTTPRoute Grafana и `mikrotik/dns-static-grafana.rsc`
   (A-запись `.212`), проверить вход из LAN.
6. Установить Loki и Tempo (values с PVC/retention), затем
   `opentelemetry-operator` и CR `otel-agent`/`otel-gateway`; дождаться
   готовности подов, проверить приём логов/трейсов/метрик.
7. Включить ServiceMonitor для `metrics-server` (`k8s/metrics-server/values.yaml`
   + `helm upgrade --install`) и проверить метрики в Prometheus.
8. Пройти сценарии спеки/README (метрики, логи, трейсы, Grafana, Alertmanager,
   секреты, пины/офлайн), обновить `docs/plan.md`, `docs/versions.md`,
   закрыть `tasks.md`.

Откат (обратный порядок):

1. Удалить тестовые `PrometheusRule`/job'ы; применить обратно
   `k8s/metrics-server/values.yaml` без ServiceMonitor (`helm upgrade --install`).
2. Удалить CR `otel-agent`/`otel-gateway` и релиз `opentelemetry-operator`
   (`helm -n monitoring uninstall`), затем релизы `tempo`, `loki`,
   `kube-prometheus-stack`.
3. Удалить Gateway/HTTPRoute `grafana-gateway` (LB-IP `.212` вернётся в пул) и
   A-запись на MikroTik; Secret'ы `grafana-admin`, `grafana-tls` удалить вручную.
4. **Остаётся после отката:** PVC/PV/LV данных мониторинга (reclaimPolicy
   `Retain`) — удаляются вручную (`kubectl -n monitoring delete pvc ...`,
   `kubectl delete pv ...`, затем `sudo lvremove` на ноде) с потерей истории;
   CRD prometheus-operator/OTel остаются, пока не удалены вручную (удаление CRD
   удаляет все CR и правила — только осознанно); namespace `monitoring` и
   метка `allow-high-priority` остаются до ручной очистки.
5. Удалённый `lens-metrics` откатом не восстанавливается (при необходимости
   пересоздаётся resource stack'ом Lens); WAN, IP-план (кроме освободившегося
   `.212`), DNS остальных сервисов и существующие компоненты не затрагиваются.

## Проверка принципов проекта

| Гейт / принцип | Как соблюдается |
| --- | --- |
| Spec-First | Change с proposal/spec/design/tasks до реализации; код — только на шаге apply |
| Воспроизводимость и пины | Версии чартов — `--version` после `helm search` (шаг 1.1), образы — дайджесты в `images.list`, пины в `docs/versions.md` |
| Идемпотентность и обратимость | `helm upgrade --install`, `kubectl apply`, create-if-missing в `.rsc`; порядок применения и откат выше |
| Проверяемость | Каждый Scenario спеки — команда + ожидаемый вывод; README с «Ожидаемо: …» |
| Документация на русском, без секретов | README `k8s/monitoring/` по шаблону `.clinerules/IaC.md`; Secret'ы создаются вручную, в git — только команды/placeholder'ы |
| IP-план | LB-IP `192.168.88.212` из пула `.200–240`, DNS `grafana.homelab.lan` только в LAN; новых подсетей нет |
| Топология | etcd/ноды не трогаются, простоев двух нод нет; распределение PVC по нодам снижает blast radius; `nuc3` не перегружается по RAM (только Tempo из stateful) |
| Хранилище | TopoLVM без репликации: риск потери ноды и объём thin-pool зафиксированы по фактическим замерам, PVC только `topolvm-thin-retain`; `lens-metrics` удаляется по согласованию |
| Закрытый контур | Чарты в офлайн-набор, образы в `images.list`/приватный registry; проверка отсутствия `latest` |

**Учёт сложности.** Один change добавляет пять компонентов — это осознанное
усложнение ради единого контура метрик/логов/трейсов (требование оператора);
альтернатива «только kube-prometheus-stack» не закрывает логи и трейсы, а
разбиение на отдельные change'ы потребовало бы временно ставить и затем менять
общий namespace/сеть/поставку. Сложность компенсирована single-binary
режимами, отключением необязательных компонентов и ограничением HA (Non-Goals).

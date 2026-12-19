# Design

## Context

Мотивация — `proposal.md` (Why), контракт поведения —
`specs/observability/alerting-resilience/spec.md` и дельта
`specs/observability/centralized-telemetry/spec.md`. Текущее состояние
(проверено `kubectl` 19.12.2026):

- `kube-prometheus-stack` 96.8.1, namespace `monitoring`: Prometheus
  `v3.17.0-distroless` — `replicas: 1`, `nodeSelector: nuc1`, PVC 15Gi
  `topolvm-thin-retain` на `nuc1`; Alertmanager `v0.35.1-distroless` —
  `replicas: 1`, `nodeSelector: nuc1`, PVC 1Gi на `nuc1`; Grafana 13.4.0 — PVC
  1Gi на `nuc2`; node-exporter ×3, kube-state-metrics 2.21.0, prometheus-operator
  v0.96.0; правила `PrometheusRule` и `ServiceMonitor` (все с меткой
  `release: monitoring`, `ServiceMonitor` metrics-server — в `kube-system`).
- `otel-gateway` (`OpenTelemetryCollector`, contrib 0.165.0) пишет метрики
  `prometheus_remote_write` в
  `http://monitoring-kube-prometheus-prometheus.monitoring.svc:9090/api/v1/write`;
  Grafana datasource Prometheus указывает на сервис Prometheus.
- Alertmanager: маршрут `Watchdog` → receiver `null`; `alerts` →
  `telegram_configs` через Cloudflare Worker `tg-relay`
  (`https://tg-relay.rupreht.ru`, `wrangler@4.176.0`,
  `compatibility_date = "2026-12-18"`).
- Кластер: 3 control-plane ноды (`nuc1` 12GiB RAM, `nuc2` 16GiB RAM / ~21GiB
  доступно в thin-pool, `nuc3` 4 CPU / ~3.9GiB, свободно ~1.5GiB RAM), etcd
  кворум 2/3, TopoLVM без репликации, Cilium с BGP/LB IPAM.
- `nuc2`: `loki` 10Gi + `grafana` 1Gi; `nuc3`: `tempo` 10Gi.
- Дефект `kube-vip` на `nuc3`: в `vip_interface` осталось `wlp0s20f3` при
  реальном интерфейсе `wlo1` — failover control-plane VIP на `nuc3` не работает
  (`k8s/kube-vip/README.md`, `docs/plan.md`).

## Goals / Non-Goals

**Goals:**
- Переживать потерю ровно одной ноды (`nuc1`, `nuc2` или `nuc3`) без потери
  сбора и хранения метрик, оценки правил и доставки алертов в Telegram.
- Заменить Prometheus на VictoriaMetrics Cluster (`VMCluster`/`VMAgent`/`VMAlert`)
  при сохранении контракта `ServiceMonitor`/`PrometheusRule`, Grafana,
  Alertmanager и Telegram-канала.
- Внешний (вне кластера и домашней сети) контроль молчания `Watchdog` с
  тревогой и восстановлением в чат дежурного Telegram.
- Сохранить закрытый контур, пины версий, отсутствие секретов в git,
  идемпотентность.
- Устранить дефект failover VIP на `nuc3`, чтобы потеря `nuc1` не ломала
  control-plane.

**Non-Goals:**
- Перенос истории TSDB Prometheus в VictoriaMetrics (retention 15 дней
  начинается заново).
- Замена Grafana/Alertmanager на компоненты VictoriaMetrics
  (`VMAlertmanager`, Grafana из `victoria-metrics-k8s-stack`).
- Репликация Loki/Tempo/Grafana и автоматическое пересоздание локальных томов
  TopoLVM.
- Одновременная потеря двух нод (etcd 2/3).
- Расследование причины одновременного ребута `nuc3` при выключении `nuc1`
  (наблюдение 02.12.2026) — отдельная задача эксплуатации.
- Внешний синтетический мониторинг приложений, дежурства/эскалации, MAX.

## Decisions

### 1. VictoriaMetrics вместо Prometheus, kube-prometheus-stack остаётся оболочкой

`prometheus.enabled: false` в `kube-prometheus-stack` убирает Prometheus
CR/StatefulSet/Service, но сохраняет Grafana, Alertmanager, prometheus-operator
с CRD (`ServiceMonitor`/`PodMonitor`/`PrometheusRule`/`AlertmanagerConfig`),
node-exporter, kube-state-metrics, штатные правила и дашборды (проверено по
шаблонам чарта 96.8.1: правила `rules-1.14/*`, ServiceMonitor'ы экспортёров и
дашборды не гейтятся `prometheus.enabled`).

Добавляется Helm-релиз `victoria-metrics-operator` (чарт 0.69.0, оператор
v0.76.0) в `monitoring` и собственные CR в `k8s/monitoring/victoriametrics.yaml`:

- `VMCluster` `metrics` — хранилище и кластер метрик;
- `VMAgent` `scraper` — сбор метрик;
- `VMAlert` `ruler` — оценка правил и отправка в Alertmanager;
- `ServiceMonitor` самоконтроля компонентов VictoriaMetrics с меткой
  `release: monitoring`.

VMOperator по умолчанию конвертирует существующие Prometheus-CRD в
VictoriaMetrics CR (источник: `docs/integrations/prometheus.md` оператора
v0.76.0): `ServiceMonitor` → `VMServiceScrape`, `PodMonitor` → `VMPodScrape`,
`PrometheusRule` → `VMRule`, `Probe` → `VMProbe`, `ScrapeConfig` →
`VMScrapeConfig`. В values оператора включается
`operator.enable_converter_ownership: true` (ownerReferences на
сконвертированных объектах — иначе удалённые `ServiceMonitor`/`PrometheusRule`
оставляли бы «сиротские» VM-объекты).

Альтернативы:
- `victoria-metrics-k8s-stack` целиком — дублирует Grafana/Alertmanager/
  экспортёры, требует `syncJob` для скачивания дашбордов/правил с GitHub
  (ломает закрытый контур), переписывает Gateway/доступ Grafana и канал
  алертов; отклонено как избыточное.
- `VMSingle` — по документации VictoriaMetrics не поддерживает HA (для HA
  рекомендуется `VMCluster`); отклонено, так как цель change —
  отказоустойчивость.

### 2. `VMCluster` `metrics`: 3× vmstorage, `replicationFactor: 2`, 2× vminsert/vmselect

- `replicationFactor: 2`, `retentionPeriod: 15d`.
- `vmstorage`: `replicaCount: 3`, `storageDataPath: /vm-data`,
  `storage.volumeClaimTemplate` 10Gi `topolvm-thin-retain`, anti-affinity
  required по `kubernetes.io/hostname` — по одному поду на каждой ноде
  (`vmstorage-metrics-0..2`). Две копии каждой серии на разных нодах: потеря
  одной ноды не теряет данные; `vminsert` перенаправляет новые записи на две
  живые ноды, `vmselect` читает с живых (возможен флаг `isPartial` в ответе,
  данные при `replicationFactor: 2` не теряются).
- `vminsert`: `replicaCount: 2`, anti-affinity required, `nodeAffinity` required
  `kubernetes.io/hostname In [nuc1, nuc2]` — не пускаем на `nuc3` (3.9GiB RAM);
  без PVC.
- `vmselect`: `replicaCount: 2`, anti-affinity required, `nodeAffinity` required
  `nuc1`/`nuc2`; `cacheMountPath` по умолчанию `/cache` без PVC → `emptyDir`
  (кэш запросов эфемерный, лишних PVC нет), без PVC.
- `resources`: vmstorage requests 100m/256Mi limits 500m/768Mi; vminsert
  requests 50m/96Mi limits 300m/256Mi; vmselect requests 100m/128Mi limits
  500m/512Mi. Дедупликация включается автоматически при `replicationFactor > 1`
  (документация оператора: `-replicationFactor=2` на `vminsert`/`vmselect`);
  для дублей от двух независимых реплик VMAgent явно задано
  `extraArgs.dedup.minScrapeInterval: 30s` на `vmstorage` и `vmselect`
  (дефолтные 1ms оператора репликацию схлопывают, но два VMAgent скрейпят
  цель в разные миллисекунды).
- Сервисы создаёт оператор: `vminsert-metrics:8480`, `vmselect-metrics:8481`,
  `vmstorage-metrics:8482` (headless). URL:
  - запись: `http://vminsert-metrics.monitoring.svc:8480/insert/0/prometheus/api/v1/write`;
  - чтение/PromQL: `http://vmselect-metrics.monitoring.svc:8481/select/0/prometheus`;
  - `vmstorage`/`vminsert`/`vmselect` общаются по cluster-native портам
    (8400/8401/8482) внутри pod-сети.
- `StatefulSet` создаются оператором с `OnDelete` update strategy — при
  обновлении версии поды перезапускаются по одному вручную/оператором с
  ожиданием готовности (зафиксировано в README).

Degraded-режим: при потере `nuc1`/`nuc2` поды stateless-компонентов на этой
ноде не переезжают на `nuc3` (nodeAffinity + required anti-affinity), остаётся
по одной живой реплике `vminsert`/`vmselect`/`vmagent`/`vmalert` на второй
ноде — доступность сохраняется, избыточность возвращается с нодой. Это
сознательный выбор в пользу RAM `nuc3`.

### 3. `VMAgent` `scraper`: 2 реплики, сбор по существующим `ServiceMonitor`

- `replicaCount: 2`, anti-affinity required по hostname, `nodeAffinity` required
  `nuc1`/`nuc2`; `scrapeInterval: 30s`; `externalLabelName` по умолчанию
  (`prometheus`, значение постоянно для обеих реплик — `monitoring/scraper`,
  метки серий идентичны, дедупликация в VM работает).
- Селекторы сохраняют контракт «метка `release: monitoring`», как было у
  Prometheus-чарта: `serviceScrapeSelector`, `podScrapeSelector`,
  `probeSelector`, `scrapeConfigSelector`, `nodeScrapeSelector`,
  `staticScrapeSelector` → `matchLabels: {release: monitoring}`, а
  соответствующие `*NamespaceSelector: {}` (все namespace — нужен
  `ServiceMonitor` metrics-server в `kube-system`). Все текущие объекты
  проверены — метка `release: monitoring` есть.
- `remoteWrite`: `url: http://vminsert-metrics.monitoring.svc:8480/insert/0/prometheus/api/v1/write`.
- Реплики скрейпят одни и те же цели (дублирующие сэмплы схлопываются
  дедупликацией VM, включённой при `replicationFactor > 1`); шардирование
  (`shardCount`) не нужно при ~107k серий.
- Буфер remote write — `emptyDir` (`statefulMode` не включаем, PVC не нужен):
  при рестарте пода теряется небольшой хвост неотправленных сэмплов, вторая
  реплика продолжает сбор.
- Самоконтроль: в `victoriametrics.yaml` добавляются `ServiceMonitor`'ы для
  сервисов `vmstorage`/`vmselect`/`vminsert`/`vmagent`/`vmalert` с меткой
  `release: monitoring` (у auto-созданных оператором `VMServiceScrape` метки
  `release=monitoring` нет, поэтому VMAgent с селектором по этой метке их не
  подхватит).

### 4. `VMAlert` `ruler`: 2 реплики, правила из `PrometheusRule`

- `replicaCount: 2`, anti-affinity required, `nodeAffinity` required
  `nuc1`/`nuc2`; `evaluationInterval: 30s` (соответствует прежним интервалам
  Prometheus).
- `datasource.url: http://vmselect-metrics.monitoring.svc:8481/select/0/prometheus`.
- `notifiers: [{url: http://monitoring-kube-prometheus-alertmanager.monitoring.svc:9093}]`
  — существующий Alertmanager; канал Telegram и его конфигурация не меняются.
- `ruleNamespaceSelector: {}`, `ruleSelector: matchLabels: {release: monitoring}`
  — выбирает сконвертированные `VMRule` (метки синхронизируются оператором;
  все текущие `PrometheusRule` имеют метку `release: monitoring`). Источник
  истины в репозитории — по-прежнему `PrometheusRule`; формат правил и README
  не меняются.
- `remoteWrite.url: http://vminsert-metrics.monitoring.svc:8480/insert/0/prometheus`
  и `remoteRead.url: http://vmselect-metrics.monitoring.svc:8481/select/0/prometheus`
  — сохранение состояния алертов (`ALERTS`/`ALERTS_FOR_STATE`) после рестарта.
- `resources`: requests 50m/128Mi limits 500m/256Mi.
- Дубли: обе реплики VMAlert отправляют одинаковые алерты в кластер
  Alertmanager (2 реплики), который дедуплицирует уведомления через gossip —
  в Telegram приходит одно сообщение (сценарий спеки).
- MetricsQL обратно совместим с PromQL (надмножество); штатные правила
  kube-prometheus-stack и дашборды Grafana остаются рабочими (проверка —
  сценарий загрузки правил и тестовый алерт; возможные краевые несовместимости
  фиксируются как риск).

### 5. Grafana и OTLP переключаются на VictoriaMetrics

- Grafana datasource (ConfigMap из `kube-prometheus-stack`):
  `grafana.sidecar.datasources.url: http://vmselect-metrics.monitoring.svc:8481/select/0/prometheus`,
  `defaultDatasourceScrapeInterval: 30s`; имя/uid/тип (`prometheus`) не
  меняются — штатные дашборды и health-check `status: OK` сохраняются.
- `otel-gateway` (`k8s/monitoring/otel-collectors.yaml`):
  `exporters.prometheus_remote_write.endpoint` →
  `http://vminsert-metrics.monitoring.svc.cluster.local:8480/insert/0/prometheus/api/v1/write`;
  пайплайны logs/traces не меняются.
- `prometheus.prometheusSpec` из values удаляется (вместе с `prometheus.enabled`).
  Старый PVC Prometheus 15Gi на `nuc1` остаётся до проверки миграции (страховка
  отката), затем удаляется вручную (`kubectl -n monitoring delete pvc ...`).

### 6. Alertmanager: 2 реплики в gossip-кластере, по PVC на реплику

Alertmanager HA не требует кворума: по `docs/high_availability.md` v0.35.1
gossip работает без голосования, `N` экземпляров переживают до `N-1` отказов.
Достаточно `replicas: 2` (Alertmanager остаётся из `kube-prometheus-stack`).

- `alertmanagerSpec.replicas: 2`, `nodeSelector` убрать; вместо него
  `affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution` по
  `kubernetes.io/hostname`; `podManagementPolicy: Parallel` (поле есть в CRD
  `alertmanagers.monitoring.coreos.com/v1`, оператор v0.96.0).
- `storage.volumeClaimTemplate` 1Gi остаётся: оператор создаёт PVC на реплику
  (существующий на `nuc1`, новый — на другой ноде).
- Оператор сам включает кластер при `replicas > 1` (`--cluster.listen-address=0.0.0.0:9094`,
  `--cluster.advertise-address`, `--cluster.peer` по headless-сервису
  `alertmanager-operated:9094`, TCP+UDP); поля `spec.cluster` в CRD v1 нет.
- `resources.requests` 50m/128Mi без изменений.

### 7. Маршрут `Watchdog` → heartbeat-webhook релея

В `alertmanager.config.route.routes` вместо маршрута в `null`:

```yaml
- receiver: heartbeat
  matchers:
    - alertname = "Watchdog"
  group_wait: 0s
  group_interval: 1m
  repeat_interval: 1m
```

и receiver:

```yaml
- name: heartbeat
  webhook_configs:
    - url: 'https://tg-relay.rupreht.ru/heartbeat'
      send_resolved: false
      max_alerts: 1
      http_config:
        enable_http2: false
        authorization:
          type: Bearer
          credentials_file: '/etc/alertmanager/secrets/alertmanager-telegram/relay-token'
```

`Watchdog` (`vector(1)`) активен постоянно; маршрут `heartbeat` задаёт
`group_wait: 0s`, `group_interval: 20s`, `repeat_interval: 25s` — heartbeat на
релей приходит примерно раз в минуту (steady-state замеры `lastSeen`: ~60 с),
порог молчания Worker — 5 минут. Секрет не попадает в git: токен читается из
смонтированного ключа `relay-token` Secret `monitoring/alertmanager-telegram`.
`enable_http2: false` обязателен по той же причине, что и для
telegram-интеграции. Receiver `null` удаляется.

Telegram-шаблон `alerts` ограничен: в `alertmanager.templateFiles.telegram.tmpl`
определён `telegram.bounded.message` (до 5 firing + 5 resolved, `summary`
обрезается `printf "%.180s"`, в заголовке общее число алертов). При
`parse_mode: HTML` Alertmanager v0.35.1 не усекает длинный текст, а заменяет
его fallback-сообщением «Alertmanager notification could not be sent: message
length exceeds Telegram limits» (проверено 19.12.2026 на 11 алертах группы
`kube-system`); ограниченный шаблон гарантирует длину < 4096 символов и
осмысленное содержание.

### 8. Dead-man switch в Cloudflare Worker `tg-relay` (Durable Object)

- Путь `GET|POST /heartbeat` с авторизацией `Authorization: Bearer <RELAY_SECRET>`
  (constant-time); без/с неверным токеном — `403`, состояние не меняется.
- Состояние (`lastSeen`, `alerted`) хранит один экземпляр Durable Object
  `Heartbeat` (binding `HEARTBEAT`, `idFromName("alertmanager")`), SQLite-бэкенд
  `new_sqlite_classes` (Workers Free; таймер — DO alarm, переживает
  вытеснение изолята).
- `POST /heartbeat`: `lastSeen=now`, alarm на `now + HEARTBEAT_TIMEOUT_MS`; если
  `alerted=true` — отправляет сообщение о восстановлении и сбрасывает `alerted`.
- `alarm()`: если `now - lastSeen >= HEARTBEAT_TIMEOUT_MS` и `!alerted` —
  отправляет тревогу в Telegram и ставит `alerted=true`; повторных тревог до
  восстановления нет.
- `GET /heartbeat`: `{lastSeen, stale, alerted}` (без секретов).
- `HEARTBEAT_TIMEOUT_MS = 5 * 60 * 1000` (5 минут; heartbeat раз в минуту;
  укладывается в порог ≤10 минут). Сообщения — прямым `fetch` в
  `api.telegram.org/bot<TG_BOT_TOKEN>/sendMessage` с `TG_CHAT_ID`.
- `wrangler.toml`: `[[durable_objects.bindings]]` (`HEARTBEAT`/`Heartbeat`) и
  `[[migrations]] tag = "v1"`, `new_sqlite_classes = ["Heartbeat"]`;
  `wrangler@4.176.0` и `compatibility_date = "2026-12-18"` не меняются, новых
  npm-зависимостей нет.
- Тесты в `tg-relay/worker.test.mjs` (`node --test`, моки `fetch` и хранилища
  DO): `403` без/с неверным токеном, POST обновляет `lastSeen` без сообщений,
  alarm шлёт одну тревогу, восстановление шлёт сообщение и сбрасывает
  `alerted`, GET отдаёт статус.

### 9. `kube-vip` на `nuc3`: исправление `vip_interface`

На `nuc3` в `/etc/kubernetes/manifests/kube-vip.yaml` заменить env
`vip_interface` с `wlp0s20f3` на `wlo1` (команда `sed` и проверка — в
`k8s/kube-vip/README.md`, «Сверка `vip_interface`»), затем
`sudo systemctl restart kubelet` (только на `nuc3`). После проверки обновить
`docs/plan.md` и раздел «Сверка/Failover» `k8s/kube-vip/README.md` (дефект
снят). Манифест в репозитории не меняется: имя интерфейса индивидуально для
ноды.

## Целевая среда

- 3 ноды `nuc1` `.11` / `nuc2` `.12` / `nuc3` `.13`, все control-plane,
  kubeadm v1.36.8, etcd-кворум 2/3, VIP `192.168.88.2` (kube-vip).
- Cilium 1.20.5 (BGP, LB IPAM, L2-анонсы), TopoLVM 0.43.0
  (`topolvm-thin-retain`, локальные LV, репликации нет).
- `monitoring`: `kube-prometheus-stack` 96.8.1 (Grafana 13.4.0, Alertmanager
  v0.35.1-distroless, node-exporter v1.13.1, kube-state-metrics v2.21.0,
  prometheus-operator v0.96.0, CRD `monitoring.coreos.com/v1`) + новый
  `victoria-metrics-operator` 0.69.0 (оператор v0.76.0, VictoriaMetrics
  v1.158.0) с `VMCluster`/`VMAgent`/`VMAlert`.
- Внешний контур: Cloudflare Worker `tg-relay` (`https://tg-relay.rupreht.ru`,
  зона `rupreht.ru`), egress из LAN/кластера на `api.telegram.org` закрыт.
- Ёмкость: `nuc1` 12GiB RAM, `nuc2` 16GiB RAM и ~21GiB доступно в thin-pool
  (с учётом `spare-gb: 10GiB`), `nuc3` 4 CPU / ~3.9GiB RAM, ~1.5GiB свободно.
- Новые PVC: `vmstorage` 10Gi ×3 (по одному на ноду), Alertmanager 1Gi (вторая
  реплика). Старый PVC Prometheus 15Gi на `nuc1` освобождается после проверки.

## Пины и поставка (закрытый контур)

- Версии `kube-prometheus-stack` 96.8.1 и его образов не меняются.
- Новый чарт: `victoria-metrics-operator` **0.69.0** (app **v0.76.0**),
  `kubeVersion >= 1.25.0-0` (совместим с кластером v1.36.x), источник —
  Helm-репозиторий VictoriaMetrics и GitHub release (проверено 19.12.2026);
  tgz уже включает зависимости `crds` и `victoria-metrics-common`. CRD
  VictoriaMetrics ставятся из чарта (`crds.enabled: true`, аннотация `keep`).
- Версия метрик фиксируется явно: `global.versions.metrics: "v1.158.0"` в
  values оператора (соответствует встроенному дефолту оператора v0.76.0,
  GitHub release VictoriaMetrics v1.158.0 от 07.12.2026; оператор v0.76.0 —
  27.11.2026). Образы для `images/common/images.list` (дайджесты фиксируются
  при реализации через registry API/`crane digest`, тег+digest):
  - `docker.io/victoriametrics/operator:v0.76.0`;
  - `docker.io/victoriametrics/operator:config-reloader-v0.76.0`;
  - `docker.io/victoriametrics/vmagent:v1.158.0`;
  - `docker.io/victoriametrics/vmalert:v1.158.0`;
  - `docker.io/victoriametrics/vmselect:v1.158.0-cluster`;
  - `docker.io/victoriametrics/vminsert:v1.158.0-cluster`;
  - `docker.io/victoriametrics/vmstorage:v1.158.0-cluster`.
- Офлайн-набор: `victoria-metrics-operator-0.69.0.tgz` добавляется в
  `images/onprem/build.sh` (`ASSETS/charts/`) и
  `images/cloud/scripts/05-assets.sh` (`CHARTS` + таблица), образы — в
  `images/common/images.list` и приватный registry `192.168.88.210:5000` при
  необходимости; пины и журнал проверок — в `docs/versions.md`.
- Worker: `wrangler@4.176.0`, `compatibility_date = "2026-12-18"`
  (`wrangler.toml`, `docs/versions.md`), код — plain JS без npm-зависимостей,
  Durable Object binding в `wrangler.toml`.

## Сетевые требования

- Новых DNS-записей, LB-IP, портов наружу и правил MikroTik нет.
- Внутрикластерные сервисы: `vminsert-metrics:8480`, `vmselect-metrics:8481`,
  `vmstorage-metrics:8482` (headless), cluster-native порты VictoriaMetrics
  (8400/8401/8482) — только pod-сеть Cilium; `vmagent-scraper:8429`,
  `vmalert-ruler:8080`; `monitoring-kube-prometheus-alertmanager:9093`.
- Alertmanager → `https://tg-relay.rupreht.ru` (443/TCP, существующий egress);
  Worker → `https://api.telegram.org` (вне кластера).
- Gossip Alertmanager между подами: `9094/TCP` и `9094/UDP` через headless
  `alertmanager-operated` в pod-сети.
- Control-plane VIP `192.168.88.2:6443` — без изменений, после исправления
  `vip_interface` на `nuc3` failover работает на `nuc2` и `nuc3`.

## Порядок применения и откат

Порядок (каждый шаг идемпотентен, две ноды одновременно не выключаются):

1. Проверить свободное место thin-pool на нодах (`sudo vgs --units g -o
   vg_name,vg_free nuc-vg; sudo lvs -o lv_name,lv_size,data_percent nuc-vg`):
   на `nuc2`/`nuc3` должно хватать на 10Gi `vmstorage` (+1Gi Alertmanager),
   на `nuc1` — с учётом существующих томов; при нехватке — уменьшить размер
   `vmstorage` (например 8Gi) до применения.
2. Исправить `vip_interface` на `nuc3` и перезапустить kubelet (п. 9).
3. Обновить `tg-relay` (код, тесты, `wrangler.toml`), выполнить
   `node --check worker.js`, `node --test worker.test.mjs`,
   `npx wrangler@4.176.0 deploy`; проверить `/heartbeat` с токеном и без.
4. Добавить чарт/образы в офлайн-набор и `images/common/images.list` (пины),
   скопировать образы в закрытый контур (registry/`/opt/offline`).
5. Установить оператор:
   `helm upgrade --install victoria-metrics-operator vm/victoria-metrics-operator
   --version 0.69.0 --namespace monitoring -f
   k8s/monitoring/victoria-metrics-operator-values.yaml`; применить
   `kubectl apply -f k8s/monitoring/victoriametrics.yaml` (`VMCluster`,
   `VMAgent`, `VMAlert`, `ServiceMonitor` самоконтроля). Дождаться готовности
   `VMCluster` (оператор создаёт `vmstorage-metrics-0..2`, `vmselect`,
   `vminsert`), убедиться, что конвертация `ServiceMonitor`/`PrometheusRule`
   создала `VMServiceScrape`/`VMRule`, а старый Prometheus ещё работает (сбор
   в VM идёт параллельно, OTel пока пишет в Prometheus).
6. Одним `helm upgrade` `kube-prometheus-stack` переключить контур: отключить
   Prometheus, перевести Grafana datasource на `vmselect`, включить
   Alertmanager `replicas: 2` + anti-affinity + маршрут `Watchdog` на
   heartbeat-webhook; применить `k8s/monitoring/otel-collectors.yaml`
   (remote_write в `vminsert`) и `kubectl rollout restart
   deploy/otel-gateway-collector` (или дождаться реконсиляции оператором).
7. Проверить сценарии спек: метрики кластера/OTLP/перезапуск `vmstorage`,
   правила и тестовый алерт, дедупликацию, heartbeat/`stale`, отказ ровно одной
   ноды (`nuc1`), восстановление.
8. После успешной проверки удалить старый PVC Prometheus 15Gi на `nuc1`
   (`kubectl -n monitoring get pvc | rg prometheus` → `kubectl -n monitoring
   delete pvc ...`) и обновить README/`docs/plan.md`/`docs/versions.md`.

Откат:

- До удаления старого PVC Prometheus: вернуть `kube-prometheus-stack` values
  (Prometheus `enabled: true` с прежним `prometheusSpec`, Grafana datasource и
  OTel gateway обратно на Prometheus-сервис, `Watchdog` → `null`), выполнить
  `helm upgrade` — Prometheus поднимается с прежними данными; затем удалить CR
  `VMAgent`/`VMAlert`/`VMCluster` и Helm-релиз `victoria-metrics-operator`
  (PVC `vmstorage` удалить вручную, CRD оставить или удалить осознанно).
- После удаления старого PVC откат к Prometheus возможен только с пустой
  историей метрик (свежий TSDB); данные VictoriaMetrics при откате удаляются.
- Worker: сначала вернуть маршрут `Watchdog` → `null`, затем
  `npx wrangler@4.176.0 rollback` (или деплой предыдущей версии); Durable
  Object `Heartbeat` и его состояние остаются в аккаунте Cloudflare.
- `kube-vip` на `nuc3` остаётся исправленным (`wlo1`); правки README/`docs`
  остаются как история решений.

## Risks / Trade-offs

- **История метрик не переносится** → 15 дней метрик Prometheus теряются при
  миграции; старый PVC остаётся до проверки, затем удаляется.
- **TopoLVM без репликации** → PVC `vmstorage` привязан к ноде; при потере
  одной ноды данные не теряются за счёт `replicationFactor: 2` (копия на другой
  ноде), но под `vmstorage` на упавшей ноде недоступен до её возврата; потеря
  двух нод выходит из области (частичные данные/потеря).
- **Ёмкость thin-pool** (3×10Gi vmstorage + 1Gi Alertmanager) → предварительная
  проверка `vgs`/`lvs` до применения; при нехватке — уменьшить PVC `vmstorage`
  до 8Gi; старый PVC Prometheus 15Gi освобождается после проверки.
- **Память `nuc3`** (~3.9GiB, ~1.5GiB свободно) → на `nuc3` только `vmstorage`
  (requests 256Mi/limits 768Mi); stateless-компоненты VictoriaMetrics и
  Alertmanager ограничены `nuc1`/`nuc2`; при давлении — снизить limits.
- **Degraded-режим после потери ноды** → вторая реплика stateless-компонента
  остаётся `Pending` до возврата ноды (nodeAffinity + anti-affinity), работает
  одна живая реплика; избыточность возвращается с нодой.
- **MetricsQL vs PromQL** → MetricsQL — надмножество PromQL; штатные правила и
  дашборды проверяются сценариями (загрузка правил, тестовый алерт, health
  Grafana); краевые несовместимости запросов исправляются отдельным change.
- **Конвертация CRD оператором** → `enable_converter_ownership: true`, чтобы
  удалённые `ServiceMonitor`/`PrometheusRule` не оставляли объектов; в
  `victoriametrics.yaml` добавлены `ServiceMonitor` самоконтроля (auto-объекты
  оператора без метки `release: monitoring`).
- **`OnDelete` у StatefulSet VictoriaMetrics** → при смене версии/конфига поды
  перезапускаются оператором (ждём `Running`/`Ready` конкретного пода, а не
  `kubectl rollout status`); документировано в README.
- **Дубликаты уведомлений при сетевой партиции Alertmanager** → gossip без
  кворума может кратковременно отправить уведомление с обеих реплик; для
  homelab приемлемо, после восстановления связи nflog синхронизируется.
- **Ложная тревога dead-man switch при плановом рестарте Alertmanager дольше
  5 минут** → штатный рестарт короче порога; при затяжном обслуживании
  оператор ожидает тревогу, восстановление придёт автоматически.
- **Длинная группа алертов > лимита Telegram (4096 символов)** → при
  `parse_mode: HTML` Alertmanager шлёт fallback-текст об ошибке; ограниченный
  шаблон `telegram.bounded.message` (до 5+5 алертов, summary ≤180 символов)
  укладывает сообщение в лимит (проверено на группе из 7 алертов).
- **Durable Object на Workers Free** → SQLite-бэкенд DO доступен на free-плане;
  если `wrangler deploy` вернёт ошибку тарифа/миграции, остановиться и
  зафиксировать (fallback — Cron Trigger + KV/healthchecks.io — отдельным
  решением).
- **Двойной сбор 2× VMAgent** (двойной scrape, дедупликация при записи/чтении)
  → ~107k серий, `nuc1`/`nuc2` 8 CPU и 12–16GiB RAM; проверить потребление
  после rollout.

## Проверка принципов проекта

| Гейт / принцип | Статус | Как обеспечено |
|---|---|---|
| Гейт proposal | ✓ | Why/What Changes/Capabilities/Impact + конкретная «Вне области» |
| Гейт specs | ✓ | `openspec validate alerting-fault-tolerance --strict` — валидно; сценарии с командами и ожидаемым выводом |
| Гейт design | ✓ | Целевая среда, пины и закрытый контур, сеть, порядок применения и откат, риски (etcd/TopoLVM/nuc3), этот раздел |
| Гейт tasks | ✓ | В `tasks.md`: файлы, команды проверки, трассировка `[US1]`–`[US4]`, фаза «Доводка» |
| Пины версий | ✓ | Чарт `victoria-metrics-operator` 0.69.0 (v0.76.0), VictoriaMetrics v1.158.0, 7 образов с дайджестами; существующие пины не меняются; `wrangler@4.176.0` |
| Закрытый контур | ✓ | Чарт и образы добавляются в офлайн-набор и `images.list`; Worker деплоится из репозитория как сейчас |
| Секреты вне git | ✓ | Используется существующий Secret `alertmanager-telegram` (`relay-token`) и секреты Worker; в git только пути/placeholder |
| Идемпотентность | ✓ | `helm upgrade --install`, `kubectl apply`, `wrangler deploy` (миграция DO применяется один раз) |
| Топология/etcd | ✓ | Тест отказа — только одна нода; `nuc3` не выводится вместе с другой |
| TopoLVM | ✓ | Риск локальных томов зафиксирован; `replicationFactor: 2` и реплики на разных нодах |
| Ёмкость `nuc3` | ✓ | На `nuc3` только `vmstorage`; stateless-компоненты на `nuc1`/`nuc2` |
| Definition of Done | ✓ | README компонентов, `docs/plan.md`, `docs/versions.md`, закрытые задачи, архив change — в `tasks.md` |

# Proposal

## Why

Контур алертов не переживает потерю `nuc1`: Prometheus и Alertmanager развёрнуты
по одной реплике и оба закреплены на `nuc1` с локальными томами TopoLVM. Если
`nuc1` выключается (или пропадает весь мониторинг/домашняя сеть/кластер),
правила алертов перестают оцениваться, уведомления не доставляются, и оператор
не получает сообщения о самом факте отказа — узнаёт о нём постфактум. Внешний
контур (Cloudflare) при этом жив, но о молчании Alertmanager никто не сообщает.

Дополнительно Prometheus как хранилище и оценщик правил заменяется на
VictoriaMetrics: кластерная версия даёт репликацию метрик и отказоустойчивость
из коробки при меньших ресурсах, сохраняя привычный контракт — `ServiceMonitor`,
`PrometheusRule` и дашборды Grafana остаются, а сбор и алертинг переводятся на
`VMAgent`/`VMAlert`/`VMCluster`.

## What Changes

- Замена Prometheus на VictoriaMetrics: `kube-prometheus-stack` остаётся
  источником Grafana, Alertmanager, CRD (`ServiceMonitor`/`PrometheusRule`),
  node-exporter и kube-state-metrics, но его Prometheus отключается; добавляются
  VictoriaMetrics Operator, `VMCluster` (3× vmstorage с `replicationFactor: 2`,
  2× vmselect, 2× vminsert), `VMAgent` (2 реплики, сбор по `ServiceMonitor`) и
  `VMAlert` (2 реплики, правила из `PrometheusRule` через конвертацию в
  `VMRule`, отправка в Alertmanager).
- Перевод Grafana datasource и приёма OTLP-метрик (`otel-gateway` →
  `remote_write`) на VictoriaMetrics; retention метрик — 15 дней; история
  старого Prometheus не переносится.
- Alertmanager: 2 реплики на разных нодах с независимыми томами и gossip-кластером
  (однократная доставка дублей от реплик VMAlert) — доставка сохраняется при
  потере одной ноды.
- Внешний dead-man switch на стороне Cloudflare-релея: `Watchdog` от Alertmanager
  периодически подтверждает живость контура через релей; при молчании дольше
  порога релей сам отправляет в Telegram тревогу, а при возобновлении —
  сообщение о восстановлении. Работает независимо от кластера и домашней сети.
- Маршрут `Watchdog` больше не `null`: он подтверждает живость на релее и
  по-прежнему не создаёт сообщений-алертов в чате.
- Устранение известного дефекта `kube-vip` на `nuc3` (неверный `vip_interface`,
  из-за которого failover control-plane VIP на `nuc3` не работает) как
  предусловие переживания потери `nuc1`.
- Поставка новых компонентов в закрытый контур: чарт
  `victoria-metrics-operator` и образы VictoriaMetrics с дайджестами в
  офлайн-наборе; обновление README, диагностики, `docs/plan.md`,
  `docs/versions.md`.

## Capabilities

### New Capabilities

- `observability/alerting-resilience`: отказоустойчивость контура алертов —
  работа сбора метрик, оценки правил и доставки при потере одной ноды и внешний
  контроль «молчания» мониторинга (dead-man switch).

### Modified Capabilities

- `observability/centralized-telemetry`: хранение метрик и оценка правил
  переносятся с Prometheus на VictoriaMetrics Cluster/VMAlert; Grafana и OTLP
  работают через VictoriaMetrics; `Watchdog` вместо `null`-receiver
  подтверждает живость через релей; офлайн-набор дополняется чартом и образами
  VictoriaMetrics.

## Impact

- `k8s/monitoring/victoria-metrics-operator-values.yaml` (новый values чарта
  оператора), `k8s/monitoring/victoriametrics.yaml` (новый: `VMCluster`,
  `VMAgent`, `VMAlert`, `ServiceMonitor` самоконтроля).
- `k8s/monitoring/kube-prometheus-stack-values.yaml` — отключение Prometheus,
  datasource Grafana на vmselect, Alertmanager HA и маршрут `Watchdog`.
- `k8s/monitoring/otel-collectors.yaml` — `remote_write` в `vminsert`.
- `k8s/monitoring/alert-delivery/tg-relay/` — heartbeat-эндпоинт, хранение
  отметки времени и таймер молчания в Cloudflare, тесты, конфиг Worker; README
  релея.
- `images/common/images.list`, `images/onprem/build.sh`,
  `images/cloud/scripts/05-assets.sh` — пины образов и чарт
  `victoria-metrics-operator` в офлайн-наборе.
- `k8s/monitoring/README.md`, `k8s/kube-vip/README.md`, `docs/plan.md`,
  `docs/versions.md`.
- Внешние эффекты: Helm-релиз `victoria-metrics-operator` в `monitoring` (CRD
  VictoriaMetrics Operator); новые PVC — 3×10Gi vmstorage и 1Gi Alertmanager;
  изменения в Cloudflare Worker `tg-relay` (тот же домен, без новых DNS/LB/портов;
  SQLite Durable Object); дополнительные сообщения в чате дежурного Telegram
  (тревога/восстановление heartbeat). Правила, дашборды и канал доставки в
  Telegram сохраняют прежний контракт.

## Вне области

- Перенос истории метрик Prometheus (TSDB) в VictoriaMetrics: retention 15 дней
  начинается заново, старый PVC Prometheus удаляется после проверки.
- Замена Grafana и Alertmanager на компоненты VictoriaMetrics
  (`VMAlertmanager`, Grafana из `victoria-metrics-k8s-stack`) — остаются из
  `kube-prometheus-stack`.
- Репликация Loki, Tempo, Grafana и репликация данных Grafana/логов/трейсов.
- Одновременная потеря двух и более нод (кворум etcd 2/3); сценарий — потеря
  ровно одной ноды.
- Расследование и устранение причины одновременного ребута `nuc3` при
  выключении `nuc1` (наблюдение 02.12.2026) — отдельная задача эксплуатации.
- Автоматическое пересоздание локальных томов TopoLVM на другой ноде.
- Внешний синтетический мониторинг приложений, дежурства/эскалации помимо
  Telegram-чата, доставка в MAX, изменение формата существующих сообщений.

# Proposal: снижение частоты опросов мониторинга и запас CPU

## Why

После разбора алертов 27.12.2026 (UTC) в контуре наблюдаемости одновременно
наблюдаются две проблемы нагрузки:

- `vmalert-ruler` (2 реплики) периодически получает от `vmselect` HTTP `429`:
  `couldn't start executing the request in 10.000 seconds, since
  -search.maxConcurrentRequests=2 concurrent requests are executed`.
  Всплески ошибок: 26.12 ~2548, 27.12 09:00 ~190, 14:00 ~1040 на реплику,
  21:18 и 22:05; тяжёлые запросы правил идут по 5–16 с. Правила в эти окна не
  оцениваются — алерты пропускаются и флапают, что усиливает шум уведомлений.
- `CPUThrottlingHigh` (`severity=info`) по сайдкару `textfile-collector` в
  `node-exporter` на всех трёх нодах: 66–86% периодов CFS throttled при
  `limits.cpu: 100m`; скрипт опрашивает procfs/sysfs каждые 30 с.

При этом интервалы сбора и оценки (30 с) заданы для 2 реплик VMAgent и 2 реплик
VMAlert, а у `vmselect` лимит `500m` (1 CPU → `GOMAXPROCS=1`, дефолтный
`-search.maxConcurrentRequests=2`). Снижение частоты опросов и добавление
запаса CPU уменьшат нагрузку на `vmselect` и уберут throttling сайдкара.

## What Changes

- Снизить частоту опросов/оценки с 30 с до 60 с: сбор метрик VMAgent, оценка
  правил VMAlert, окно дедупликации `vmstorage`/`vmselect`, интервал datasource
  Grafana, цикл скрипта textfile-коллектора node-exporter.
- Добавить запас CPU лимитов компонентам мониторинга: `vmselect`
  (`500m → 2000m`, requests `100m → 200m`), `vmalert` (`500m → 1000m`, requests
  `50m → 100m`), сайдкар `textfile-collector` (`100m → 1000m`, requests `10m`
  без изменений).
- Обновить документацию компонента (`k8s/monitoring/README.md`), `docs/plan.md`
  и `docs/versions.md` (факты замеров и проверок).

## Capabilities

### New Capabilities

<!-- нет -->

### Modified Capabilities

- `observability/centralized-telemetry`: требования к интервалам сбора/оценки
  метрик (60 с) и к CPU-лимитам `vmselect`/`vmalert`/`textfile-collector`,
  исключающим очередь запросов `429` и постоянный CPU-throttling.

## Impact

- Затрагиваемые пути репозитория:
  `k8s/monitoring/victoriametrics.yaml`,
  `k8s/monitoring/kube-prometheus-stack-values.yaml`,
  `k8s/monitoring/node-textfile-collector.yaml`,
  `k8s/monitoring/README.md`, `docs/plan.md`, `docs/versions.md`,
  `openspec/changes/fix-monitoring-load-and-cpu-limits/`.
- Внешние эффекты: `kubectl apply` CR VictoriaMetrics и ConfigMap
  textfile-коллектора, `helm upgrade` релиза `monitoring` (лимит сайдкара и
  интервал datasource Grafana) — перекат подов мониторинга на `nuc1`/`nuc2`;
  разрешение метрик становится 60 с, обнаружение алертов — на ~30 с медленнее.
  DNS, LB-IP, порты, секреты и PVC не меняются.
- Доступ не затрагивается.

## Вне области

- Интервал heartbeat `Watchdog` (`group_interval: 20s`,
  `repeat_interval: 25s`) и таймауты внешнего релея `tg-relay.rupreht.ru`
  (причина `AlertmanagerFailedToSendAlerts`) — отдельная задача доставки
  уведомлений; порог dead-man switch и контракт heartbeat не меняются.
- Индивидуальные `ServiceMonitor.interval`, заданные явно (30s у argocd/
  raspisatr-api/cilium/hubble/otel/smartctl, 10s у kubelet cAdvisor),
  сохраняются: меняется глобальный `scrapeInterval` VMAgent и интервал оценки
  правил.
- CPU-лимиты контейнеров мониторинга без throttling и без лимитов сейчас
  (`alertmanager`, `grafana`, `loki`, `tempo`, `otel-*`, операторы,
  `node-exporter`, `kube-state-metrics`) — не добавляются в этот change.
- Уменьшение числа реплик VMAgent/VMAlert/Alertmanager — запрещено
  требованием отказоустойчивости (потеря одной ноды).
- Порог `CPUThrottlingHigh` (25%) и его `severity: info` — штатное правило,
  не правится.

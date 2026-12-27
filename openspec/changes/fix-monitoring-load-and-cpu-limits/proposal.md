# Proposal: запас CPU компонентам мониторинга при штатных интервалах 30s

## Why

После разбора алертов 27.12.2026 (UTC) в контуре наблюдаемости выявлены две
проблемы нагрузки:

- `vmalert-ruler` (2 реплики) периодически получал от `vmselect` HTTP `429`:
  `couldn't start executing the request in 10.000 seconds, since
  -search.maxConcurrentRequests=2 concurrent requests are executed`.
  Всплески ошибок: 26.12 ~2548, 27.12 09:00 ~190, 14:00 ~1040 на реплику,
  21:18 и 22:05; тяжёлые запросы правил идут по 5–16 с. Правила в эти окна не
  оцениваются — алерты пропускаются и флапают.
- `CPUThrottlingHigh` (`severity=info`) по сайдкару `textfile-collector` в
  `node-exporter` на всех трёх нодах: 66–86% периодов CFS throttled при
  `limits.cpu: 100m`.

Причина `429` — `vmselect` с `limits.cpu: 500m`: `cgroup.AvailableCPUs()=1` →
`GOMAXPROCS=1` и дефолтный `-search.maxConcurrentRequests=2`. Снижение частоты
опросов до 60 с было опробовано, но по решению оператора интервалы возвращены
на штатные 30 с (детализация метрик и скорость обнаружения алертов важны);
нагрузку компенсируем запасом CPU и конкурентности `vmselect`/`vmalert`.

## What Changes

- Поднять CPU-лимиты компонентам мониторинга при сохранении штатных
  интервалов 30 с:
  - `vmselect`: `requests.cpu 100m → 200m`, `limits.cpu 500m → 2000m`
    (2 CPU → `GOMAXPROCS=2`, дефолтный `-search.maxConcurrentRequests=4`);
  - `VMAlert ruler`: `requests.cpu 50m → 100m`, `limits.cpu 500m → 1000m`;
  - сайдкар `textfile-collector`: `limits.cpu 100m → 1000m` (requests `10m`
    без изменений).
- Обновить документацию компонента (`k8s/monitoring/README.md`), `docs/plan.md`
  и `docs/versions.md` (факты замеров и проверок).

Интервалы `scrapeInterval`, `evaluationInterval`, `dedup.minScrapeInterval`,
Grafana datasource и цикл `textfile-collector` остаются 30 с (как в `main`).

## Capabilities

### New Capabilities

<!-- нет -->

### Modified Capabilities

- `observability/centralized-telemetry`: требования к CPU-лимитам
  `vmselect`/`vmalert`/`textfile-collector`, исключающим очередь запросов
  `429` и постоянный CPU-throttling при штатных интервалах 30 с.

## Impact

- Затрагиваемые пути репозитория:
  `k8s/monitoring/victoriametrics.yaml`,
  `k8s/monitoring/kube-prometheus-stack-values.yaml`,
  `k8s/monitoring/README.md`, `docs/plan.md`, `docs/versions.md`,
  `openspec/changes/fix-monitoring-load-and-cpu-limits/`.
- Внешние эффекты: `kubectl apply` CR VictoriaMetrics (оператор перекатывает
  `vmselect`/`vmalert` по одному поду), `helm upgrade` релиза `monitoring`
  (CPU-лимит сайдкара `textfile-collector` → перекат DaemonSet
  `node-exporter`). DNS, LB-IP, порты, секреты, PVC и интервалы опросов не
  меняются.
- Доступ не затрагивается.

## Вне области

- Снижение частоты опросов/оценки 30s → 60s: опробовано 27.12.2026 и
  откатано по решению оператора; штатные 30 с сохраняются, наблюдаем за
  кластером с увеличенными CPU-лимитами.
- Явный флаг `-search.maxConcurrentRequests` у `vmselect`: не задаётся, лимит
  растёт автоматически с CPU-квотой (`2 * GOMAXPROCS` = 4); при возврате
  `429` — отдельное решение по результатам наблюдения.
- Индивидуальные `ServiceMonitor.interval` (30s/10s) не меняются.
- Интервал heartbeat `Watchdog` (`group_interval: 20s`,
  `repeat_interval: 25s`) и таймауты внешнего релея `tg-relay.rupreht.ru`
  (причина `AlertmanagerFailedToSendAlerts`) — отдельная задача доставки
  уведомлений.
- CPU-лимиты контейнеров мониторинга без throttling и без лимитов сейчас
  (`alertmanager`, `grafana`, `loki`, `tempo`, `otel-*`, операторы,
  `node-exporter`, `kube-state-metrics`) — не добавляются в этот change.
- Уменьшение числа реплик VMAgent/VMAlert/Alertmanager — запрещено
  требованием отказоустойчивости (потеря одной ноды).
- Порог `CPUThrottlingHigh` (25%) и его `severity: info` — штатное правило,
  не правится.

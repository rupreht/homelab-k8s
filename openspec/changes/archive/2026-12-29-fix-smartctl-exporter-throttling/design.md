# Design

## Context

См. `proposal.md`. Факты на 25.12.2026 19:30 UTC (живой кластер, VMSelect
через `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481`):

- `CPUThrottlingHigh` (`severity=info`, подавлен `InfoInhibitor`) по всем трём
  подам `smartctl-exporter` (`monitoring`): `l52ls`/`nuc1` — 61.02%,
  `zh7nr`/`nuc2` — 64.29%, `74zd6`/`nuc3` — 73.81% периодов CFS throttled;
  алерты активны с 24.12.2026 23:38 UTC (`nuc3` — с 25.12.2026 17:41 UTC);
- абсолютные счётчики (5m): throttled-периодов 0.108–0.213 /с при общем числе
  периодов 0.185–0.288 /с — то есть cgroup активна доли секунды в минуту;
- потребление CPU: `rate(container_cpu_usage_seconds_total[5m])` = 3–6m
  (максимум за 2 ч по `rate[1m]` ≈ 10m), память 15–29Mi;
- `k8s/hw-monitoring/smartctl-exporter.yaml`: `requests.cpu: 50m`,
  `limits.cpu: 200m`, `requests.memory: 64Mi`, `limits.memory: 128Mi`,
  args `--web.listen-address=:9633`, `--smartctl.interval=60s`,
  `--smartctl.scan`; лог экспортёра — рескан устройств раз в 10 мин, опрос
  `smartctl` раз в 60 с;
- прецедент: `fix-valkey-exporter-throttling-and-alert-pod` (24.12.2026) —
  лимит 100m → 1000m у экспортёра Valkey снял `CPUThrottlingHigh`
  (90.85% → 13.5%).

## Goals / Non-Goals

**Goals:**
- Убрать постоянный CPU-throttling `smartctl-exporter` на всех трёх нодах.
- Зафиксировать в README команду проверки throttling и ожидаемый вывод.

**Non-Goals:**
- Правило `CPUThrottlingHigh`, интервал `--smartctl.interval`, память
  контейнера, образ/пины (см. «Вне области» proposal).

## Decisions

### 1. CPU-лимит `smartctl-exporter`: 200m → 1000m, requests 50m без изменений

`k8s/hw-monitoring/smartctl-exporter.yaml`, `resources` контейнера:
`limits.cpu: 200m → 1000m`; `requests.cpu` остаётся `50m` (среднее
потребление 3–6m, запас requests ×10), memory без изменений (64Mi/128Mi).

Обоснование: всплеск — один однопоточный `smartctl` по диску ноды
(~0.2–0.3 CPU·с раз в 60 с). При квоте 200m (20 мс/100 мс) всплеск
растягивается и почти все активные периоды CFS помечаются throttled
(60–74%); при 1000m (100 мс/100 мс) однопоточный всплеск укладывается в
квоту без throttling — тот же вывод, что и в
`fix-valkey-exporter-throttling-and-alert-pod` (там 100m → 1000m). Лимит —
потолок всплеска, `requests` скромные, поэтому ёмкость `nuc3` (4 CPU) не
страдает: даже при одновременном всплеске на всех нодах это ≤ 1 CPU на
ноду на доли секунды.

Альтернативы:
- «Поднять до 500m» — всплеск однопоточный, при 50 мс/100 мс периоды
  throttling остаются (промежуточный замер в прошлом change на 300m дал
  ~50%); отклонено.
- «Увеличить `--smartctl.interval` до 300s» — снижает частоту всплесков, но
  не убирает throttling в момент опроса и ухудшает свежесть метрик
  температуры дисков (алерты `for: 2m`); отклонено.
- «Снять лимит» — противоречит требованиям restricted/квот, отклонено.

### 2. Применение и откат

Порядок применения:
1. `kubectl apply -f k8s/hw-monitoring/smartctl-exporter.yaml` (идемпотентно;
   перекат DaemonSet `maxUnavailable: 1` — по одному поду).
2. Через 10–15 минут — замер throttling и `ALERTS{alertname="CPUThrottlingHigh"}`.

Откат: `git revert` правки лимита + `kubectl apply -f
k8s/hw-monitoring/smartctl-exporter.yaml` (возврат к `limits.cpu: 200m`).
Остаётся: метрики в VictoriaMetrics (исчезают по retention 15d), ничего
материального (PVC/Secret) не создаётся.

### 3. Целевая среда, пины и поставка (закрытый контур)

Кластер homelab: 3× Intel NUC (`nuc1`/`nuc2`/`nuc3`), kubeadm v1.36.8,
namespace `monitoring`. Новых образов/чартов/версий нет — меняется только
поле `resources.limits.cpu` существующего DaemonSet; образ
`prometheuscommunity/smartctl-exporter:v0.15.0` остаётся запечённым в
приватном registry `192.168.88.210:5000` (закрытый контур не затрагивается).

### 4. Сетевые требования

Не меняются: порт `9633`, Service/ServiceMonitor `smartctl-exporter`,
скрейп VMAgent `scraper` (30s) как раньше. Новых DNS-имён, LB-IP, портов и
правил сети нет.

## Риски

- **Кворум etcd 2/3**: DaemonSet `smartctl-exporter` не затрагивает
  control-plane компоненты; перекат идёт по одному поду (`maxUnavailable: 1`)
  и не выводит ноды из строя. Риск минимальный.
- **TopoLVM без репликации**: не затрагивается (экспортер stateless, PVC нет).
- **Ёмкость nuc3** (4 CPU / ~3.9 GiB): `requests` не меняются (50m/64Mi),
  лимит — только потолок кратковременного всплеска ≤ 1 CPU на доли секунды
  раз в минуту; фактическое потребление 3–6m. Риск отсутствует.
- **Перекат подов**: на время переката одного пода метрики S.M.A.R.T. этой
  ноды недоступны ~10 с; правило `SmartctlExporterDown` (`for: 5m`) не
  срабатывает.

## Проверка принципов проекта

| Гейт (.clinerules/SDD.md) | Статус | Пояснение |
| --- | --- | --- |
| Закрытый контур | ✅ | новых образов/чартов нет; пины не меняются |
| Идемпотентность | ✅ | `kubectl apply -f k8s/hw-monitoring/smartctl-exporter.yaml` безопасен при повторе |
| Пины версий | ✅ | `prometheuscommunity/smartctl-exporter:v0.15.0` без изменений (источник — `docs/versions.md`) |
| Секретов в git нет | ✅ | секретов не добавляется |
| Критерий успеха — команда | ✅ | PromQL throttling < 25% и пустой `ALERTS{...alertstate="firing"}` (README `k8s/hw-monitoring/README.md`) |
| Порядок/откат | ✅ | раздел «Применение и откат» выше |
| Кворум etcd / TopoLVM / ёмкость | ✅ | риски описаны, не затрагиваются |

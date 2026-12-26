# Proposal

## Why

На всех трёх нодах горит `CPUThrottlingHigh` (`severity=info`) по подам
`smartctl-exporter` в `monitoring`:

- `smartctl-exporter-l52ls` (`nuc1`) — 61.0% периодов CFS throttled;
- `smartctl-exporter-zh7nr` (`nuc2`) — 64.3%;
- `smartctl-exporter-74zd6` (`nuc3`) — 73.8%;

замер 25.12.2026 19:30 UTC (VMSelect, `rate(...[5m])`) при среднем потреблении
всего 3–6m CPU. Причина — лимит `cpu: 200m` в
`k8s/hw-monitoring/smartctl-exporter.yaml`: раз в 60 с (`--smartctl.interval=60s`)
экспортёр запускает `smartctl` по диску ноды, одиночный однопоточный всплеск
(~0.2–0.3 CPU·с) упирается в квоту 20 мс на 100 мс период и растягивается по
стене, из-за чего почти все активные периоды CFS попадают в throttled. Данные
и алерты при этом доставляются, но сигнал шумный и постоянный на всех нодах;
тот же класс проблемы уже закрывали для `valkey-sidecar` и `vmstorage`
(change `fix-valkey-exporter-throttling-and-alert-pod`).

## What Changes

- `k8s/hw-monitoring/smartctl-exporter.yaml`: поднять CPU-лимит контейнера
  `smartctl-exporter` (`200m → 1000m`, requests остаются `50m`) — квота
  100 мс на 100 мс период не режет однопоточный всплеск `smartctl`;
- документация: `k8s/hw-monitoring/README.md` (ресурсы в таблице параметров,
  команда проверки throttling, запись в «Диагностике»), `docs/plan.md`
  (строка аппаратного мониторинга), `docs/versions.md` (журнал проверок);
- спецификация: требование к CPU-лимиту `smartctl-exporter`, исключающему
  постоянный throttling.

## Capabilities

### New Capabilities

- `observability/hardware-health-alerts`: требование к CPU-лимиту
  `smartctl-exporter`, при котором `CPUThrottlingHigh` по подам экспортёра не
  находится в состоянии `firing`. (Capability вводится активным change
  `monitor-nuc-hardware-metrics`; этот change добавляет в неё отдельное
  требование — при архивации оба дельта-файла сливаются в одну спеку.)

### Modified Capabilities

<!-- нет -->

## Impact

- затрагиваемые пути репозитория: `k8s/hw-monitoring/smartctl-exporter.yaml`,
  `k8s/hw-monitoring/README.md`, `docs/plan.md`, `docs/versions.md`.
- внешние эффекты: `kubectl apply -f k8s/hw-monitoring/smartctl-exporter.yaml`
  перекатывает DaemonSet (`maxUnavailable: 1`, по одному поду на ноду; поды
  stateless, метрики S.M.A.R.T. на время переката одного пода недоступны
  ~10 с); образ, чарты, порты, DNS, LB-IP не меняются; PVC/Secret не
  создаются.
- доступ: не затрагивается.

## Вне области

- Порог правила `CPUThrottlingHigh` (25%) и его `severity: info` — правило
  штатное (kubernetes-mixin), не правится.
- Интервал опроса `--smartctl.interval=60s` и `--smartctl.scan` — свежесть
  метрик S.M.A.R.T. сохраняется, меняются только ресурсы контейнера.
- Память (`requests 64Mi` / `limits 128Mi`) — потребление 15–29Mi, запас есть.
- Рестарт пода `smartctl-exporter-74zd6` на `nuc3` 25.12.2026 17:21 UTC
  (`exit 255`) и рестарты `node-exporter`/`otel-agent` на `nuc3` — отдельное
  событие (не throttling), в этот change не входит.

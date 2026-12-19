# Proposal

## Why

Чарт `grafana/tempo` 1.24.4 (Tempo 2.9.0) — последний релиз в
`grafana/helm-charts`: репозиторий помечен `deprecated: true`, новые версии
Tempo и патчи безопасности (включая исправления CVE в Tempo 3.1.2 от
10.12.2026) выходят только в `grafana-community/tempo`. Релиз `tempo` в
кластере остаётся на устаревшей ветке 2.9.0 без обновлений и без чарта в
актуальном репозитории, при этом пины репозитория (`docs/versions.md`,
офлайн-набор) указывают именно на замороженный `grafana/tempo` 1.24.4.

Нужно перевести Helm-релиз `tempo` на последнюю стабильную версию
(`grafana-community/tempo` 3.2.2 / Tempo 3.1.2), сохранив локальное хранилище
истории, retention 168h и закрытый контур поставки.

## What Changes

- Переход чарта Tempo с `grafana/tempo` 1.24.4 (app 2.9.0) на
  `grafana-community/tempo` 3.2.2 (app 3.1.2) — последняя стабильная версия
  (`grafana-community/helm-charts` релиз `tempo-3.2.2` от 11.12.2026, Tempo
  v3.1.2 stable от 10.12.2026).
- Миграция values под Tempo 3.x: удаление `tempo.memBallastSizeMbs` (флаг
  удалён в Tempo 3.0), явный retention 168h для `backend_worker` и
  `backend_scheduler` (в чартах 3.2.0+ ретеншен воркера задаётся отдельно от
  `tempo.retention`), без изменения PVC, путей хранения, ресурсов и
  `nodeSelector` (`nuc3`).
- Обновление пинов и поставки закрытого контура: образ
  `docker.io/grafana/tempo:3.1.2@sha256:...` в `images/common/images.list`,
  чарт `tempo-3.2.2.tgz` в `images/onprem/build.sh`,
  `images/cloud/build.sh` и `images/cloud/scripts/05-assets.sh`.
- Обновление `docs/versions.md`, `docs/plan.md`, `k8s/monitoring/README.md`
  (версии, команды установки из нового репозитория, откат).
- Применение обновления к живому кластеру (`helm upgrade tempo
  grafana-community/tempo --version 3.2.2 -n monitoring`) и проверка
  сохранности истории трейсов (старые блоки vParquet4 читаются Tempo 3.x).

## Capabilities

### New Capabilities

Новые capability не добавляются.

### Modified Capabilities

- `observability/centralized-telemetry`: Tempo разворачивается из стабильного
  чарта `grafana-community/tempo` 3.2.2 / Tempo 3.1.2 с локальным хранилищем и
  retention 168h; после обновления существующие трейсы доступны, а версии
  закреплены в пинах и офлайн-наборе.

## Impact

- `k8s/monitoring/tempo-values.yaml` — версия/репозиторий чарта в шапке,
  удаление `memBallastSizeMbs`, явный retention для worker/scheduler.
- `images/common/images.list` — образ Tempo 3.1.2 с дайджестом.
- `images/onprem/build.sh`, `images/cloud/build.sh`,
  `images/cloud/scripts/05-assets.sh` — URL и имя tgz чарта
  `grafana-community/tempo-3.2.2`.
- `docs/versions.md`, `docs/plan.md`, `k8s/monitoring/README.md` — пины,
  журнал проверок, команды установки и откат.
- Живой кластер: Helm-релиз `tempo` в namespace `monitoring` обновляется до
  чарта `tempo-3.2.2` / app `3.1.2`; PVC `storage-tempo-0` (10Gi на `nuc3`) и
  Service `tempo.monitoring.svc` (`:3200`, `:4317`) сохраняются; внешние
  DNS/LB/порты не меняются.

## Вне области

- Переход на distributed-режим Tempo, Kafka, S3/объектное хранилище и
  репликацию трейсов — остаётся single-binary с локальным PVC на `nuc3`.
- Включение `metrics-generator`, `tempo-query`, memcached или gateway.
- Конвертация старых блоков vParquet3 (в кластере только vParquet4) и
  переписывание существующей истории трейсов — Tempo 3.1 читает блоки 2.x.
- Обновление других релизов мониторинга (Loki, kube-prometheus-stack,
  OpenTelemetry Operator, VictoriaMetrics) и образа Grafana.
- Изменение retention (остаётся 168h) и ресурсных лимитов Tempo.
- Настройка внешнего доступа к Tempo из LAN/WAN.

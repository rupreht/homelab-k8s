# Design

## Context

Мотивация — `proposal.md` (Why), контракт поведения —
`specs/observability/centralized-telemetry/spec.md`. Текущее состояние (проверено
19.12.2026):

- Релиз `tempo` в namespace `monitoring`: чарт `grafana/tempo` 1.24.4, app 2.9.0
  (`helm -n monitoring list`), под `tempo-0` `Running` на `nuc3`, PVC 10Gi
  `topolvm-thin-retain` (`/var/tempo/traces`, vParquet4-блоки, ~148 KiB).
- `k8s/monitoring/tempo-values.yaml`: `fullnameOverride: tempo`, retention 168h,
  `memBallastSizeMbs: 0`, backend `local`, `metricsGenerator.enabled: false`,
  `tempoQuery.enabled: false`, `persistence` 10Gi, `nodeSelector` `nuc3`,
  `service.type: ClusterIP`, `serviceMonitor.enabled: false`.
- Репозиторий `grafana/helm-charts` помечен `deprecated: true`, последний релиз
  `tempo` там — 1.24.4. Актуальный дом чарта — `grafana-community/helm-charts`
  (релиз `tempo-3.2.2` от 11.12.2026, app 3.1.2). Ветка Tempo 3.x:
  `tempo-3.2.2` (3.1.2), `tempo-3.2.1` (3.1.1), `tempo-3.0.0` (3.0.3);
  последняя стабильная 2.x — `tempo-2.4.0` (2.10.8).
- Образ `docker.io/grafana/tempo:3.1.2` — `sha256:9864b014568ad47fb5e8aab0a7b177c93fd4c0de73d80b2d7375a17cf0b0a731`
  (`crane digest`, 19.12.2026).

## Goals / Non-Goals

**Goals:**
- Перевести Helm-релиз `tempo` на последнюю стабильную версию:
  `grafana-community/tempo` 3.2.2 / Tempo 3.1.2.
- Сохранить PVC, локальные данные трейсов, retention 168h, ресурсы и размещение
  на `nuc3`, закрытый контур поставки (чарт + образ с дайджестом).
- Обновить пины/документацию и зафиксировать проверки в `docs/versions.md`.

**Non-Goals:**
- Distributed-режим Tempo, Kafka, S3, репликация и HA трейсов.
- Включение `metrics-generator`, `tempo-query`, memcached, gateway.
- Изменение retention (168h) и лимитов ресурсов.
- Обновление Loki, kube-prometheus-stack, OTel Operator, VictoriaMetrics и
  Grafana.

## Decisions

### 1. Целевая версия: grafana-community/tempo 3.2.2 / Tempo 3.1.2

Последняя стабильная версия на 19.12.2026: Tempo v3.1.2 (stable, 10.12.2026)
и чарт `grafana-community/tempo` 3.2.2 (11.12.2026). Выбрана вместо ветки 2.x
(`2.4.0` / 2.10.8), потому что 3.1.2 — актуальный stable с исправлениями CVE
(Go 1.27.4, `golang.org/x/crypto` 0.59.0, `golang.org/x/net` 0.62.0 и др.), а
monolithic-миграция 2.x → 3.x штатная (без Kafka: `target: all` работает
in-process).

Источник пина: `helm search repo grafana-community/tempo --versions` → `3.2.2 /
3.1.2`; `curl -fsSL https://api.github.com/repos/grafana/tempo/releases/tags/v3.1.2`
→ stable; релиз чарта `tempo-3.2.2` (11.12.2026) на GitHub.

### 2. Совместимость values и миграция

Чарт 3.x ломает часть ключей (README чарта, «From Chart versions < 3.0.0»):

- `tempo.memBallastSizeMbs` удалён (в Tempo 3.0 нет флага
  `-mem-ballast-size-mbs`) — убираем из `tempo-values.yaml`.
- `compactor:` заменён на `backend_scheduler`/`backend_worker`;
  `tempo.retention: 168h` в чарте 3.2.x рендерится в оба
  (`backend_worker.compaction.block_retention: 168h` и
  `backend_scheduler.provider.compaction.compaction.block_retention: 168h`).
  Оставляем `tempo.retention: 168h` и проверяем рендер.
- `ingester` удалён, его заменяет `live_store` (WAL по умолчанию
  `/var/tempo/live-store/traces` — внутри существующего PVC `/var/tempo`).
- `metrics_generator`/`traces_storage`/`local_blocks` не используем
  (`metricsGenerator.enabled: false`), `tempoQuery.enabled: false`.
- Хранилище `storage.trace.backend: local` с путями `/var/tempo/traces` и
  `/var/tempo/wal` чарт 3.2.2 сохраняет; старые блоки 2.x (vParquet4) Tempo 3.1
  читает без конвертации (migration guide: monolithic — только обновить
  конфиг/бинарник; `vParquet3` в кластере нет).
- Старый WAL ingester (`/var/tempo/wal/*`) новый live-store не использует —
  остаётся на PVC как есть (не удаляем до проверки).

### 3. Пины и поставка (закрытый контур)

- Чарт: `grafana-community/tempo` **3.2.2** /
  `https://github.com/grafana-community/helm-charts/releases/download/tempo-3.2.2/tempo-3.2.2.tgz`
  (проверено `curl -I`: `200`, `content-length: 13889`). Файл в офлайн-наборе:
  `/opt/offline/charts/tempo-3.2.2.tgz`.
- Образ: `docker.io/grafana/tempo:3.1.2@sha256:9864b014568ad47fb5e8aab0a7b177c93fd4c0de73d80b2d7375a17cf0b0a731`
  (`crane digest docker.io/grafana/tempo:3.1.2`, 19.12.2026); добавляется в
  `images/common/images.list` вместо `tempo:2.9.0`.
- Обновляются `images/onprem/build.sh` (`CHART_TEMPO` и скачивание
  `tempo-3.2.2.tgz`), `images/cloud/build.sh` (`fetch_chart`),
  `images/cloud/scripts/05-assets.sh` (`CHARTS` и таблица README), `docs/versions.md`
  (строка пина + журнал проверок 19.12.2026), `docs/plan.md`,
  `k8s/monitoring/README.md` и шапка `k8s/monitoring/tempo-values.yaml`
  (`helm repo add grafana-community
  https://grafana-community.github.io/helm-charts`).

### 4. Сетевые требования

Не меняются: Service `tempo` (`ClusterIP`) — `:3200` query API, `:4317` OTLP
gRPC от `otel-gateway`, наружу (LAN/WAN) не публикуется; новых портов,
DNS-записей и LB-IP нет.

### 5. Порядок применения и откат

Порядок:

1. Обновить `k8s/monitoring/tempo-values.yaml` (шапка, убрать
   `memBallastSizeMbs`) и проверить рендер:
   `helm template tempo grafana-community/tempo --version 3.2.2 -n monitoring -f k8s/monitoring/tempo-values.yaml`.
2. Обновить пины/скрипты/документацию (чарт, образ, README, versions/plan).
3. Применить в кластере (машина с интернетом):
   `helm repo add grafana-community https://grafana-community.github.io/helm-charts && helm repo update`
   `helm upgrade --install tempo grafana-community/tempo --version 3.2.2 --namespace monitoring -f k8s/monitoring/tempo-values.yaml --wait --timeout 5m`.
4. Проверить: `kubectl -n monitoring rollout status sts/tempo`, `pod tempo-0
   Running`, `curl -s localhost:3200/ready` → `ready`, конфиг с двумя
   `block_retention: 168h`, старые блоки и тестовый трейс через
   `otel-gateway` (`:4317`), Grafana datasource `tempo` здоров.
5. Повторить `helm upgrade --install ...` — идемпотентно, `STATUS deployed`.

Откат: `helm -n monitoring rollback tempo` (возврат к ревизии с чартом
`tempo-1.24.4` / app 2.9.0) + `git revert` коммита пинов. Ограничения отката:
Tempo 3.x не имеет in-place downgrade по данным (WAL live-store
`/var/tempo/live-store/*` и новые блоки не читаются Tempo 2.9); при откате
трейсы, записанные на 3.1.2, могут быть недоступны, а блоки 2.x остаются на
PVC; PVC и Service при откате сохраняются, данные не удаляются.

### 6. Риски

- **TopoLVM без репликации:** PVC `storage-tempo-0` живёт только на `nuc3`;
  апгрейд — rolling restart одного пода на той же ноде, том не пересоздаётся.
  Риск потери данных при отказе `nuc3` не меняется.
- **Ёмкость `nuc3` (4 CPU / ~3.9 GiB RAM):** Tempo 3.x monolithic (live-store
  + backend worker/scheduler в одном процессе) — лимит 512Mi остаётся;
  `memBallastSizeMbs` удалён (в Tempo 3.0 балласта нет), `metrics-generator`
  выключен. После раскатки проверить `kubectl -n nuc3 top pod tempo-0` и
  отсутствие OOMKilled; при давлении — не поднимать лимиты без пересмотра
  размещения.
- **Кворум etcd 2/3:** апгрейд затрагивает только под `tempo-0` на `nuc3`,
  control-plane/ноды не трогаются; одновременно две ноды не выводятся.
- **Совместимость данных 2.x → 3.x:** блоки vParquet4 читаются Tempo 3.1;
  старый WAL ingester остаётся неиспользуемым на PVC; при проблемах — откат на
  ревизию `tempo-1.24.4`.
- **Смена репозитория чарта:** `grafana/tempo` deprecated и заморожен; чарт
  `grafana-community/tempo` — официальное продолжение (тот же maintainer,
  OCI/HTTP из `grafana-community/helm-charts`). Проверено `helm template` и
  `--wait` на кластере.

## Проверка принципов проекта

| Гейт / принцип | Статус | Как обеспечено |
|---|---|---|
| Гейт proposal | ✓ | Why/What Changes/Capabilities/Impact + конкретная «Вне области» |
| Гейт specs | ✓ | `openspec validate tempo-stable-upgrade --strict`; сценарии с командами и ожидаемым выводом |
| Гейт design | ✓ | Целевая среда, пины с источником, закрытый контур, сеть, порядок применения и откат, риски (etcd/TopoLVM/nuc3), этот раздел |
| Гейт tasks | ✓ | Задачи с файлами, командами проверки, трассировкой `[US1]`/`[US2]`, фазой «Доводка» |
| Пины версий | ✓ | Чарт 3.2.2 (app 3.1.2), образ `tempo:3.1.2@sha256:…`; `:latest` не используется |
| Закрытый контур | ✓ | Чарт `tempo-3.2.2.tgz` в офлайн-наборе (`onprem`/`cloud`/`05-assets.sh`), образ в `images.list` |
| Секреты вне git | ✓ | Новых секретов нет; Tempo без аутентификации в ClusterIP |
| Идемпотентность | ✓ | `helm upgrade --install`, повторный запуск не меняет релиз и данные |
| Топология/etcd | ✓ | Меняется только под `tempo-0`; ноды/control-plane не трогаются |
| TopoLVM | ✓ | PVC 10Gi сохраняется; риск локального тома зафиксирован |
| Ёмкость `nuc3` | ✓ | Лимит 512Mi сохраняется, `memBallastSizeMbs` удалён, metrics-generator выключен |
| Definition of Done | ✓ | README компонента, `docs/plan.md`, `docs/versions.md`, закрытые задачи, архив change |

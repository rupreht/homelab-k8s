# Proposal

## Why

В мониторинге два шумных/неинформативных сигнала по CPU:

- `CPUThrottlingHigh` (info) по `valkey-0` в `dev-raspisatr`: контейнер `metrics`
  (экспортёр `valkey-sidecar`) троттлится 90% периодов CFS при среднем
  потреблении ~8–19m — лимит `100m` в `k8s/raspisatr/valkey.yaml` мал для
  всплесков экспортёра (сам `valkey` троттлится только ~5%);
- `CPUThrottlingHigh` (info) по `vmstorage` в `monitoring` (`vmstorage-metrics-1`,
  до 27.2% периодов CFS throttled при среднем ~190m и пике ~272m): лимит
  `500m` в `k8s/monitoring/victoriametrics.yaml` режет всплески слияний/
  скрейпов хранилища метрик;
- уведомления Telegram показывают только `alertname` и `namespace`
  (`telegram.tmpl`), поэтому по сообщению не видно, какой под/контейнер
  затронут; в текстах штатных правил ещё и пустой `cluster` (`on cluster .`) —
  подставлять имя кластера в одиночном homelab бессмысленно, полезнее имя пода.

## What Changes

- `k8s/raspisatr/valkey.yaml`: поднять `exporterResources` CPU (лимит до 1 CPU,
  request до 50m): всплеск скрейпа экспортёра (~70ms CPU за короткое окно)
  упирался в CFS-квоту при 100m (~90% активных периодов) и 300m (~50%); с
  лимитом 1 CPU `CPUThrottlingHigh` по `valkey-0` перестаёт срабатывать.
- `k8s/monitoring/victoriametrics.yaml`: поднять CPU-лимит `vmstorage`
  (`500m → 1500m`, requests `100m → 200m`), чтобы `CPUThrottlingHigh` по
  подам `vmstorage-metrics-*` не срабатывал.
- `k8s/monitoring/kube-prometheus-stack-values.yaml` (`telegram.tmpl`): в
  строках FIRING/RESOLVED показывать под и контейнер рядом с namespace —
  `[namespace/pod/container]` (отсутствующие части опускаются); алерты без
  меток `pod`/`container` (cluster-level) выводятся как раньше.
- Документация: `k8s/monitoring/README.md`, `k8s/raspisatr/README.md` —
  описание формата сообщения и ресурсов экспортёра, команды проверки.

## Capabilities

### New Capabilities

<!-- нет -->

### Modified Capabilities

- `observability/alerting-resilience`: требование к Telegram-уведомлению
  идентифицировать под и контейнер (метки `pod`, `container`) в строках
  FIRING/RESOLVED; требование к CPU-лимиту `vmstorage`, исключающему
  постоянный throttling хранилища метрик.

## Impact

- затрагиваемые пути репозитория: `k8s/raspisatr/valkey.yaml`,
  `k8s/monitoring/victoriametrics.yaml`,
  `k8s/monitoring/kube-prometheus-stack-values.yaml`,
  `k8s/monitoring/README.md`, `k8s/raspisatr/README.md`.
- внешние эффекты: применение `k8s/raspisatr/valkey.yaml` пересоздаёт под
  `valkey-0` в `dev-raspisatr` (короткий разрыв сессий dev-стенда, PVC
  `Retain` сохраняет данные); `kubectl apply -f k8s/monitoring/victoriametrics.yaml`
  обновляет VMCluster (оператор перекатывает vmstorage по одному поду —
  короткий `isPartial` у запросов, RF2 сохраняет данные); `helm upgrade monitoring` перегенерирует конфиг
  Alertmanager (reload без простоя, реплики не перезапускаются); новых
  образов/чартов/портов/DNS/LB-IP нет.
- доступ: не затрагивается.

## Вне области

- Пересмотр ResourceQuota тенантов (`requests.cpu: 16`) и порогов
  `KubeCPUQuotaOvercommit` — алерт по переподписке квот не правится; 24.12.2026
  он ушёл сам после удаления старого NS `dev-thefish` (осталась одна квота
  16 CPU / 17.75 CPU allocatable = 0.90 < 1.5).
- Добавление метки `cluster` в метрики/правила и правка аннотаций штатных
  правил (`description`/`summary`) — вместо этого под/контейнер в шаблоне Telegram.
- Изменение ресурсов контейнера `valkey` (не троттлится) и логики
  `valkey-sidecar`.
- Изменения правил `CPUThrottlingHigh` (порог 25%), `inhibit_rules` и
  `tg-relay` (Cloudflare Worker).

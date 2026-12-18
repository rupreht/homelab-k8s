# Proposal: Централизованные метрики, логи и трейсы (OpenTelemetry + Grafana-стек)

## Why

В кластере есть только `metrics-server` (`kubectl top`/HPA): истории метрик,
алертов, централизованных логов и трейсов нет. Разбор инцидента требует ручного
`kubectl logs` по подам и нодам, метрики теряются вместе с подами, а сервисы не
имеют точки приёма OTLP-телеметрии. Нужен единый контур наблюдаемости: сбор
метрик, логов и трейсов в одном месте, хранение с ограниченным сроком, дашборды
и алерты.

## What Changes

- В namespace `monitoring` разворачивается `kube-prometheus-stack`
  (prometheus-operator, Prometheus, Alertmanager, Grafana, node-exporter,
  kube-state-metrics) — метрики, правила алертов и дашборды; Prometheus
  принимает `remote_write` от OpenTelemetry Collector.
- Ставится OpenTelemetry Operator и Collector в двух ролях: DaemonSet-агент на
  каждой ноде (логи подов через `filelog`) и gateway (приём OTLP `4317`/`4318`
  от приложений и агента) с маршрутизацией метрик в Prometheus, логов в Loki,
  трейсов в Tempo. Метрики нод и кластера собирает node-exporter,
  kube-state-metrics и ServiceMonitor'ы через Prometheus.
- Разворачиваются Loki (логи) и Tempo (трейсы) в single-binary режиме с
  локальными PVC TopoLVM `topolvm-thin-retain` и ограниченным retention.
- Grafana получает provisioned datasources Prometheus/Loki/Tempo; вход из LAN —
  `https://grafana.homelab.lan` на LB-IP `192.168.88.212` (Cilium Gateway,
  сертификат `homelab-ca`), A-запись на MikroTik; в WAN Grafana не публикуется.
  Учётные данные администратора Grafana — в Secret, создаваемом вручную (в git
  только placeholder).
- Приложения получают контракт OTLP-приёма внутри кластера
  (`<otel-gateway>.<namespace>.svc:4317/4318`), логи подов собираются без
  изменений приложений.
- Чарты и образы фичи пинятся (чарт + `--version`, образ + digest), попадают в
  `images/common/images.list` и офлайн-набор (`images/onprem/build.sh`,
  `images/cloud/scripts/05-assets.sh`), пины регистрируются в `docs/versions.md`.
- Добавляется компонент `k8s/monitoring/` с README по шаблону `.clinerules/IaC.md`
  и обновляются `docs/plan.md` (состав, LB-IP `.212`, DNS).

## Capabilities

### New Capabilities

- `observability/centralized-telemetry`: централизованный приём и хранение
  метрик, логов и трейсов кластера и приложений, дашборды/алерты и доступ к ним
  из LAN.

### Modified Capabilities

Нет — существующие capability (`access/developer-access`,
`network/public-ingress`, `network/kube-api-public-ingress`) не меняются.

## Impact

- Новый каталог `k8s/monitoring/` (манифесты namespace, values чартов, CR
  OpenTelemetry Collector, datasources Grafana, Gateway/HTTPRoute, README).
- `mikrotik/dns-static-grafana.rsc` — A-запись `grafana.homelab.lan` →
  `192.168.88.212` (идемпотентный скрипт по образцу `mikrotik/dns-static.rsc`).
- `images/common/images.list`, `images/onprem/build.sh`,
  `images/cloud/scripts/05-assets.sh` — образы и чарты фичи для закрытого
  контура.
- `docs/plan.md` — Observability, IP-план (LB-IP `.212`), «Что развёрнуто»;
  `docs/versions.md` — пины чартов/образов и журнал проверки.
- `k8s/metrics-server/values.yaml` — включаются `metrics.enabled` и
  `serviceMonitor.enabled` (заготовка под Prometheus уже была в файле) и
  выполняется `helm upgrade`.
- Внешние эффекты: новый LB-IP `192.168.88.212` из пула `.200–240` и DNS-имя
  `grafana.homelab.lan` в LAN; порты в WAN не открываются. OTLP-приём доступен
  только внутри кластера (ClusterIP).
- Ресурсы: новые PVC TopoLVM (Prometheus 15Gi и Alertmanager 1Gi на `nuc1`,
  Loki 10Gi и Grafana 1Gi на `nuc2`, Tempo 10Gi на `nuc3`) и постоянно
  работающие поды на трёх нодах. Перед установкой удаляется дублирующий стек
  Lens (`lens-metrics`: Prometheus на 20Gi, node-exporter,
  kube-state-metrics) — согласовано с оператором, освобождает 20Gi на `nuc2`.

## Вне области

- Замена `metrics-server`: он остаётся источником Metrics API для `kubectl top`
  и HPA.
- Инструментирование кода приложений (OpenTelemetry SDK/агенты, авто-инструментация):
  фиксируется только контракт приёма OTLP и пример отправки.
- SSO/OIDC для Grafana и разграничение доступа между пользователями.
- Публикация Grafana/Prometheus/OTLP в интернет, доступ извне LAN.
- Внешнее или распределённое хранилище (S3/MinIO, Thanos, Mimir, ClickHouse),
  HA-репликация Prometheus/Loki/Tempo и бэкап данных мониторинга.
- Сбор journald нод, аудит-логов kube-apiserver, Kubernetes Events и
  профилирование (Pyroscope).
- Интеграции алертов с мессенджерами/почтой (настраивается отдельным change).
- Сбор трейсов из Cilium/Hubble и замена Hubble UI.

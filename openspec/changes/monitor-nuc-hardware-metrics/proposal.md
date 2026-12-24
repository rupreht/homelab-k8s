# Proposal: мониторинг аппаратных метрик нод NUC8 (температуры, вентилятор, S.M.A.R.T.)

## Why

Ноды `nuc1`/`nuc2`/`nuc3` (NUC8, [`docs/hardware.md`](../../../docs/hardware.md)) сейчас
 monitored только «процессно»: `prometheus-node-exporter` (DaemonSet, чарт
`kube-prometheus-stack` 96.8.1) даёт CPU/RAM/диск, но не покрывает физику
корпуса:

- температура CPU (ядра `coretemp`) и системные термозоны (`/sys/class/thermal`);
- обороты вентилятора (`fan*_input` в `/sys/class/hwmon`) и текущая частота CPU
  (`/sys/devices/system/cpu/cpu*/cpufreq`) — троттлинг и засор/отказ кулера
  видны только по теплу, что поздно;
- здоровье накопителей: S.M.A.R.T. (temperature, available spare, percentage
  used, media errors) — NVMe `nvme0n1` на `nuc3` и SATA SSD `sda` на
  `nuc1`/`nuc2`.

Деградация или перегрев одного диска/вентилятора сегодня обнаруживается
вручную. Нужен автоматический сигнал в существующий контур алертов
(VMAlert → Alertmanager → Telegram, receiver `alerts`) до отказа.

## What Changes

- Новый компонент `k8s/hw-monitoring/`: SmartctlExporter как Kubernetes
  `DaemonSet` (по одному поду на ноду, хост-пути `/dev`, `/sys`, `/run/udev`),
  образ `prometheuscommunity/smartctl-exporter:v0.15.0`.
- Правила алертов `k8s/hw-monitoring/hw-alerts.yaml` (CRD `PrometheusRule`
  `hw-monitoring.rules`), конвертируемые оператором VictoriaMetrics в `VMRule`:
  перегрев CPU/диска, остановка вентилятора, деградация S.M.A.R.T.
  (available spare, percentage used, media/uncorrectable errors), потеря
  доступности самого экспортера.
- Grafana-дашборд «Hardware Health (NUC8)» — чистый JSON
  (`k8s/hw-monitoring/hw-dashboard.json`, единственный источник истины) +
  генератор `build-dashboard.sh`, который собирает ConfigMap
  `hw-monitoring-dashboard` (метка `grafana_dashboard: "1"`) для sidecar'а
  `grafana-sc-dashboard`; дашборд провижинится в Grafana (температуры CPU/пакета,
  частоты, RPM вентилятора, S.M.A.R.T. temp/spare/used/status/errors/power-on).
- Доставка — через существующий Alertmanager (receiver `alerts`, Telegram-релей),
  без новых секретов и маршрутов.

Не требует: изменения `prometheus-node-exporter` — метрики температуры/частоты/
вентилятора он уже отдаёт (`hwmon`, `thermal_zone`, `cpufreq`); их только
подключаем к алертам и дашбордам.

## Impact

- Затрагиваемые пути репозитория: `k8s/hw-monitoring/` (новый каталог:
  `smartctl-exporter.yaml`, `hw-alerts.yaml`, `README.md`), `docs/plan.md`
  (строка «Наблюдаемость»), `docs/versions.md` (пины образов).
- Новые capability: `observability/hardware-health-alerts` (kebab-case путь
  в `openspec/specs/observability/`).
- Внешние эффекты: нет. Экспортер слушает `0.0.0.0:9633` только на узле,
  скрейп — из кластера (VMAgent), ingress/DNS/LB-IP не меняются; кластер
  закрытый контур, наружу ничего не публикуется.
- Кластер: DaemonSet добавляет по одному поду на ноду (requests ~50m/64Mi),
  `smartmontools` ставится в образ (не на хост) — узлы не меняются, кворум
  etcd не затрагивается.

## Out of Scope

- Дашборды Grafana — **реализованы в этом change** (`k8s/hw-monitoring/hw-dashboard.yaml`,
  ConfigMap `hw-monitoring-dashboard` с меткой `grafana_dashboard: "1"`,
  дашборд «Hardware Health (NUC8)»: температуры CPU/пакета, частоты, RPM
  вентилятора, S.M.A.R.T. temp/spare/used/status/errors/power-on).
- Мониторинг UPS, сети, Mikrotik, внешних датчиков.
- Изменение существующих `PrometheusRule` (`node-memory-alerts`, `hubble-alerts`,
  `argocd-alerts`) и маршрутов Alertmanager.
- Замена/дополнение `prometheus-node-exporter` и его чарта.
- Офлайн-поставка образа в `images/common/images.list` (DaemonSet тянет образ
  из приватного registry `192.168.88.210:5000` — фиксируется как ограничение
  в design.md).
- Управление вентилятором (pwm/fanctl) — только наблюдение.
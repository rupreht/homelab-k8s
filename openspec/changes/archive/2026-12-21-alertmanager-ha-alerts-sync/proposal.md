# Proposal

## Why

Реплики Alertmanager (`alertmanager-monitoring-kube-prometheus-alertmanager-0` и
`-1`) находятся в одном gossip-кластере (`cluster.status=ready`, 2 peer'а), но
видят разный набор алертов: 2026-12-20 pod-0 отдаёт 12 активных алертов, pod-1 —
0 (`alertmanager_alerts{state="active"}` и `/api/v2/alerts`).

Причина: `VMAlert ruler` (`k8s/monitoring/victoriametrics.yaml`,
`spec.notifiers`) отправляет алерты на ClusterIP Service
`monitoring-kube-prometheus-alertmanager:9093`, который балансирует соединения
между репликами (keep-alive → каждый экземпляр VMAlert «прилипает» к одной
реплике Alertmanager). Alertmanager не реплицирует сами алерты через gossip —
gossip передаёт только silences и notification log; поэтому реплика, в которую
не попал поток от VMAlert, остаётся с пустым (или устаревшим) набором алертов.
Через LAN-UI `https://alertmanager.homelab.lan` (Gateway балансирует запросы
между подами) оператор видит то 12 алертов, то 0 — «рассинхрон».

Это нарушает требование `observability/alerting-resilience` о кластере
Alertmanager и однократной доставке: при отказе реплики, получающей алерты,
поведение зависит от балансировки; silences/inhibition и просмотр активных
алертов в UI становятся несогласованными между репликами.

## What Changes

- `VMAlert ruler`: `spec.notifiers` перечисляет обе реплики Alertmanager по
  стабильным DNS-именам подов headless-сервиса `alertmanager-operated`
  (`alertmanager-monitoring-kube-prometheus-alertmanager-0.alertmanager-operated:9093`
  и `...-1...:9093`), чтобы каждый алерт доставлялся в каждую реплику (как
  Prometheus HA в kube-prometheus-stack: все реплики Alertmanager получают все
  алерты, а дубли уведомлений гасятся через gossip notification log);
  попутно `rollingUpdate.maxUnavailable: 1`, чтобы перевыкат vmalert не
  залипал из-за hard anti-affinity.
- Спека `observability/alerting-resilience`: требование, что все реплики
  Alertmanager получают все алерты VMAlert и отдают одинаковый набор активных
  алертов.
- Документация: `k8s/monitoring/README.md` (схема и пояснение, почему список
  подов, а не ClusterIP/headless A-запись), `docs/versions.md` (запись проверки).

## Capabilities

### New Capabilities

<!-- нет: меняется существующая спека observability/alerting-resilience -->

### Modified Capabilities

- `observability/alerting-resilience`: добавляется требование о согласованности
  набора алертов между репликами Alertmanager (все реплики получают все алерты
  от VMAlert; `/api/v2/alerts` на репликах совпадает).

## Impact

- затрагиваемые пути репозитория: `k8s/monitoring/victoriametrics.yaml`
  (`VMAlert.spec.notifiers`), `openspec/specs/observability/alerting-resilience/spec.md`
  (через дельта-спеку change), `k8s/monitoring/README.md`, `docs/versions.md`.
- внешние эффекты: в кластере меняется только `VMAlert ruler` (перевыкат
  подов vmalert, без простоя оценки правил — 2 реплики); Alertmanager
  перезапускать не требуется; конфигурация доставки (receiver'ы, шаблоны,
  Telegram-релей, Watchdog) не меняется; дубли алертов от 2 реплик VMAlert ×
  2 реплик Alertmanager по-прежнему гасятся notification log'ом Alertmanager
  (в Telegram приходит одно сообщение).
- новых образов/чартов, подов, LB-IP и портов нет; закрытый контур и WAN не
  затрагиваются.

## Вне области

- Изменение числа реплик Alertmanager (`replicas: 2` остаётся).
- Замена статического списка notifier'ов на автообнаружение (в `VMAlert` нет
  Kubernetes-SD для Alertmanager; при изменении `replicas` список обновляется
  вручную).
- Разбор текущих активных алертов (`etcdMembersDown`, `KubeScheduler...` и
  т.п.) и правка правил/скрейпа control-plane.
- Изменение конфигурации Alertmanager (receiver'ы, маршруты, шаблоны).

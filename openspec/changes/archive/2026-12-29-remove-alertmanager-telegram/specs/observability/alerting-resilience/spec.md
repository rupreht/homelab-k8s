# Spec Delta

## REMOVED Requirements

### Requirement: Внешний dead-man switch контролирует живость контура алертов

**Reason**: Cloudflare Worker `tg-relay` с Durable Object `Heartbeat` (heartbeat/dead-man switch) удалён вместе с Telegram-доставкой (change `remove-alertmanager-telegram`); сообщать о молчании контура в Telegram больше некуда.

**Migration**: внешнего dead-man switch нет; состояние контура алертов проверяется по `/api/v2/alerts` Alertmanager и метрикам VMAlert/Alertmanager в Grafana.

### Requirement: Heartbeat-эндпоинт релея защищён relay-токеном

**Reason**: heartbeat-эндпоинт `/heartbeat` релея `tg-relay` и relay-токен (Secret `alertmanager-telegram`) удалены (change `remove-alertmanager-telegram`).

**Migration**: эндпоинта нет; доступ к Alertmanager ограничен LAN-входом `https://alertmanager.homelab.lan` (см. `centralized-telemetry`).

### Requirement: Оценка правил и доставка уведомлений переживают потерю одной ноды

**Reason**: требование переформулировано без Telegram-доставки — после её отключения (change `remove-alertmanager-telegram`) алерты остаются в Alertmanager API/UI.

**Migration**: заменено требованием «Оценка правил и алерты переживают потерю одной ноды» (ADDED, ниже).

## ADDED Requirements

### Requirement: Оценка правил и алерты переживают потерю одной ноды

VMAlert SHALL иметь не менее двух реплик на разных нодах и оценивать правила из
`PrometheusRule` (через конвертацию в `VMRule`), Alertmanager — не менее двух
реплик на разных нодах с независимыми томами и gossip-кластером; при потере
любой одной ноды алерты продолжают поступать в Alertmanager и отображаться в
его UI/API, а дубли от реплик VMAlert MUST NOT создавать повторяющихся
записей в `/api/v2/alerts`.

#### Scenario: Реплики VMAlert и Alertmanager на разных нодах

- **WHEN** выполняют `kubectl -n monitoring get pods -l app.kubernetes.io/name=vmalert -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`, то же для `-l app.kubernetes.io/name=alertmanager`, и `kubectl -n monitoring get pvc --no-headers | rg alertmanager | rg -c ' Bound '`
- **THEN** не менее двух подов `vmalert` и двух подов `alertmanager` в статусе `Running` на разных значениях `NODE`, и не менее двух PVC Alertmanager в статусе `Bound`

#### Scenario: Экземпляры Alertmanager объединены в кластер

- **WHEN** выполняют `kubectl -n monitoring port-forward pod/<под alertmanager> 9093:9093` и `curl -s localhost:9093/api/v2/status | jq -r '.cluster.status, (.cluster.peers | length)'`
- **THEN** первая строка `settled`, вторая — не менее `1`

#### Scenario: Правила загружены VMAlert и оцениваются при недоступности одной ноды

- **WHEN** одна нода выведена из строя (остальные в строю), выполняют `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080` и `curl -s localhost:8080/api/v1/rules | jq -r '.status, (.data.groups | length)'`
- **THEN** ответ `success`, число групп больше `0`, а под VMAlert на живой ноде в статусе `Running`

#### Scenario: Алерт виден в Alertmanager при недоступности одной ноды

- **WHEN** одна нода с экземпляром Alertmanager выведена из строя (остальные в строю), применяют тестовое правило из README и выполняют `kubectl -n monitoring port-forward pod/<под alertmanager на живой ноде> 9093:9093` и `curl -s localhost:9093/api/v2/alerts | jq -r '.[].labels.alertname'`
- **THEN** в выводе есть `alertname` тестового правила (алерт дошёл до живого экземпляра Alertmanager), а метрика `alertmanager_alerts{state="active"}` на этом поде больше `0`

#### Scenario: Дубль от двух реплик VMAlert виден в Alertmanager один раз

- **WHEN** применяют тестовое правило с `expr: vector(1)` (алерт видят обе реплики VMAlert), ждут его появления и на каждой реплике Alertmanager выполняют `curl -s localhost:<port>/api/v2/alerts | jq '[.[] | select(.labels.alertname=="<имя теста>")] | length'`
- **THEN** на обеих репликах результат `1` (одна запись алерта, без дублей от реплик VMAlert)

## MODIFIED Requirements

### Requirement: Все реплики Alertmanager получают все алерты

VMAlert SHALL доставлять каждый алерт в каждую реплику Alertmanager (список
notifier'ов перечисляет все реплики по стабильным DNS-именам подов, а не
ClusterIP Service), чтобы набор активных алертов в `/api/v2/alerts` на всех
репликах совпадал.

#### Scenario: Реплики Alertmanager видят одинаковый набор алертов

- **WHEN** выполняют `kubectl -n monitoring port-forward
  pod/alertmanager-monitoring-kube-prometheus-alertmanager-0 9093:9093` и то же
  для pod `...-1` (на разных локальных портах), затем запрашивают
  `curl -s localhost:<port>/api/v2/alerts | jq -r '.[] | [.labels.alertname, (.labels.namespace // "")] | @tsv' | sort`
  на каждой реплике
- **THEN** оба вывода совпадают, а `alertmanager_alerts{state="active"}` на
  каждой реплике больше `0` при наличии firing-алертов

#### Scenario: VMAlert перечисляет все реплики Alertmanager в notifier'ах

- **WHEN** выполняют
  `kubectl -n monitoring get pod -l app.kubernetes.io/name=vmalert -o jsonpath='{.items[*].spec.containers[0].args}' | tr ' ' '\n' | rg -c -- '-notifier.url=.*alertmanager-monitoring-kube-prometheus-alertmanager-[01]\\.alertmanager-operated:9093'`
  и `kubectl -n monitoring get vmalert ruler -o jsonpath='{.spec.notifiers[*].url}'`
- **THEN** в аргументах подов vmalert присутствуют оба per-pod URL (2 на
  каждый под) и нет `-notifier.url=http://monitoring-kube-prometheus-alertmanager.monitoring.svc:9093`
  (ClusterIP), а `spec.notifiers` содержит два URL реплик

#### Scenario: Тестовый алерт виден на обеих репликах и доставлен однократно

- **WHEN** применяют тестовое правило из README (алерт с `expr: vector(1)`),
  ждут появления алерта в `/api/v2/alerts` обеих реплик Alertmanager и на
  каждой реплике выполняют
  `curl -s localhost:<port>/api/v2/alerts | jq '[.[] | select(.labels.alertname=="<имя теста>")] | length'`
- **THEN** алерт присутствует и на pod-0, и на pod-1, а результат `1` на каждой
  реплике (без дублей записей)

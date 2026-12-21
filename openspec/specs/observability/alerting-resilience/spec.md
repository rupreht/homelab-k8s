# observability/alerting-resilience Specification

## Purpose

Отказоустойчивость контура алертов: сбор и хранение метрик, оценка правил и
доставка уведомлений сохраняются при потере любой одной ноды кластера, а
внешний контроль молчания (`Watchdog`) сообщает в Telegram, когда сам контур
алертов или связь с ним недоступны.

## Requirements

### Requirement: Хранилище метрик переживает потерю одной ноды

VMCluster SHALL иметь два экземпляра `vmstorage` на `nuc1` и `nuc2` (без
размещения на `nuc3`) с `replicationFactor: 2`, а также не менее двух реплик
`vminsert` и `vmselect` на разных нодах, чтобы потеря любой одной ноды не
приводила к потере данных и остановке приёма или чтения метрик.

#### Scenario: Компоненты VMCluster распределены по нодам

- **WHEN** выполняют `kubectl -n monitoring get pods -l app.kubernetes.io/name=vmstorage -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`, `kubectl -n monitoring get pods -l app.kubernetes.io/name=vminsert -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase` и `kubectl -n monitoring get pods -l app.kubernetes.io/name=vmselect -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
- **THEN** два пода `vmstorage` в статусе `Running` на `nuc1` и `nuc2`, по два пода `vminsert` и `vmselect` в статусе `Running` на разных нодах

#### Scenario: Репликация метрик настроена

- **WHEN** выполняют `kubectl -n monitoring get vmcluster metrics -o jsonpath='{.spec.replicationFactor}'`
- **THEN** вывод `2`, а в аргументах `vminsert`/`vmstorage`/`vmselect` присутствует `-replicationFactor=2` (`kubectl -n monitoring get pod -l app.kubernetes.io/name=vmstorage -o jsonpath='{.items[0].spec.containers[0].args}' | rg -o -- '-replicationFactor=2'`)

#### Scenario: Метрики доступны при недоступности одной ноды

- **WHEN** одна нода выведена из строя (остальные в строю), выполняют `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481` и `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.status'`
- **THEN** ответ `success`, а `.data.result` непустой

### Requirement: Сбор метрик переживает потерю одной ноды

VMAgent SHALL иметь не менее двух реплик на разных нодах и собирать метрики
кластера и приложений по `ServiceMonitor`/`PodMonitor` (через конвертацию в
`VMServiceScrape`/`VMPodScrape`) с записью в VMCluster, чтобы при недоступности
любой одной ноды сбор метрик продолжался.

#### Scenario: Реплики VMAgent работают на разных нодах

- **WHEN** выполняют `kubectl -n monitoring get pods -l app.kubernetes.io/name=vmagent -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
- **THEN** вывод содержит не менее двух подов в статусе `Running`, и их значения `NODE` различаются

#### Scenario: ServiceMonitor и PodMonitor конвертируются и собираются

- **WHEN** выполняют `kubectl get prometheusrules,servicemonitors -A --no-headers | wc -l` и `kubectl get vmrules,vmservicescrapes -A --no-headers | wc -l`, затем `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481` и `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.data.result[].metric.job' | sort -u`
- **THEN** количество сконвертированных объектов не меньше исходных, а в списке `job` есть `node-exporter`, `kube-state-metrics` и `otel-gateway`

#### Scenario: Сбор продолжается при недоступности одной ноды

- **WHEN** одна нода выведена из строя (остальные в строю) и повторно запрашивают `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.status'`
- **THEN** под VMAgent на оставшейся ноде в статусе `Running`, запрос возвращает `success`, а метрики `up` для целей на живых нодах остаются в `.data.result`

### Requirement: Оценка правил и доставка уведомлений переживают потерю одной ноды

VMAlert SHALL иметь не менее двух реплик на разных нодах и оценивать правила из
`PrometheusRule` (через конвертацию в `VMRule`), Alertmanager — не менее двух
реплик на разных нодах с независимыми томами и gossip-кластером; при потере
любой одной ноды алерты продолжают доставляться в Telegram, дубли от реплик
VMAlert MUST доставляться однократно.

#### Scenario: Реплики VMAlert и Alertmanager на разных нодах

- **WHEN** выполняют `kubectl -n monitoring get pods -l app.kubernetes.io/name=vmalert -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`, то же для `-l app.kubernetes.io/name=alertmanager`, и `kubectl -n monitoring get pvc --no-headers | rg alertmanager | rg -c ' Bound '`
- **THEN** не менее двух подов `vmalert` и двух подов `alertmanager` в статусе `Running` на разных значениях `NODE`, и не менее двух PVC Alertmanager в статусе `Bound`

#### Scenario: Экземпляры Alertmanager объединены в кластер

- **WHEN** выполняют `kubectl -n monitoring port-forward pod/<под alertmanager> 9093:9093` и `curl -s localhost:9093/api/v2/status | jq -r '.cluster.status, (.cluster.peers | length)'`
- **THEN** первая строка `settled`, вторая — не менее `1`

#### Scenario: Правила загружены VMAlert и оцениваются при недоступности одной ноды

- **WHEN** одна нода выведена из строя (остальные в строю), выполняют `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080` и `curl -s localhost:8080/api/v1/rules | jq -r '.status, (.data.groups | length)'`
- **THEN** ответ `success`, число групп больше `0`, а под VMAlert на живой ноде в статусе `Running`

#### Scenario: Алерт доставлен при недоступности одной ноды

- **WHEN** одна нода с экземпляром Alertmanager выведена из строя (остальные в строю), применяют тестовое правило из README и выполняют `kubectl -n monitoring port-forward pod/<под alertmanager на живой ноде> 9093:9093` и `curl -s localhost:9093/metrics | rg 'alertmanager_notifications_total\{integration="telegram"\}'`
- **THEN** сообщение с `alertname` тестового правила пришло в чат Telegram, счётчик успешных уведомлений `integration="telegram"` вырос, а `alertmanager_notifications_failed_total{integration="telegram"}` не растёт

#### Scenario: Дубли от реплик VMAlert доставляются однократно

- **WHEN** применяют тестовое правило с `expr: vector(1)` (алерт видят обе реплики VMAlert) и открывают чат дежурного в Telegram
- **THEN** в чат приходит ровно одно сообщение об этом алерте, а суммарный прирост `alertmanager_notifications_total{integration="telegram"}` по репликам равен `1`

### Requirement: Внешний dead-man switch контролирует живость контура алертов

Cloudflare-релей `https://tg-relay.rupreht.ru` SHALL принимать подтверждения
живости (heartbeat) от Alertmanager и при их отсутствии дольше порога (не более
10 минут) SHALL отправлять в чат дежурного Telegram тревожное сообщение; при
возобновлении подтверждений SHALL отправлять сообщение о восстановлении.

#### Scenario: Штатный heartbeat не создаёт сообщений в чате

- **WHEN** Alertmanager работает штатно и отправляет `Watchdog` на релей с интервалом не более 1 минуты, выполняют `curl -s https://tg-relay.rupreht.ru/heartbeat -H "Authorization: Bearer <RELAY_SECRET>" | jq -r '.lastSeen, .stale'`
- **THEN** `lastSeen` — отметка времени не старше 2 минут, `stale` — `false`, а новых сообщений с `Watchdog` в чате Telegram нет

#### Scenario: Молчание Alertmanager поднимает тревогу

- **WHEN** подтверждения живости прекращаются дольше порога (например, выключен `nuc1` или пропал WAN), что воспроизводят паузой отправки heartbeat, и выполняют `curl -s https://tg-relay.rupreht.ru/heartbeat -H "Authorization: Bearer <RELAY_SECRET>" | jq -r '.stale'`
- **THEN** `stale` — `true`, а в чат дежурного Telegram приходит сообщение о недоступности мониторинга (не позднее чем через 10 минут после последнего heartbeat)

#### Scenario: Возобновление heartbeat снимает тревогу

- **WHEN** после тревоги подтверждения живости возобновляются и выполняют `curl -s https://tg-relay.rupreht.ru/heartbeat -H "Authorization: Bearer <RELAY_SECRET>" | jq -r '.stale'`
- **THEN** `stale` — `false`, а в чат дежурного Telegram приходит сообщение о восстановлении мониторинга

#### Scenario: За один инцидент приходит одна тревога и одно восстановление

- **WHEN** подтверждения живости отсутствуют дольше порога в несколько раз (несколько интервалов подряд) и затем возобновляются
- **THEN** в чате Telegram ровно одно тревожное сообщение за инцидент и ровно одно сообщение о восстановлении

### Requirement: Heartbeat-эндпоинт релея защищён relay-токеном

Запросы к heartbeat-эндпоинту без действительного relay-токена MUST
отклоняться с кодом `403` и MUST NOT обновлять отметку живости или влиять на
таймер тревоги.

#### Scenario: Запрос с неверным токеном отклоняется

- **WHEN** выполняют `curl -s -o /dev/null -w '%{http_code}\n' -X POST https://tg-relay.rupreht.ru/heartbeat -H 'Authorization: Bearer invalid' -d '{}'` и `curl -s -o /dev/null -w '%{http_code}\n' https://tg-relay.rupreht.ru/heartbeat -H 'Authorization: Bearer invalid'`
- **THEN** обе команды выводят `403`, а `lastSeen` у действительного heartbeat не изменяется

#### Scenario: Запрос без токена отклоняется

- **WHEN** выполняют `curl -s -o /dev/null -w '%{http_code}\n' -X POST https://tg-relay.rupreht.ru/heartbeat -d '{}'`
- **THEN** вывод `403`, отметка живости не обновляется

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
  ждут появления алерта в `/api/v2/alerts` обеих реплик Alertmanager и смотрят
  чат дежурного в Telegram
- **THEN** алерт присутствует в `/api/v2/alerts` и на pod-0, и на pod-1, в чат
  приходит ровно одно сообщение, а суммарный прирост
  `alertmanager_notifications_total{integration="telegram"}` по репликам равен
  `1` (`alertmanager_notifications_failed_total{integration="telegram"}` не
  растёт)

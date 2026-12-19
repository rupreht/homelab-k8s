# Spec Delta

## ADDED Requirements

### Requirement: Централизованный сбор метрик в VictoriaMetrics

Метрики кластера и приложений SHALL храниться в VictoriaMetrics (`VMCluster`) в
namespace `monitoring` с ограниченным retention (не менее 15 дней): метрики
Kubernetes и компонентов собираются `VMAgent` по `ServiceMonitor`/`PodMonitor`
(конвертируются в `VMServiceScrape`/`VMPodScrape`), а метрики приложений
принимаются по OTLP через OpenTelemetry Collector и записываются в `vminsert`
через `remote_write`.

#### Scenario: Метрики кластера собраны

- **WHEN** выполняют `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481`, затем `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.status'` и `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.data.result[].metric.job' | sort -u`, а также `kubectl -n monitoring get pods -l app.kubernetes.io/name=vmstorage -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
- **THEN** ответ `status: success`, в списке задач есть `node-exporter`, `kube-state-metrics` и `otel-gateway`, а все три пода `vmstorage` в статусе `Running` на разных нодах

#### Scenario: OTLP-метрика приложения доходит до VictoriaMetrics

- **WHEN** приложение или тестовый job из README отправляет метрику на OTLP-эндпоинт Collector'а `otel-gateway.monitoring.svc:4318` и выполняют `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=<имя_метрики>'`
- **THEN** запрос возвращает непустой результат `status: success` в течение 60 с

#### Scenario: Метрики переживают перезапуск пода

- **WHEN** удаляют под хранилища (`kubectl -n monitoring delete pod vmstorage-metrics-0`) и дожидаются готовности нового (`kubectl -n monitoring wait --for=condition=Ready pod/vmstorage-metrics-0 --timeout=120s`)
- **THEN** ранее записанная метрика по-прежнему доступна через `vmselect`, а PVC `vmstorage` остаётся в статусе `Bound`

#### Scenario: Prometheus выведен из эксплуатации

- **WHEN** выполняют `kubectl -n monitoring get pods -l app.kubernetes.io/name=prometheus --no-headers | wc -l` и `kubectl get crd prometheusrules.monitoring.coreos.com`
- **THEN** подов Prometheus `0`, а CRD `prometheusrules.monitoring.coreos.com` и `servicemonitors.monitoring.coreos.com` сохранены

## MODIFIED Requirements

### Requirement: Централизованный сбор логов подов

Логи контейнеров всех namespace SHALL собираться агентом OpenTelemetry
Collector на каждой ноде и храниться в Loki с сохранением метаданных
namespace, pod, container и node; логи доступны для поиска в Grafana не менее
7 дней.

#### Scenario: Логи пода видны в Loki

- **WHEN** в namespace `monitoring` перезапускается под VictoriaMetrics (`kubectl -n monitoring delete pod vmstorage-metrics-0`) и выполняют запрос к Loki `curl -sG 'http://localhost:3100/loki/api/v1/query_range' --data-urlencode 'query={namespace="monitoring",container="vmstorage"}' --data-urlencode 'limit=5'`
- **THEN** ответ `status: success` содержит записи с метками `namespace`, `pod`, `container` и `node` за последние минуты

#### Scenario: Сбор логов не требует изменений приложения

- **WHEN** в кластере запускается обычный под, пишущий строки в stdout
- **THEN** его строки появляются в Loki с меткой его namespace в течение 60 с без
  настройки приложения

### Requirement: Алерты и их маршрутизация в Alertmanager

VMAlert SHALL загружать правила алертов из `PrometheusRule` (конвертируются
оператором в `VMRule`), оценивать их по данным VictoriaMetrics и отправлять
сработавшие алерты в Alertmanager; Alertmanager SHALL принимать алерты и быть
готовым к маршрутизации; стандартные правила kube-prometheus-stack для нод и
control-plane активны.

#### Scenario: Правила алертов загружены

- **WHEN** выполняют `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080` и `curl -s localhost:8080/api/v1/rules | jq -r '.status'`, а также `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[].name' | sort -u`
- **THEN** ответ `success`, а в списке групп есть `kubernetes-system`, `node-exporter`/`node.rules` или иные группы kube-prometheus-stack

#### Scenario: Тестовый алерт доходит до Alertmanager

- **WHEN** применяют тестовое правило из README, гарантированно переводящее алерт в `firing`, и запрашивают `curl -s localhost:9093/api/v2/alerts`
- **THEN** в списке есть алерт с ожидаемым `alertname` и меткой `namespace`, после проверки тестовое правило удаляют

### Requirement: Маршрутизация алертов в Telegram

Alertmanager SHALL использовать для всех алертов, кроме `Watchdog`, receiver с
интеграцией `telegram_configs`, направленной на релей Cloudflare, сохраняя
штатные `group_by`, интервалы и `inhibit_rules` kube-prometheus-stack; алерт
`Watchdog` MUST NOT доставляться в Telegram-чат и SHALL маршрутизироваться в
receiver с webhook на heartbeat-эндпоинт релея `https://tg-relay.rupreht.ru`.

#### Scenario: Receiver содержит интеграцию Telegram

- **WHEN** выполняют `kubectl -n monitoring get secret alertmanager-monitoring-kube-prometheus-alertmanager-generated -o jsonpath='{.data.alertmanager\.yaml\.gz}' | base64 -d | gunzip | rg -n 'receiver:|telegram_configs:|api_url:|webhook_configs:|inhibit_rules:'`
- **THEN** вывод содержит `telegram_configs:` с `api_url: https://tg-relay.rupreht.ru`, `webhook_configs:` для heartbeat, маршрут по умолчанию на receiver с этой telegram-интеграцией, маршрут `Watchdog` в heartbeat-receiver и блок `inhibit_rules:`

#### Scenario: Watchdog не создаёт сообщений в Telegram

- **WHEN** в течение интервала группировки проверяют `curl -s 'localhost:9093/api/v2/alerts?active=true' | jq -r '.[].labels.alertname' | sort -u`, чат дежурного в Telegram и `curl -s https://tg-relay.rupreht.ru/heartbeat -H "Authorization: Bearer <RELAY_SECRET>" | jq -r '.lastSeen'`
- **THEN** алерт `Watchdog` присутствует в Alertmanager, сообщений с `Watchdog` в Telegram нет, а `lastSeen` — отметка времени не старше 2 минут

#### Scenario: Длинная группа алертов не превышает лимит Telegram

- **WHEN** в одной группе (`namespace`) одновременно сработало больше 5 алертов (например, тестовое правило из 7 алертов `BulkTestAlert1..7`), открывают чат дежурного в Telegram и выполняют `kubectl -n monitoring logs -l app.kubernetes.io/name=alertmanager --since=10m | rg -c 'message length exceeds'`
- **THEN** в чате есть содержательное сообщение без текста «Alertmanager notification could not be sent: message length exceeds Telegram limits», в нём показано не более 5 firing и 5 resolved алертов с общим числом, а в логах Alertmanager нет ошибок `message length exceeds`

### Requirement: Поставка в закрытом контуре и пины версий

Все компоненты наблюдаемости SHALL иметь пины версий (Helm-чарт + `--version`,
образ + digest) без `latest` и путь поставки без интернета: чарты в офлайн-наборе
(`images/onprem/build.sh`, `images/cloud/scripts/05-assets.sh`), образы в
`images/common/images.list`, пины в `docs/versions.md`.

#### Scenario: Плавающих тегов нет

- **WHEN** выполняют `rg -n ':(latest)\b|image:.*:latest' k8s/monitoring images/common/images.list`
- **THEN** совпадений нет, а `docs/versions.md` содержит строки всех чартов и образов компонента (включая VictoriaMetrics Operator и образы VictoriaMetrics) с источником пина

#### Scenario: Чарты доступны офлайн

- **WHEN** проверяют список чартов в `images/onprem/build.sh` и `images/cloud/scripts/05-assets.sh`
- **THEN** в них присутствуют tgz-файлы kube-prometheus-stack, opentelemetry-operator, loki, tempo и victoria-metrics-operator с закреплёнными версиями

## REMOVED Requirements

### Requirement: Централизованный сбор метрик

**Reason**: Хранилище метрик и оценка правил переносятся с одиночного Prometheus
на отказоустойчивый VictoriaMetrics (`VMCluster`/`VMAgent`/`VMAlert`).

**Migration**: Требование заменено на «Централизованный сбор метрик в
VictoriaMetrics»; контракт `ServiceMonitor`/`PrometheusRule`, Grafana и OTLP
сохраняются, URL API метрик меняются на `vmselect` (`/select/0/prometheus`).

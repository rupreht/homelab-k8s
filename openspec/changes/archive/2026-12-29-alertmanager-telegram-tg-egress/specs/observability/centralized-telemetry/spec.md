# Spec Delta

## REMOVED Requirements

### Requirement: Доставка уведомлений отключена (receiver-заглушка `null`)

**Reason**: Telegram-доставка возвращена (change `alertmanager-telegram-tg-egress`): Alertmanager отправляет алерты в Telegram через под-выход `tg-egress`, receiver `null` оставлен только для `Watchdog`.

**Migration**: заменено требованиями «Доставка алертов в Telegram через под-выход tg-egress» и «Секрет канала уведомлений вне git» (ADDED, ниже) и обновлённым требованием «Алерты и их маршрутизация в Alertmanager» (MODIFIED).

## ADDED Requirements

### Requirement: Доставка алертов в Telegram через под-выход tg-egress

Alertmanager SHALL доставлять алерты в Telegram через receiver `alerts`
(`telegram_configs` с `api_url: https://api.telegram.org` и
`http_config.proxy_url: http://tg-egress.tg-egress.svc.cluster.local:1080`,
токен и chat id — из Secret `alertmanager-telegram`); маршрут по умолчанию
SHALL вести в `alerts`, `Watchdog` — в `null`; `inhibit_rules` и интервалы
группировки SHALL сохраняться.

#### Scenario: Конфигурация Alertmanager направляет алерты в Telegram через tg-egress

- **WHEN** выполняют `kubectl -n monitoring get secret alertmanager-monitoring-kube-prometheus-alertmanager-generated -o jsonpath='{.data.alertmanager\.yaml\.gz}' | base64 -d | gunzip | rg -n 'receiver:|telegram_configs|api_url|proxy_url|bot_token_file|chat_id_file|Watchdog'` и `kubectl -n monitoring get alertmanager monitoring-kube-prometheus-alertmanager -o jsonpath='{.spec.secrets}'`
- **THEN** сгенерированный конфиг содержит `receiver: alerts`, `telegram_configs` с `api_url: https://api.telegram.org`, `http_config.proxy_url: http://tg-egress.tg-egress.svc.cluster.local:1080`, файлы Secret'а и маршрут `Watchdog` → `null`; `spec.secrets` содержит `alertmanager-telegram`, а `templateFiles` — ограниченный шаблон `telegram.bounded.message`

#### Scenario: Тестовый алерт доставлен в Telegram через под-выход tg-egress

- **WHEN** применяют тестовое правило `ObservabilitySmokeTestAlert` из README, ждут появления алерта в Alertmanager и выполняют `kubectl -n monitoring port-forward pod/<под alertmanager> 9093:9093` и `curl -s localhost:9093/metrics | rg 'alertmanager_notifications_(total|failed_total)\{integration="telegram"\}'`
- **THEN** `alertmanager_notifications_total{integration="telegram"}` увеличился, а все `alertmanager_notifications_failed_total{integration="telegram"}` равны `0`; сообщение приходит в чат дежурного Telegram

### Requirement: Секрет канала уведомлений вне git

Токен Telegram-бота и `chat-id` дежурного SHALL храниться только в Kubernetes
Secret `monitoring/alertmanager-telegram` (ключи `bot-token` и `chat-id`),
создаваемом оператором вручную; в репозитории допускаются только команда
создания и placeholder'ы, реальных значений MUST NOT быть в git.

#### Scenario: Секрет создаётся по инструкции, в git его нет

- **WHEN** оператор выполняет команду из README и проверяют `kubectl -n monitoring get secret alertmanager-telegram` и `git grep -n 'bot-token\|chat-id' -- k8s/monitoring/kube-prometheus-stack-values.yaml k8s/monitoring/README.md`
- **THEN** Secret существует и содержит ключи `bot-token` и `chat-id`, а в репозитории нет их значений (только команда создания и placeholder'ы)

## MODIFIED Requirements

### Requirement: Алерты и их маршрутизация в Alertmanager

VMAlert SHALL загружать правила алертов из `PrometheusRule` (конвертируются
оператором в `VMRule`), оценивать их по данным VictoriaMetrics и отправлять
сработавшие алерты в Alertmanager; Alertmanager SHALL принимать алерты,
отдавать их в UI/API (`https://alertmanager.homelab.lan`) и доставлять
уведомления в Telegram через под-выход `tg-egress` (receiver `alerts`,
`Watchdog` → `null`); стандартные правила kube-prometheus-stack для нод и
control-plane активны.

#### Scenario: Правила алертов загружены

- **WHEN** выполняют `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080` и `curl -s localhost:8080/api/v1/rules | jq -r '.status'`, а также `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[].name' | sort -u`
- **THEN** ответ `success`, а в списке групп есть `kubernetes-system`, `node-exporter`/`node.rules` или иные группы kube-prometheus-stack

#### Scenario: Тестовый алерт доходит до Alertmanager

- **WHEN** применяют тестовое правило из README, гарантированно переводящее алерт в `firing`, и запрашивают `curl -s localhost:9093/api/v2/alerts`
- **THEN** в списке есть алерт с ожидаемым `alertname` и меткой `namespace`, после проверки тестовое правило удаляют

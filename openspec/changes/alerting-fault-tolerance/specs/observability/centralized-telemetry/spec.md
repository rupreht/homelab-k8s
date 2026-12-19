# Spec Delta

## MODIFIED Requirements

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

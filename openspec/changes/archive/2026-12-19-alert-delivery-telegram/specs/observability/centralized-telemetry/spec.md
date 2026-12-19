# Spec Delta

## ADDED Requirements

### Requirement: Доставка алертов в Telegram через релей Cloudflare

Alertmanager SHALL доставлять все алерты, кроме `Watchdog`, в Telegram-чат через
HTTPS-релей на Cloudflare (`https://tg-relay.rupreht.ru`), доступный из
кластера; прямой egress на `api.telegram.org` MUST NOT требоваться. Токен
Telegram-бота и chat id SHALL храниться вне git, а релей MUST отклонять запросы
без действительного relay-токена.

#### Scenario: Тестовый алерт приходит в Telegram

- **WHEN** применяют тестовое правило из README, переводящее алерт в `firing`, и через 2–3 минуты выполняют `curl -s localhost:9093/metrics | rg 'alertmanager_notifications_total\{integration="telegram"\}'` и открывают чат дежурного в Telegram
- **THEN** счётчик успешных уведомлений `integration="telegram"` увеличился на ≥1, `alertmanager_notifications_failed_total{integration="telegram"}` не растёт, а в чате есть сообщение с `alertname` тестового правила

#### Scenario: Релей отклоняет запросы без действительного relay-токена

- **WHEN** выполняют `curl -s -o /dev/null -w '%{http_code}' -X POST https://tg-relay.rupreht.ru/botinvalid/sendMessage -H 'Content-Type: application/json' -d '{"chat_id":1,"text":"x"}'`
- **THEN** код ответа `403` (или `404`), сообщение в Telegram не отправляется

#### Scenario: Доставка работает при заблокированном api.telegram.org

- **WHEN** из пода в кластере проверяют `nc -z -w 5 149.154.166.110 443` (прямой доступ к Telegram недоступен, timeout), затем применяют тестовое правило алерта
- **THEN** алерт всё равно доставляется в Telegram через релей (счётчик `alertmanager_notifications_total{integration="telegram"}` растёт)

### Requirement: Маршрутизация алертов в Telegram

Alertmanager SHALL использовать для всех алертов, кроме `Watchdog`, receiver с
интеграцией `telegram_configs`, направленной на релей Cloudflare, сохраняя
штатные `group_by`, интервалы и `inhibit_rules` kube-prometheus-stack; алерт
`Watchdog` MUST маршрутизироваться в `null`-receiver и MUST NOT доставляться в
Telegram.

#### Scenario: Receiver содержит интеграцию Telegram

- **WHEN** выполняют `kubectl -n monitoring get secret alertmanager-monitoring-kube-prometheus-alertmanager-generated -o jsonpath='{.data.alertmanager\.yaml\.gz}' | base64 -d | gunzip | rg -n 'receiver:|telegram_configs:|api_url:|inhibit_rules:'`
- **THEN** вывод содержит `telegram_configs:` с `api_url: https://tg-relay.rupreht.ru`, маршрут по умолчанию на receiver с этой интеграцией, маршрут `Watchdog` в `null`-receiver и блок `inhibit_rules:`

#### Scenario: Watchdog не создаёт сообщений в Telegram

- **WHEN** в течение интервала группировки проверяют `curl -s 'localhost:9093/api/v2/alerts?active=true' | jq -r '.[].labels.alertname' | sort -u` и чат дежурного в Telegram
- **THEN** алерт `Watchdog` присутствует в Alertmanager, но сообщений с `Watchdog` в Telegram нет

### Requirement: Секреты канала уведомлений вне git

Токены Telegram-бота, chat id и relay-токены канала SHALL храниться только в
Kubernetes Secret `monitoring/alertmanager-telegram` и secret-переменных
Cloudflare Worker, создаваемых оператором вручную; в репозитории допускаются
только placeholders, команды создания секретов и ссылки на файлы секретов.

#### Scenario: Реальные значения отсутствуют в репозитории

- **WHEN** оператор создаёт секреты по README и выполняют `kubectl -n monitoring get secret alertmanager-telegram` и `rg -n 'bot_token:|TG_BOT_TOKEN:|RELAY_SECRET=' k8s/monitoring`
- **THEN** Secret существует, а в репозитории найдены только пути к файлам/placeholders и команды создания без реальных значений

### Requirement: Воспроизводимость и пины релея Telegram

Код и конфигурация релея Telegram SHALL находиться в репозитории, версия
`wrangler` и `compatibility_date` Worker MUST быть зафиксированы в
`wrangler.toml` и `docs/versions.md`, а повторный деплой MUST быть идемпотентным
(обновляет Worker без дублирования маршрута и домена).

#### Scenario: Пины релея зафиксированы

- **WHEN** выполняют `rg -n 'wrangler@4\.176\.0|compatibility_date' k8s/monitoring/alert-delivery docs/versions.md`
- **THEN** в `k8s/monitoring/alert-delivery/tg-relay/wrangler.toml` зафиксирован `compatibility_date`, а в `docs/versions.md` и README компонента указаны `wrangler@4.176.0` и `compatibility_date` с источником пина

#### Scenario: Деплой релея идемпотентен

- **WHEN** дважды выполняют `cd k8s/monitoring/alert-delivery/tg-relay && npx wrangler@4.176.0 deploy`
- **THEN** обе команды завершаются кодом `0`, в Cloudflare остаётся один Worker `tg-relay` с одним custom domain `tg-relay.rupreht.ru`, а повторный деплой не создаёт дублей DNS-записей

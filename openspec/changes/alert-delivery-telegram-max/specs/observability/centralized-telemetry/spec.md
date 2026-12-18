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

### Requirement: Доставка алертов в MAX

Alertmanager SHALL доставлять все алерты, кроме `Watchdog`, в чат MAX через
внутрикластерный релей, вызывающий MAX Bot API `platform-api2.max.ru`; релей
MUST проверять TLS-сертификат API по Russian Trusted Root CA и MUST разбивать
сообщение длиннее лимита MAX (4000 символов) на несколько сообщений.
Неуспешный ответ MAX (не 2xx) MUST возвращаться Alertmanager как ошибка для
повтора.

#### Scenario: Тестовый алерт приходит в MAX

- **WHEN** применяют тестовое правило из README, переводящее алерт в `firing`, и через 2–3 минуты выполняют `curl -s localhost:9093/metrics | rg 'alertmanager_notifications_total\{integration="webhook"\}'` и открывают чат MAX
- **THEN** счётчик успешных уведомлений `integration="webhook"` увеличился на ≥1, `alertmanager_notifications_failed_total{integration="webhook"}` не растёт, а в чате MAX есть сообщение с `alertname` тестового правила

#### Scenario: TLS MAX API проверяется по Russian Trusted Root CA

- **WHEN** из пода без русского корневого сертификата выполняют `curl -sS https://platform-api2.max.ru/me` и затем `curl -sS --cacert <файл Russian Trusted Root CA> https://platform-api2.max.ru/me`
- **THEN** первый запрос падает с TLS-ошибкой (`unable to get local issuer certificate`), а второй возвращает `401 Unauthorized` (запрос дошёл до API без токена); в манифесте релея нет отключения проверки TLS (`InsecureSkipVerify`/`-k`)

#### Scenario: Длинный алерт разбивается на несколько сообщений

- **WHEN** отправляют webhook Alertmanager с телом, где текст алерта превышает 4000 символов, на `http://alert-max-relay.monitoring.svc.cluster.local:8080/alerts` с действительным Bearer-токеном
- **THEN** релей возвращает `2xx`, а в чат MAX приходит несколько сообщений, каждое не длиннее 4000 символов, и первое содержит статус и `alertname`

### Requirement: Маршрутизация алертов в два канала

Alertmanager SHALL использовать для всех алертов, кроме `Watchdog`, один
receiver с двумя интеграциями (Telegram-релей и webhook MAX), сохраняя штатные
`inhibit_rules` kube-prometheus-stack; алерт `Watchdog` MUST маршрутизироваться
в `null`-receiver и MUST NOT доставляться в Telegram и MAX.

#### Scenario: Receiver содержит обе интеграции

- **WHEN** выполняют `kubectl -n monitoring get secret alertmanager-monitoring-kube-prometheus-alertmanager-generated -o jsonpath='{.data.alertmanager\.yaml\.gz}' | base64 -d | gunzip | rg -n 'receiver:|telegram_configs:|webhook_configs:|api_url:'`
- **THEN** вывод содержит receiver по умолчанию с `telegram_configs:` и `webhook_configs:`, `api_url: https://tg-relay.rupreht.ru` и маршрут `Watchdog` в `null`-receiver

#### Scenario: Watchdog не создаёт сообщений в каналах

- **WHEN** в течение интервала группировки проверяют `curl -s 'localhost:9093/api/v2/alerts?active=true' | jq -r '.[].labels.alertname' | sort -u` и чаты Telegram/MAX
- **THEN** алерт `Watchdog` присутствует в Alertmanager, но сообщений с `Watchdog` в Telegram и MAX нет

### Requirement: Секреты каналов уведомлений вне git

Токены ботов, chat id и relay-токены каналов Telegram и MAX SHALL храниться
только в Kubernetes Secret и secret-переменных Cloudflare Worker, создаваемых
оператором вручную; в репозитории допускаются только placeholders, команды
создания секретов и ссылки на файлы секретов.

#### Scenario: Реальные значения отсутствуют в репозитории

- **WHEN** оператор создаёт секреты по README и выполняют `kubectl -n monitoring get secrets alertmanager-telegram alertmanager-max alert-max-relay` и `rg -n 'bot_token:|MAX_BOT_TOKEN:|TG_BOT_TOKEN' k8s/monitoring`
- **THEN** все три Secret существуют, а в репозитории найдены только пути к файлам/placeholders и команды создания без реальных значений

### Requirement: Поставка релея MAX в закрытом контуре

Образ внутрикластерного релея MAX SHALL собираться из исходников репозитория
без загрузки внешних зависимостей во время сборки, публиковаться в приватный
registry `192.168.88.210:5000` и закрепляться в манифесте дайджестом; актуальный
дайджест MUST быть зафиксирован в `docs/versions.md`.

#### Scenario: Образ релея закреплён дайджестом

- **WHEN** выполняют `rg -n 'image:.*alert-max-relay' k8s/monitoring` и `rg -n 'alert-max-relay' docs/versions.md`
- **THEN** манифест ссылается на образ `192.168.88.210:5000/monitoring/alert-max-relay` с дайджестом `@sha256:` (без `latest` и плавающих тегов), и тот же дайджест указан в `docs/versions.md`

#### Scenario: Исходники и сборка образа воспроизводимы офлайн

- **WHEN** проверяют каталог исходников и скрипт сборки релея (`rg -n 'GOOS=linux|CGO_ENABLED=0' k8s/monitoring/alert-delivery`) и запускают сборку на машине без интернета
- **THEN** сборка статического бинарника и образа проходит без обращений к внешним репозиториям и сети (используется только стандартная библиотека Go и локальный `crane`)

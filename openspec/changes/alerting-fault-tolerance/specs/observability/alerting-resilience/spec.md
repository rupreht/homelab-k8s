# Spec Delta

## Purpose

Отказоустойчивость контура алертов: оценка правил и доставка уведомлений
сохраняются при потере любой одной ноды кластера, а внешний контроль молчания
(`Watchdog`) сообщает в Telegram, когда сам контур алертов или связь с ним
недоступны.

## ADDED Requirements

### Requirement: Оценка правил алертов переживает потерю одной ноды

Prometheus SHALL иметь не менее двух реплик на разных нодах кластера с
независимыми локальными томами, чтобы при недоступности любой одной ноды (в том
числе `nuc1`) хотя бы один экземпляр продолжал оценивать правила и отправлять
сработавшие алерты в Alertmanager.

#### Scenario: Реплики Prometheus работают на разных нодах

- **WHEN** выполняют `kubectl -n monitoring get pods -l app.kubernetes.io/name=prometheus -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
- **THEN** вывод содержит не менее двух подов в статусе `Running`, и их значения `NODE` различаются

#### Scenario: Правила оцениваются при недоступности одной ноды

- **WHEN** одна нода выведена из строя (остальные в строю), выполняют `kubectl -n monitoring get pods -l app.kubernetes.io/name=prometheus -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`, затем `kubectl -n monitoring port-forward pod/<под на живой ноде> 9090:9090` и `curl -s localhost:9090/api/v1/rules | jq -r '.status'`
- **THEN** под на оставшейся ноде в статусе `Running`, ответ `success`, а в `.data.groups[].name` присутствуют группы правил (в том числе `node` и `kubernetes-system`)

### Requirement: Доставка уведомлений переживает потерю одной ноды

Alertmanager SHALL иметь не менее двух реплик на разных нодах с независимыми
локальными томами, объединённых в кластер; при недоступности любой одной ноды
доставка в Telegram SHALL сохраняться, а дубликаты алертов от реплик Prometheus
MUST доставляться однократно.

#### Scenario: Реплики Alertmanager и их тома размещены на разных нодах

- **WHEN** выполняют `kubectl -n monitoring get pods -l app.kubernetes.io/name=alertmanager -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase` и `kubectl -n monitoring get pvc --no-headers | rg alertmanager | rg -c ' Bound '`
- **THEN** не менее двух подов в статусе `Running` на разных значениях `NODE`, и не менее двух PVC Alertmanager в статусе `Bound`

#### Scenario: Экземпляры Alertmanager объединены в кластер

- **WHEN** выполняют `kubectl -n monitoring port-forward pod/<под alertmanager> 9093:9093` и `curl -s localhost:9093/api/v2/status | jq -r '.cluster.status, (.cluster.peers | length)'`
- **THEN** первая строка `settled`, вторая — не менее `1`

#### Scenario: Алерт доставлен при недоступности одной ноды

- **WHEN** одна нода с экземпляром Alertmanager выведена из строя (остальные в строю), применяют тестовое правило из README и выполняют `kubectl -n monitoring port-forward pod/<под alertmanager на живой ноде> 9093:9093` и `curl -s localhost:9093/metrics | rg 'alertmanager_notifications_total\{integration="telegram"\}'`
- **THEN** сообщение с `alertname` тестового правила пришло в чат Telegram, счётчик успешных уведомлений `integration="telegram"` вырос, а `alertmanager_notifications_failed_total{integration="telegram"}` не растёт

#### Scenario: Дубликаты от реплик Prometheus доставляются однократно

- **WHEN** применяют тестовое правило с `expr: vector(1)` (алерт видят обе реплики Prometheus) и открывают чат дежурного в Telegram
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

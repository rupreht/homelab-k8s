# alert-delivery — доставка алертов Alertmanager в Telegram через релей Cloudflare

Alertmanager в namespace `monitoring` отправляет алерты в чат дежурного
Telegram через Cloudflare Worker-релей `tg-relay` на `https://tg-relay.rupreht.ru`.
Прямой egress на `https://api.telegram.org` из LAN и кластера заблокирован
провайдером (подсети Telegram, TCP 80/443 — timeout), а Cloudflare из кластера
доступен. Change: `openspec/changes/alert-delivery-telegram/`,
`openspec/changes/alerting-fault-tolerance/` (heartbeat/dead-man switch).

## Файлы

| Файл | Назначение |
|---|---|
| `tg-relay/worker.js` | Cloudflare Worker: проксирование Telegram Bot API (`/bot<RELAY_SECRET>/<method>`), подмена `chat_id`; heartbeat `/heartbeat` и Durable Object `Heartbeat` (dead-man switch по `Watchdog`, порог 5 минут) |
| `tg-relay/wrangler.toml` | Конфиг Worker: имя `tg-relay`, `compatibility_date = "2026-12-18"`, custom domain `tg-relay.rupreht.ru`, `workers_dev = false`, binding `HEARTBEAT` и миграция `v1` (`new_sqlite_classes = ["Heartbeat"]`) |
| `tg-relay/worker.test.mjs` | Юнит-тесты Worker и heartbeat (`node --test`, мок `fetch` и хранилища DO, без Cloudflare/сети) |
| `README.md` | этот файл |

Связанные файлы: `k8s/monitoring/kube-prometheus-stack-values.yaml`
(`alertmanager.config` с receiver `alerts` и `alertmanagerSpec.secrets`),
`k8s/monitoring/README.md`, `docs/versions.md`, `docs/plan.md`.

## Схема

```
 VictoriaMetrics VMAlert ──алерты──► Alertmanager (monitoring, 2 реплики)
                           │ telegram_configs:
                           │   api_url: https://tg-relay.rupreht.ru
                           │   bot_token_file: relay-token (Secret)
                           │   chat_id_file: 1 (placeholder)
                           │ Watchdog (раз в минуту) → webhook_configs:
                           │   url: https://tg-relay.rupreht.ru/heartbeat
                           │   Authorization: Bearer relay-token (Secret)
                           ▼
              Cloudflare Worker tg-relay (custom domain rupreht.ru)
                ├─ /bot<RELAY_SECRET>/<method> --(constant-time)-> 403
                ├─ sendMessage: подмена chat_id на TG_CHAT_ID
                ├─ /heartbeat (GET|POST, Bearer RELAY_SECRET)
                │    └─ Durable Object Heartbeat: lastSeen/alerted,
                │       alarm через 5 минут молчания → тревога в Telegram,
                │       возобновление heartbeat → сообщение о восстановлении
                └─ проксирует в https://api.telegram.org/bot<TG_BOT_TOKEN>/<method>
                           ▼
                    чат дежурного в Telegram
```

Почему так: Alertmanager сам форматирует и ретраит Telegram, а из кластера
меняется только транспорт (`api_url`) и место хранения секретов. Реальный токен
Telegram-бота и chat id в кластер не попадают — они хранятся в секретах
Cloudflare Worker; в Kubernetes Secret — только relay-токен (он же
`bot_token` для Alertmanager) и placeholder `chat_id = 1`. Доставка в MAX
отложена до отдельного change.

Dead-man switch: `Watchdog` от Alertmanager (`vector(1)`, горит постоянно)
раз в минуту подтверждает живость контура на `/heartbeat` релея. Если
подтверждений нет дольше 5 минут (`HEARTBEAT_TIMEOUT_MS` в `worker.js`),
Durable Object `Heartbeat` шлёт в Telegram тревогу (один раз за инцидент), а
при возобновлении heartbeat — сообщение о восстановлении. Тот же relay-токен
(`RELAY_SECRET` Worker = ключ `relay-token` Secret `alertmanager-telegram`),
новых секретов нет.

## Предварительные требования

1. Кластер v1.36.x, установлен `kube-prometheus-stack` 96.8.1 (Alertmanager
   `v0.35.1-distroless`) с values из `k8s/monitoring/kube-prometheus-stack-values.yaml`.
2. Аккаунт Cloudflare, в котором лежит зона `rupreht.ru` (Dashboard → Websites →
   `rupreht.ru`, статус `Active`), Workers включены (free plan достаточно;
   Durable Object с SQLite-бэкендом `new_sqlite_classes` доступен на free-плане).
3. Машина оператора с доступом к кластеру (`kubectl`, `helm`) и интернетом
   (Node ≥ 20, `npx`; проверено на Node `v26.15.0` / npx `11.21.3`).
4. Telegram-бот (BotFather) добавлен в чат дежурного, известны токен и chat id.
5. Существующий Secret `cloudflare-api-token` в `cert-manager` (DNS-01) не
   подходит: он scoped только на `Zone → DNS:Edit` и не даёт прав на Workers;
   расширять его не нужно.

## Установка

Порядок важен: Worker → Secret → Helm values (Alertmanager не стартует, если
Secret `alertmanager-telegram` отсутствует).

### 1. Telegram-бот

1. BotFather → `/newbot` → получить токен `TG_BOT_TOKEN` (в git не коммитить).
2. Добавить бота в чат дежурного (или создать группу и добавить его),
   отправить в чат любое сообщение.
3. `chat_id` (`TG_CHAT_ID`) проще всего узнать уже после деплоя Worker (шаг 2):

   ```bash
   curl -s "https://tg-relay.rupreht.ru/bot<RELAY_SECRET>/getUpdates" \
     | jq -r '.result[-1].message.chat.id'
   ```

   Для этого на шаге 2 задайте `TG_CHAT_ID` временно `1`, а после получения id
   обновите секрет: `npx wrangler@4.176.0 secret put TG_CHAT_ID`.

### 2. Авторизация Cloudflare

**Вариант A — интерактивный вход (локальная машина):**

```bash
cd k8s/monitoring/alert-delivery/tg-relay
npx wrangler@4.176.0 login     # откроет браузер → Allow
npx wrangler@4.176.0 whoami    # email, Account ID, «You are logged in»
```

**Вариант B — API-токен (неинтерактивно):**

1. Dashboard → My Profile → API Tokens → Create Token → Custom token:
   - Account → **Workers Scripts → Edit**
   - Account → **Account Settings → Read** (для `whoami`/Account ID)
   - Zone (`rupreht.ru`) → **Workers Routes → Edit**
   - Zone (`rupreht.ru`) → **DNS → Edit**
   - Zone (`rupreht.ru`) → **Zone → Read**
   (или шаблон «Edit Cloudflare Workers» + добавить Zone DNS Edit и Zone Read).
2. Экспортировать в окружение (не в git):

   ```bash
   export CLOUDFLARE_API_TOKEN=...      # токен из шага 1
   export CLOUDFLARE_ACCOUNT_ID=...     # Dashboard → Workers & Pages → Account ID
   npx wrangler@4.176.0 whoami
   ```

### 3. Секреты Worker и деплой

```bash
cd k8s/monitoring/alert-delivery/tg-relay
npx wrangler@4.176.0 secret put TG_BOT_TOKEN     # токен от BotFather
npx wrangler@4.176.0 secret put TG_CHAT_ID       # chat id (временно 1 до шага 1.3)
RELAY_SECRET="$(openssl rand -hex 24)"; echo "$RELAY_SECRET"   # сохранить в менеджер секретов
printf '%s' "$RELAY_SECRET" | npx wrangler@4.176.0 secret put RELAY_SECRET
npx wrangler@4.176.0 deploy
```

Ожидаемо: Worker `tg-relay` создан, custom domain `tg-relay.rupreht.ru` привязан
(DNS-запись proxied + сертификат Cloudflare); при первом деплое с heartbeat
применяется миграция Durable Object `v1` (`new_sqlite_classes = ["Heartbeat"]`).
Повторный `deploy` идемпотентен — обновляет код, домен и маршрут не дублирует,
миграция не применяется повторно.

### 4. Kubernetes Secret

```bash
# RELAY_SECRET — то же значение, что ушло в wrangler secret put RELAY_SECRET
kubectl -n monitoring create secret generic alertmanager-telegram \
  --from-literal=relay-token="$RELAY_SECRET" \
  --from-literal=chat-id=1
```

`chat-id=1` — placeholder: Worker всё равно подменяет получателя на `TG_CHAT_ID`.
При необходимости секрет обновляется идемпотентно:
`kubectl -n monitoring create secret generic ... --dry-run=client -o yaml | kubectl apply -f -`.

### 5. Alertmanager

Values уже содержат `alertmanager.config` (receiver `alerts` с
`telegram_configs`) и `alertmanagerSpec.secrets: [alertmanager-telegram]`.
Применить (команда из `k8s/monitoring/README.md`):

```bash
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack \
  --version 96.8.1 --namespace monitoring \
  -f k8s/monitoring/kube-prometheus-stack-values.yaml
```

## Проверка

### Репозиторий (без Cloudflare и сети)

```bash
node --check k8s/monitoring/alert-delivery/tg-relay/worker.js
node --test k8s/monitoring/alert-delivery/tg-relay/worker.test.mjs
```

Ожидаемо: `node --check` без вывода; `node --test` — `tests 12`, `pass 12`,
`fail 0` (6 исходных тестов проксирования + 6 heartbeat: `403` без/с неверным
токеном без изменения состояния, POST обновляет `lastSeen` без сообщений,
alarm шлёт одну тревогу, восстановление сбрасывает `alerted`, GET отдаёт
`{lastSeen, stale, alerted}`).

Проверено 19.12.2026: `node --check` без вывода; `node --test` — `tests 12`,
`pass 12`, `fail 0`.

### Релей в Cloudflare

```bash
curl -s -o /dev/null -w '%{http_code}\n' -X POST https://tg-relay.rupreht.ru/botinvalid/sendMessage \
  -H 'Content-Type: application/json' -d '{"chat_id":1,"text":"x"}'          # -> 403
curl -s https://tg-relay.rupreht.ru/bot<RELAY_SECRET>/getMe | jq -r .ok       # -> true
curl -s -X POST https://tg-relay.rupreht.ru/bot<RELAY_SECRET>/sendMessage \
  -H 'Content-Type: application/json' \
  -d '{"chat_id":1,"text":"tg-relay smoke"}' | jq -r .ok                      # -> true
```

Ожидаемо: `403` на неверный токен, `true` на `getMe`, `true` на `sendMessage`
и сообщение `tg-relay smoke` в чате дежурного.

Проверено 19.12.2026: Worker задеплоен (`tg-relay.rupreht.ru`, custom domain),
неверный токен → `403`, `getMe` → `{"ok":true,"username":"RuprechtHomeBot",...}`,
`sendMessage` → `{"ok":true,"message_id":...}`, сообщение пришло в личный чат
оператора (`chat_id` получен через `getUpdates`).

### Heartbeat (dead-man switch) в Cloudflare

```bash
# без токена и с неверным токеном -> 403 (состояние не меняется)
curl -s -o /dev/null -w '%{http_code}\n' -X POST https://tg-relay.rupreht.ru/heartbeat -d '{}'                       # -> 403
curl -s -o /dev/null -w '%{http_code}\n' https://tg-relay.rupreht.ru/heartbeat -H 'Authorization: Bearer invalid'  # -> 403
# с действительным relay-токеном (тот же RELAY_SECRET, что в Secret alertmanager-telegram)
curl -s -X POST https://tg-relay.rupreht.ru/heartbeat -H "Authorization: Bearer <RELAY_SECRET>" | jq .             # -> {"ok":true,"lastSeen":...,"stale":false,"alerted":false}
curl -s https://tg-relay.rupreht.ru/heartbeat -H "Authorization: Bearer <RELAY_SECRET>" | jq -r '.lastSeen, .stale, .alerted'
```

Ожидаемо: `403` без/с неверным токеном; с токеном `200`, JSON с `lastSeen`,
`stale: false`, `alerted: false`; новых сообщений в чате Telegram нет
(heartbeat в чат не пишется — только тревога/восстановление при молчании).

Проверено 19.12.2026: после деплоя (DO-миграция `v1`, `new_sqlite_classes =
["Heartbeat"]`) — `POST /heartbeat` без/с неверным токеном → `403`, с
действительным токеном → `200` и JSON `{"ok":true,"lastSeen":...,"stale":false,"alerted":false}`;
`GET` — `200` с тем же JSON; повторный `wrangler deploy` идемпотентен (тот же
Worker и custom domain).

### Alertmanager в кластере

```bash
kubectl -n monitoring get secret alertmanager-telegram
kubectl -n monitoring rollout status statefulset/alertmanager-monitoring-kube-prometheus-alertmanager
kubectl -n monitoring get secret alertmanager-monitoring-kube-prometheus-alertmanager-generated \
  -o jsonpath='{.data.alertmanager\.yaml\.gz}' | base64 -d | gunzip | rg -n \
  'receiver:|telegram_configs:|api_url:|inhibit_rules:'
kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-alertmanager 9093:9093 &
curl -s localhost:9093/-/ready
```

Ожидаемо: Secret существует; rollout успешен; в конфиге есть `telegram_configs:`,
`api_url: https://tg-relay.rupreht.ru`, `inhibit_rules:`; `Watchdog`
маршрутизируется в heartbeat-webhook (не в Telegram) — `webhook_configs:` с
`url: https://tg-relay.rupreht.ru/heartbeat` и `credentials_file:
/etc/alertmanager/secrets/alertmanager-telegram/relay-token`; `/-/ready` → `OK`;
в логах Alertmanager нет `error loading config`.

Проверено 19.12.2026 (до change `alerting-fault-tolerance`): Secret и rollout в
порядке; в конфиге `receiver: alerts`, `telegram_configs` с
`api_url: https://tg-relay.rupreht.ru`, `http_config.enable_http2: false`,
`inhibit_rules:`; `Watchdog` имеет `receivers: ["null"]`; `/-/ready` → `OK`.
После применения values из `alerting-fault-tolerance` — `Watchdog` идёт в
heartbeat-webhook (см. выше).

### Сценарий: тестовый алерт доходит до Telegram

Применить тестовое правило, гарантированно переводящее алерт в `firing`:

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: observability-smoke-test
  namespace: monitoring
  labels:
    release: monitoring
spec:
  groups:
    - name: observability-smoke-test
      rules:
        - alert: ObservabilitySmokeTestAlert
          expr: vector(1)
          for: 0m
          labels:
            severity: warning
            namespace: monitoring
          annotations:
            summary: "Smoke test alert for alert-delivery"
```

```bash
kubectl apply -f test-rule.yaml
# через 2–3 минуты:
curl -s localhost:9093/metrics | rg 'alertmanager_notifications_total\{integration="telegram"\}'
curl -s localhost:9093/metrics | rg 'alertmanager_notifications_failed_total\{integration="telegram"\}'
kubectl delete -f test-rule.yaml
```

Ожидаемо: счётчик `alertmanager_notifications_total{integration="telegram"}`
вырос на ≥1, `failed_total` не растёт, сообщение `ObservabilitySmokeTestAlert`
пришло в чат дежурного; после удаления правила приходит `RESOLVED`
(`resolve_timeout` 5m).

Проверено 19.12.2026: `ObservabilitySmokeTestAlert` появился в Alertmanager через
~40 с, `alertmanager_notifications_total{integration="telegram"}` вырос (7→8),
`failed_total` не увеличился, сообщение пришло в Telegram; после удаления
правила через ~280 с пришёл `RESOLVED` (счётчик 8→9, новых ошибок нет). До
фикса HTTP/1.1 (`enable_http2: false`) Alertmanager получал `http2: client
connection lost` (`failed_total{reason="other"}` = 5) — см. «Диагностика».

### Сценарий: `Watchdog` не шумит в чате и подтверждает живость

```bash
curl -s 'localhost:9093/api/v2/alerts?active=true' | jq -r '.[].labels.alertname' | sort -u
curl -s https://tg-relay.rupreht.ru/heartbeat -H "Authorization: Bearer <RELAY_SECRET>" \
  | jq -r '.lastSeen, .stale'
```

Ожидаемо: `Watchdog` есть в списке Alertmanager, `lastSeen` моложе 2 минут,
`stale` → `false`, сообщений `Watchdog` в чате Telegram нет.

### Сценарий: молчание heartbeat → тревога, восстановление

```bash
# пауза heartbeat: silence на Watchdog (снимается через 15 минут или вручную)
python3 - <<'PY' > /tmp/watchdog-silence.json
import json, datetime
now = datetime.datetime.now(datetime.timezone.utc)
fmt = lambda d: d.strftime('%Y-%m-%dT%H:%M:%SZ')
print(json.dumps({"matchers": [{"name": "alertname", "value": "Watchdog", "isRegex": False}],
                  "startsAt": fmt(now), "endsAt": fmt(now + datetime.timedelta(minutes=15)),
                  "createdBy": "operator", "comment": "dead-man smoke"}))
PY
curl -s -X POST localhost:9093/api/v2/silences -H 'Content-Type: application/json' -d @/tmp/watchdog-silence.json
# ждать > 5 минут:
curl -s https://tg-relay.rupreht.ru/heartbeat -H "Authorization: Bearer <RELAY_SECRET>" | jq -r '.stale'
# снять silence, через ~1 минуту:
curl -s -X DELETE localhost:9093/api/v2/silence/<id>
```

Ожидаемо: во время silence `stale` → `true` и в чат приходит ровно одно
тревожное сообщение; после снятия silence `stale` → `false` и приходит ровно
одно сообщение о восстановлении; повторных тревог за инцидент нет.

Проверено 19.12.2026: silence на `Watchdog` → через ~4.5 минуты молчания
`stale: true`, `alerted: true` (ровно одна тревога, Worker отправил её в
Telegram); снятие silence → в течение ~10–60 с пришёл heartbeat, `stale: false`,
`alerted: false` (одно сообщение о восстановлении); через 70 с — снова
`stale: false` без повторных тревог, heartbeat каждые ~60 с.

### Сценарий: доставка не зависит от прямого доступа к Telegram

```bash
kubectl run tg-check --rm -i --restart=Never --image=busybox:1.38.0 -- \
  sh -c 'nc -z -w 5 149.154.166.110 443; echo rc=$?'
```

Ожидаемо: `rc=1` (прямой TCP до Telegram недоступен, timeout), при этом
тестовый алерт из предыдущего сценария доставляется через релей.

Проверено 19.12.2026: `nc -z -w 5 149.154.166.110 443` → `rc=1`, доставка через
релей работает.

## Полезные параметры

| Параметр | Где | Значение |
|---|---|---|
| `api_url` Alertmanager | `kube-prometheus-stack-values.yaml` (`alertmanager.config`) | `https://tg-relay.rupreht.ru` |
| Custom domain Worker | `tg-relay/wrangler.toml` | `tg-relay.rupreht.ru` (зона `rupreht.ru`, TLS Cloudflare) |
| Worker | `tg-relay/wrangler.toml` | `name = tg-relay`, `compatibility_date = "2026-12-18"`, `workers_dev = false` |
| Инструмент деплоя | README, `docs/versions.md` | `wrangler@4.176.0` |
| Секреты Worker | Cloudflare Secrets | `RELAY_SECRET`, `TG_BOT_TOKEN`, `TG_CHAT_ID` |
| Secret кластера | `monitoring/alertmanager-telegram` | `relay-token` (= `RELAY_SECRET`), `chat-id` (= `1`, placeholder) |
| Маршрут | `alertmanager.config.route` | по умолчанию `alerts`; `Watchdog` → receiver `heartbeat` (webhook на `/heartbeat`) |
| Watchdog heartbeat | `tg-relay/worker.js` | `/heartbeat` (GET/POST, `Authorization: Bearer <RELAY_SECRET>`), порог `HEARTBEAT_TIMEOUT_MS = 5 * 60 * 1000` |
| Durable Object | `tg-relay/wrangler.toml` | `HEARTBEAT`/`Heartbeat`, миграция `v1`, `new_sqlite_classes = ["Heartbeat"]` (SQLite, Workers Free) |
| Формат сообщений | `alertmanager.config.receivers` | `parse_mode: HTML`, `send_resolved: true`, шаблон `telegram.bounded.message` (`alertmanager.templateFiles.telegram.tmpl`): до 5 firing + 5 resolved с кратким summary — длинная группа не превышает лимит Telegram (4096 символов) |
| Транспорт до релея | `alertmanager.config.receivers` (`http_config`) | `enable_http2: false` — HTTP/1.1 (HTTP/2 до Cloudflare не завершает поток ответа) |

## Диагностика

| Симптом | Причина и решение |
|---|---|
| Alertmanager не поднимается, в логах `error loading config` / `no such file` | не создан Secret `alertmanager-telegram` до `helm upgrade` или в нём нет ключей `relay-token`/`chat-id` — создать Secret (шаг 4) и перезапустить `helm upgrade` |
| `alertmanager_notifications_failed_total{integration="telegram"}` растёт, в логах `403` | `RELAY_SECRET` Worker не совпадает с `relay-token` в Secret — сверить и обновить одно из значений |
| Ошибка доставки `404` | Worker не привязан к домену (`wrangler deploy` не выполнен / custom domain не создан) или Alertmanager собирает неверный путь — проверить `curl .../bot<RELAY_SECRET>/getMe` |
| Ошибка доставки `502` / `telegram unreachable` | Worker не может достучаться до `api.telegram.org` — проверить `getMe` через релей и статус Cloudflare |
| `wrangler deploy` → `zone not found` / `not authorized` | у API-токена нет прав на зону `rupreht.ru` (нужны Workers Scripts Edit, Workers Routes Edit, DNS Edit, Zone Read) или неверный `CLOUDFLARE_ACCOUNT_ID` |
| Custom domain не создался | DNS-запись `tg-relay` в зоне `rupreht.ru` уже занята другой записью — удалить конфликтующую или проверить, что зона в том же аккаунте |
| Метрики доставки растут, сообщений в чате нет | неверный `TG_CHAT_ID` или `TG_BOT_TOKEN`; бот не добавлен в чат — проверить `getUpdates`/`getMe` через релей и обновить секреты Worker |
| `ObservabilitySmokeTestAlert` не появляется | правило без метки `release: monitoring` (её требует `ruleSelector`) или `for` > времени ожидания |
| В Telegram приходит `Alertmanager notification could not be sent: message length exceeds Telegram limits` | сообщение группы > 4096 символов при `parse_mode: HTML` — Alertmanager заменяет его fallback-текстом; используется ограниченный шаблон `telegram.bounded.message` (до 5+5 алертов); проверить, что в сгенерированном конфиге `message: '{{ template "telegram.bounded.message" . }}'` и смонтирован `telegram.tmpl` |
| В чат приходит `Watchdog` как алерт | нарушен маршрут `Watchdog` → receiver `heartbeat` в `alertmanager.config.route.routes` (должен идти webhook на `/heartbeat`, не `telegram_configs`) |
| В логах Alertmanager `Post ...: http2: client connection lost`, растёт `failed_total{reason="other"}` | HTTP/2-поток ответа Cloudflare на `tg-relay.rupreht.ru` не закрывается (тело приходит, клиент висит до таймаута); в `telegram_configs.http_config` и heartbeat-webhook `http_config` должен быть `enable_http2: false` (HTTP/1.1 стабилен) — проверить сгенерированный конфиг |
| `/heartbeat` отвечает `403` | токен в `Authorization: Bearer` не совпадает с `RELAY_SECRET` Worker — сверить с `relay-token` Secret `alertmanager-telegram` |
| `stale: true`, но тревога не пришла | alarm Durable Object не сработал/не создан — проверить `wrangler deploy` (миграция `v1`), `npx wrangler@4.176.0 tail`; проверить `TG_BOT_TOKEN`/`TG_CHAT_ID` Worker |
| Ложная тревога после рестарта Alertmanager | простой дольше 5 минут — при плановом рестарте короче порога; при затяжном обслуживании тревога ожидаема, восстановление придёт автоматически |
| `wrangler deploy` → `code: 10063` «You need a workers.dev subdomain» | у аккаунта Cloudflare не создан workers.dev-субдомен (нужен wrangler даже при `workers_dev = false`); открыть в Dashboard Workers & Pages один раз или создать субдомен через API (`PUT /accounts/<id>/workers/subdomain`, в этом аккаунте — `rupreht`), затем повторить `deploy` |
| `wrangler rollback <version-id>` до версии без Durable Object → `code: 10210` «depends on Durable Object migration… current deployment is using migration "v1"» | после применения миграции DO `v1` Cloudflare не даёт откатиться на версию без binding; откат возможен только на предыдущую DO-версию (`wrangler rollback -y`), для удаления DO — отдельный деплой/удаление класса |
| `wrangler deploy` падает на миграции Durable Object | аккаунт/тариф не поддерживает SQLite DO или миграция применена с другим `tag` — проверить вывод wrangler; fallback (Cron Trigger + KV / внешний heartbeat-сервис) — отдельным решением |
| Сообщения уходят в личный чат, а не в группу | `TG_CHAT_ID` Worker задан личным chat id; написать сообщение в группу и обновить `TG_CHAT_ID` через `wrangler secret put` |

## Удаление / откат

Порядок важен: сначала убрать heartbeat-маршрут из Alertmanager, затем откатывать
Worker (иначе `Watchdog` шлёт webhook на отсутствующий `/heartbeat`).

```bash
# 1) Вернуть alertmanager.config: Watchdog -> null (или прежний receiver) и
#    alertmanagerSpec.secrets/values по README; выполнить helm upgrade
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack \
  --version 96.8.1 --namespace monitoring \
  -f k8s/monitoring/kube-prometheus-stack-values.yaml

# 2) Откатить Worker на предыдущую DO-версию (или удалить Worker):
cd k8s/monitoring/alert-delivery/tg-relay
npx wrangler@4.176.0 rollback -y     # предыдущий деплой (DO Heartbeat и состояние остаются)
# npx wrangler@4.176.0 delete        # полное удаление Worker и custom domain
# Откат на версию ДО миграции DO v1 невозможен (Cloudflare code 10210) —
# проверено 19.12.2026; для этого нужен отдельный деплой без binding/миграции

# 3) Удалить Secret (вручную, в git его нет)
kubectl -n monitoring delete secret alertmanager-telegram --ignore-not-found

# 4) Тестовые объекты (если остались)
kubectl delete prometheusrule observability-smoke-test -n monitoring --ignore-not-found
```

После отката остаются: Durable Object `Heartbeat` в Cloudflare (удаляется
отдельным действием wrangler при необходимости) и записи в `docs/versions.md` /
README (история решений). PVC/PV и прочие компоненты наблюдаемости не
затрагиваются.

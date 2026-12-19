# alert-delivery — доставка алертов Alertmanager в Telegram через релей Cloudflare

Alertmanager в namespace `monitoring` отправляет алерты в чат дежурного
Telegram через Cloudflare Worker-релей `tg-relay` на `https://tg-relay.rupreht.ru`.
Прямой egress на `https://api.telegram.org` из LAN и кластера заблокирован
провайдером (подсети Telegram, TCP 80/443 — timeout), а Cloudflare из кластера
доступен. Change: `openspec/changes/alert-delivery-telegram/`.

## Файлы

| Файл | Назначение |
|---|---|
| `tg-relay/worker.js` | Cloudflare Worker: проверка relay-токена из пути, проксирование в Telegram Bot API, подмена `chat_id` на `TG_CHAT_ID` |
| `tg-relay/wrangler.toml` | Конфиг Worker: имя `tg-relay`, `compatibility_date = "2026-12-18"`, custom domain `tg-relay.rupreht.ru`, `workers_dev = false` |
| `tg-relay/worker.test.mjs` | Юнит-тесты Worker (`node --test`, мок `fetch`, без Cloudflare/сети) |
| `README.md` | этот файл |

Связанные файлы: `k8s/monitoring/kube-prometheus-stack-values.yaml`
(`alertmanager.config` с receiver `alerts` и `alertmanagerSpec.secrets`),
`k8s/monitoring/README.md`, `docs/versions.md`, `docs/plan.md`.

## Схема

```
 Prometheus ──алерты──► Alertmanager (monitoring, nuc1)
                           │ telegram_configs:
                           │   api_url: https://tg-relay.rupreht.ru
                           │   bot_token_file: relay-token (Secret)
                           │   chat_id_file: 1 (placeholder)
                           ▼
              Cloudflare Worker tg-relay (custom domain rupreht.ru)
                ├─ /bot<RELAY_SECRET>/<method> --(constant-time)-> 403
                ├─ sendMessage: подмена chat_id на TG_CHAT_ID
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

## Предварительные требования

1. Кластер v1.36.x, установлен `kube-prometheus-stack` 96.8.1 (Alertmanager
   `v0.35.1-distroless`) с values из `k8s/monitoring/kube-prometheus-stack-values.yaml`.
2. Аккаунт Cloudflare, в котором лежит зона `rupreht.ru` (Dashboard → Websites →
   `rupreht.ru`, статус `Active`), Workers включены (free plan достаточно).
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
(DNS-запись proxied + сертификат Cloudflare). Повторный `deploy` идемпотентен —
обновляет код, домен и маршрут не дублирует.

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

Ожидаемо: `node --check` без вывода; `node --test` — `tests 6`, `pass 6`,
`fail 0` (403 на неверный токен, 404 на чужой путь, подмена `chat_id`,
`getMe` без изменений, `502` при сетевой ошибке, `500` при неполном env).

Проверено 19.12.2026: `node --test` — `tests 6`, `pass 6`, `fail 0`.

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
`api_url: https://tg-relay.rupreht.ru`, `inhibit_rules:` и маршрут `Watchdog` в
`null`; `/-/ready` → `OK`; в логах Alertmanager нет `error loading config`.

Проверено 19.12.2026: Secret и rollout в порядке; в конфиге `receiver: alerts`,
`telegram_configs` с `api_url: https://tg-relay.rupreht.ru`,
`http_config.enable_http2: false`, `inhibit_rules:`; `Watchdog` имеет
`receivers: ["null"]`; `/-/ready` → `OK`.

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

### Сценарий: `Watchdog` не шумит в чате

```bash
curl -s 'localhost:9093/api/v2/alerts?active=true' | jq -r '.[].labels.alertname' | sort -u
```

Ожидаемо: `Watchdog` есть в списке Alertmanager, но сообщений `Watchdog` в чате
Telegram нет.

Проверено 19.12.2026: `Watchdog` активен с `receivers: ["null"]`, сообщений с
`Watchdog` в чате нет.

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
| Маршрут | `alertmanager.config.route` | по умолчанию `alerts`; `Watchdog` → `null` |
| Формат сообщений | `alertmanager.config.receivers` | `parse_mode: HTML`, `send_resolved: true` |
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
| В чат приходит `Watchdog` | нарушен маршрут `Watchdog` → `null` в `alertmanager.config.route.routes` |
| В логах Alertmanager `Post ...: http2: client connection lost`, растёт `failed_total{reason="other"}` | HTTP/2-поток ответа Cloudflare на `tg-relay.rupreht.ru` не закрывается (тело приходит, клиент висит до таймаута); в `telegram_configs.http_config` должен быть `enable_http2: false` (HTTP/1.1 стабилен) — проверить сгенерированный конфиг |
| Сообщения уходят в личный чат, а не в группу | `TG_CHAT_ID` Worker задан личным chat id; написать сообщение в группу и обновить `TG_CHAT_ID` через `wrangler secret put` |

## Удаление / откат

Проверено 19.12.2026 (шаг 1): при переводе `route.receiver` на `null` +
`helm upgrade` конфиг Alertmanager обновляется (`receiver: "null"`, доставка
отключается), после возврата values доставка возобновляется (тестовый алерт
доставлен: счётчик `notifications_total` 9→10, `failed_total` не рос). Шаги 2–3
(удаление Secret и `wrangler delete`) на живом контуре не выполнялись — чтобы не
ломать рабочий канал; команды ниже идемпотентны. Порядок:

```bash
# 1) Вернуть alertmanager.config и alertmanagerSpec.secrets к прежним values
#    (receiver null, без alertmanager-telegram) и выполнить:
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack \
  --version 96.8.1 --namespace monitoring \
  -f k8s/monitoring/kube-prometheus-stack-values.yaml

# 2) Удалить Secret (вручную, в git его нет)
kubectl -n monitoring delete secret alertmanager-telegram --ignore-not-found

# 3) Удалить Worker и custom domain
cd k8s/monitoring/alert-delivery/tg-relay
npx wrangler@4.176.0 delete

# 4) Тестовые объекты (если остались)
kubectl delete prometheusrule observability-smoke-test -n monitoring --ignore-not-found
```

После отката остаются: записи в `docs/versions.md` и README (история решений).
PVC/PV и прочие компоненты наблюдаемости не затрагиваются.

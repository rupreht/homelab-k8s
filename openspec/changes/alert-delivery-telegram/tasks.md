# Tasks

Трассировка к спеке `specs/observability/centralized-telemetry/spec.md`:
**[US1]** доставка алертов в Telegram через релей Cloudflare, **[US2]**
маршрутизация алертов в Telegram, **[US3]** секреты канала вне git, **[US4]**
воспроизводимость и пины релея Telegram.

## 1. Подготовка

- [ ] 1.1 Создать Telegram-бота (BotFather), добавить в чат дежурного, получить
      токен и `chat_id`; сохранить значения вне git (менеджер секретов
      оператора). Проверка: токен и `chat_id` есть в менеджере секретов
      оператора; валидность токена проверяется через релей на шаге 2.2
      (`getMe` → `"ok":true`).

## 2. Основа: Telegram-релей (Cloudflare Worker) [US1][US4]

- [x] 2.1 Создать `k8s/monitoring/alert-delivery/tg-relay/worker.js`,
      `wrangler.toml` (`name = "tg-relay"`, `main = "worker.js"`,
      `compatibility_date = "2026-12-18"`, `workers_dev = false`, custom domain
      `tg-relay.rupreht.ru`) и `worker.test.mjs`: Worker разбирает путь
      `/bot<RELAY_SECRET>/<method>`, constant-time сравнивает токен (иначе
      `403`), проксирует в `https://api.telegram.org/bot<TG_BOT_TOKEN>/<method>`,
      для `sendMessage` подменяет `chat_id` на `TG_CHAT_ID`, токены не логирует.
      Проверка: `node --check k8s/monitoring/alert-delivery/tg-relay/worker.js`
      без ошибок; `node --test
      k8s/monitoring/alert-delivery/tg-relay/worker.test.mjs` — все тесты
      проходят (403 на неверный токен, 404 на чужой путь, подмена `chat_id`,
      `getMe` без изменений, 500 при неполном env).
- [ ] 2.2 Задать секреты Worker и задеплоить его по инструкции D4 `design.md`
      (вариант A: `npx wrangler@4.176.0 login`; или вариант B:
      `CLOUDFLARE_API_TOKEN` + `CLOUDFLARE_ACCOUNT_ID`): `secret put
      TG_BOT_TOKEN`, `TG_CHAT_ID`, `RELAY_SECRET`; `npx wrangler@4.176.0
      deploy`. Проверка: `curl -s -o /dev/null -w '%{http_code}' -X POST
      https://tg-relay.rupreht.ru/botinvalid/sendMessage -H 'Content-Type:
      application/json' -d '{"chat_id":1,"text":"x"}'` → `403`; `curl -s
      https://tg-relay.rupreht.ru/bot<RELAY_SECRET>/getMe | jq -r .ok` → `true`;
      `curl -s -X POST https://tg-relay.rupreht.ru/bot<RELAY_SECRET>/sendMessage
      -H 'Content-Type: application/json' -d '{"chat_id":1,"text":"tg-relay
      smoke"}' | jq -r .ok` → `true`, сообщение пришло в чат дежурного.

## 3. Маршрутизация Alertmanager и секреты [US2][US3]

- [x] 3.1 Обновить `k8s/monitoring/kube-prometheus-stack-values.yaml`:
      `alertmanager.config` (global и `inhibit_rules` как дефолт чарта; route по
      умолчанию `alerts`, `Watchdog` → `null`, `group_by: [namespace]`,
      `group_wait: 30s`, `group_interval: 5m`, `repeat_interval: 12h`; receivers
      `null` и `alerts` с `telegram_configs`: `send_resolved: true`, `api_url:
      https://tg-relay.rupreht.ru`, `bot_token_file`/`chat_id_file` из
      `/etc/alertmanager/secrets/alertmanager-telegram/`, `parse_mode: HTML`) и
      `alertmanagerSpec.secrets: [alertmanager-telegram]`. Проверка:
      `helm template monitoring /tmp/kube-prometheus-stack-96.8.1.tgz -n
      monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml` рендерит
      Secret с `telegram_configs:`, `api_url: https://tg-relay.rupreht.ru` и
      маршрутом `Watchdog` в `null`-receiver.
- [ ] 3.2 Создать Secret `alertmanager-telegram` в `monitoring`
      (`relay-token` = `RELAY_SECRET`, `chat-id` = `1`) и применить values:
      `helm upgrade --install monitoring prometheus-community/kube-prometheus-stack
      --version 96.8.1 --namespace monitoring -f
      k8s/monitoring/kube-prometheus-stack-values.yaml`. Проверка: `kubectl -n
      monitoring get secret alertmanager-telegram` — существует; `kubectl -n
      monitoring rollout status
      statefulset/alertmanager-monitoring-kube-prometheus-alertmanager` — успех;
      `kubectl -n monitoring port-forward
      svc/monitoring-kube-prometheus-alertmanager 9093:9093 &` и `curl -s
      localhost:9093/-/ready` → `OK`; в логах нет `error loading config`.
- [ ] 3.3 Проверить, что сгенерированный конфиг содержит интеграцию и
      `inhibit_rules`. Проверка: `kubectl -n monitoring get secret
      alertmanager-monitoring-kube-prometheus-alertmanager-generated -o
      jsonpath='{.data.alertmanager\.yaml\.gz}' | base64 -d | gunzip | rg -n
      'receiver:|telegram_configs:|api_url:|inhibit_rules:'` → есть
      `telegram_configs:`, `api_url: https://tg-relay.rupreht.ru`,
      `inhibit_rules:` и маршрут `Watchdog` в `null`.

## 4. Сценарии проверки [US1][US2][US3]

- [ ] 4.1 [US1] Применить тестовое `PrometheusRule` из README (алерт
      `ObservabilitySmokeTestAlert`, `firing`), через 2–3 минуты проверить
      доставку, затем удалить правило и дождаться `RESOLVED`. Проверка: `curl
      -s localhost:9093/metrics | rg
      'alertmanager_notifications_total\{integration="telegram"\}'` — счётчик
      вырос на ≥1, `alertmanager_notifications_failed_total` не растёт;
      сообщение с `ObservabilitySmokeTestAlert` есть в чате Telegram (и
      `RESOLVED` после удаления правила).
- [ ] 4.2 [US1] Проверить отказ релея без действительного токена и
      независимость от блокировки Telegram. Проверка: `curl -s -o /dev/null -w
      '%{http_code}' -X POST https://tg-relay.rupreht.ru/botinvalid/sendMessage
      -d '{}'` → `403`; из пода `kubectl run tg-check --rm -i --restart=Never
      --image=busybox:1.38.0 -- sh -c 'nc -z -w 5 149.154.166.110 443; echo
      rc=$?'` → timeout (`rc=1`), при этом тестовый алерт из 4.1 доставлен в
      Telegram.
- [ ] 4.3 [US2] Проверить `Watchdog`: `curl -s
      'localhost:9093/api/v2/alerts?active=true' | jq -r
      '.[].labels.alertname' | sort -u` и чат Telegram. Проверка: `Watchdog` есть
      в списке Alertmanager, но сообщений `Watchdog` в чате нет.

## 5. Доводка

- [x] 5.1 Написать `k8s/monitoring/alert-delivery/README.md` по шаблону
      `.clinerules/IaC.md` (Файлы, Предварительные требования, Установка с
      порядком и подготовкой Cloudflare по D4, Проверка с «Ожидаемо: …»,
      Полезные параметры, Диагностика, Удаление/откат) и обновить
      `k8s/monitoring/README.md` (ссылка на компонент, диагностика: блокировка
      `api.telegram.org`, `403`/`502` релея). Проверка: `rg -n '^## '
      k8s/monitoring/alert-delivery/README.md` содержит обязательные разделы; в
      README и манифестах нет реальных токенов (`rg -n 'bot_token:|TG_BOT_TOKEN=|
      RELAY_SECRET=' k8s/monitoring` — только placeholders и команды).
- [x] 5.2 Обновить `docs/versions.md` (wrangler 4.176.0, `compatibility_date
      2026-12-18`, Node 26.15.0/npx 11.21.3, журнал проверок с датой) и
      `docs/plan.md` (строка наблюдаемости: доставка алертов в Telegram через
      релей Cloudflare; новых адресов в IP-плане нет). Проверка: `rg -n
      'tg-relay|wrangler@4\.176\.0|compatibility_date' docs/versions.md
      docs/plan.md` находит записи; `openspec validate
      alert-delivery-telegram --strict` проходит без ошибок.
- [ ] 5.3 Проверить идемпотентность на живом контуре: повторно `helm upgrade
      --install monitoring ... -f k8s/monitoring/kube-prometheus-stack-values.yaml`
      и `cd k8s/monitoring/alert-delivery/tg-relay && npx wrangler@4.176.0
      deploy`. Проверка: обе команды завершаются кодом `0`; Alertmanager
      `Running` без рестартов конфига-ошибок; в Cloudflare один Worker `tg-relay`
      и один custom domain `tg-relay.rupreht.ru`.
- [ ] 5.4 Проверить откат по разделу «Откат» `design.md` (вернуть
      `alertmanager.config` с receiver `null` + `helm upgrade`, удалить Secret,
      удалить Worker `wrangler delete`; затем вернуть доставку по порядку
      применения). Если откат не выполнялся на живом кластере — зафиксировать
      причину в README. Проверка: после отката
      `alertmanager_notifications_total{integration="telegram"}` не растёт; после
      возврата — растёт; результат и фактические выводы записаны в README.

## Workflow follow-up

- Заархивировать change (`openspec archive alert-delivery-telegram`) после
  закрытия Definition of Done и ревью; спека
  `openspec/specs/observability/centralized-telemetry/spec.md` обновится.

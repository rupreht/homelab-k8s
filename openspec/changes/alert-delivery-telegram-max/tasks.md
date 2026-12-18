# Tasks

Трассировка к спеке `specs/observability/centralized-telemetry/spec.md`:
**[US1]** доставка алертов в Telegram через релей Cloudflare, **[US2]** доставка
алертов в MAX, **[US3]** маршрутизация алертов в два канала, **[US4]** секреты
каналов вне git, **[US5]** поставка релея MAX в закрытом контуре.

## 1. Подготовка

- [ ] 1.1 Создать ботов и получить учётные данные вне git: Telegram-бот
      (BotFather) добавлен в чат дежурного, получены токен и `chat_id`; MAX-бот
      (business.max.ru → Чат-боты) добавлен в чат, получены токен и `chat_id`.
      Проверка: `curl -s -H "Authorization: $MAX_BOT_TOKEN"
      https://platform-api2.max.ru/me | jq -r .user_id` возвращает числовой id;
      токен и chat id Telegram сохранены в менеджере секретов оператора (в git
      не попадают; проверка токена Telegram — шаг 3.2).
- [ ] 1.2 Добавить публичный корневой сертификат Russian Trusted Root CA в
      `k8s/monitoring/alert-delivery/russian_trusted_root_ca.pem`.
      Проверка: `curl -fsSL -o
      k8s/monitoring/alert-delivery/russian_trusted_root_ca.pem
      https://gu-st.ru/content/lending/russian_trusted_root_ca_pem.crt &&
      openssl x509 -in k8s/monitoring/alert-delivery/russian_trusted_root_ca.pem
      -noout -fingerprint -sha256 -enddate` → отпечаток
      `D2:6D:2D:02:31:B7:C3:9F:92:CC:73:85:12:BA:54:10:35:19:E4:40:5D:68:B5:BD:70:3E:97:88:CA:8E:CF:31`,
      `notAfter` не раньше `2032-02-27`.

## 2. Основа: релей MAX (Go + образ в registry) [US2][US5]

- [ ] 2.1 Создать `k8s/monitoring/alert-delivery/max-relay/go.mod` (`module
      homelab/max-relay`, `go 1.27`, без внешних зависимостей) и `main.go`:
      HTTP-сервер на `:8080`, `GET /healthz` → `200`, `POST /alerts` с
      проверкой `Authorization: Bearer <RELAY_TOKEN>` (constant-time, иначе
      `401`), конфиг из env (`MAX_BOT_TOKEN`, `MAX_CHAT_ID`, `RELAY_TOKEN`,
      `LISTEN_ADDR`, `MAX_API_URL`). Проверка: `cd
      k8s/monitoring/alert-delivery/max-relay && go vet ./...` без ошибок;
      `ls go.sum` — файла нет (только stdlib).
- [ ] 2.2 Реализовать в `main.go` разбор webhook Alertmanager v4
      (`alerts[].status/labels/annotations/startsAt/endsAt/generatorURL`),
      формирование plain-text сообщения (статус `FIRING`/`RESOLVED`,
      `alertname`, `severity`, `namespace`, `summary`, `description`,
      `startsAt`/`endsAt`, `generatorURL`), разбиение на сообщения ≤4000
      символов (первое содержит статус и `alertname`) и отправку в
      `POST {MAX_API_URL}/messages?chat_id=<MAX_CHAT_ID>` с заголовком
      `Authorization: <MAX_BOT_TOKEN>` и стандартной проверкой TLS; не-2xx
      ответ MAX → `502`. Проверка: юнит-тест `main_test.go` (запускается
      `go test ./...`) на разбиение строки в 9000 символов даёт ≥3 сообщения
      каждое ≤4000 символов, а тест с фейковым MAX-сервером проверяет
      `Authorization` без `Bearer` и код `502` при ошибке.
- [ ] 2.3 Создать `k8s/monitoring/alert-delivery/max-relay/build.sh`: сборка
      `GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags='-s
      -w'`, упаковка слоя (бинарник `/alert-max-relay` + PEM корневого CA в
      `/etc/ssl/certs/russian_trusted_root_ca.pem`), публикация
      `crane append --oci-empty-base --platform linux/amd64 --insecure -f
      layer.tar -t 192.168.88.210:5000/monitoring/alert-max-relay:v1.0.0` и
      печать `crane digest --insecure ...`. Проверка: запуск `./build.sh`
      завершается кодом 0; `crane digest --insecure
      192.168.88.210:5000/monitoring/alert-max-relay:v1.0.0` возвращает
      `sha256:...`, совпадающий с выводом скрипта.
- [ ] 2.4 Создать `k8s/monitoring/alert-delivery/manifests.yaml`: ConfigMap
      `alert-max-relay-ca` (PEM), Deployment `alert-max-relay` (1 реплика,
      образ `192.168.88.210:5000/monitoring/alert-max-relay:v1.0.0@sha256:<digest>`,
      `command: ["/alert-max-relay"]`, env из Secret `alert-max-relay-env`,
      `SSL_CERT_FILE`, `nodeSelector: nuc2`, requests 10m/16Mi, limits
      100m/64Mi, `runAsNonRoot`, `runAsUser: 65532`,
      `readOnlyRootFilesystem`, `drop: [ALL]`), Service `alert-max-relay`
      (`ClusterIP`, порт 8080). Применить `kubectl apply -f
      k8s/monitoring/alert-delivery/manifests.yaml`. Проверка: `kubectl -n
      monitoring get deploy alert-max-relay` — `1/1`; `kubectl -n monitoring
      port-forward svc/alert-max-relay 8080:8080 &` и `curl -s -o /dev/null -w
      '%{http_code}' localhost:8080/healthz` → `200`; `curl -s -o /dev/null -w
      '%{http_code}' -X POST localhost:8080/alerts -d '{}'` → `401`.

## 3. Основа: Telegram-релей (Cloudflare Worker) [US1]

- [ ] 3.1 Создать `k8s/monitoring/alert-delivery/tg-relay/worker.js` и
      `wrangler.toml` (`name = "tg-relay"`, `main = "worker.js"`,
      `compatibility_date = "2026-12-18"`, маршрут custom domain
      `tg-relay.rupreht.ru`): Worker разбирает путь
      `/bot<token>/<method>`, constant-time сравнивает токен с `RELAY_SECRET`
      (иначе `403`), проксирует запрос в
      `https://api.telegram.org/bot<TG_BOT_TOKEN>/<method>`, для `sendMessage`
      подменяет `chat_id` на `TG_CHAT_ID`; токены не логируются. Проверка:
      `node --check k8s/monitoring/alert-delivery/tg-relay/worker.js` без
      ошибок; `cd k8s/monitoring/alert-delivery/tg-relay && npx wrangler@4.176.0
      deploy --dry-run` завершается успешно.
- [ ] 3.2 Задать секреты Worker (`npx wrangler@4.176.0 secret put
      TG_BOT_TOKEN`, `TG_CHAT_ID`, `RELAY_SECRET` из
      `k8s/monitoring/alert-delivery/tg-relay/`) и выполнить `npx
      wrangler@4.176.0 deploy`. Проверка: `curl -s -o /dev/null -w '%{http_code}'
      -X POST https://tg-relay.rupreht.ru/botinvalid/sendMessage -H
      'Content-Type: application/json' -d '{"chat_id":1,"text":"x"}'` → `403`;
      `curl -s https://tg-relay.rupreht.ru/bot<RELAY_SECRET>/getMe | jq -r
      .ok` → `true`; тестовый `curl -s -X POST
      https://tg-relay.rupreht.ru/bot<RELAY_SECRET>/sendMessage -H
      'Content-Type: application/json' -d '{"chat_id":1,"text":"tg-relay
      smoke"}' | jq -r .ok` → `true`, сообщение пришло в чат дежурного.

## 4. Маршрутизация Alertmanager и секреты [US3][US4]

- [ ] 4.1 Создать Secret'ы в `monitoring` командами из README:
      `alertmanager-telegram` (`relay-token` = `RELAY_SECRET`, `chat-id` = `1`),
      `alertmanager-max` (`relay-token`), `alert-max-relay-env`
      (`max-bot-token`, `max-chat-id`, `relay-token`). Проверка: `kubectl -n
      monitoring get secrets alertmanager-telegram alertmanager-max
      alert-max-relay-env` — все три существуют; `rg -n 'bot_token:|TG_BOT_TOKEN:|
      MAX_BOT_TOKEN:' k8s/monitoring` находит только пути к файлам/placeholders,
      реальных значений нет.
- [ ] 4.2 Обновить `k8s/monitoring/kube-prometheus-stack-values.yaml`:
      `alertmanager.config` (global/inhibit_rules как дефолт чарта; route по
      умолчанию `alerts`, `Watchdog` → `null`, `group_by: [namespace]`,
      `group_wait: 30s`, `group_interval: 5m`, `repeat_interval: 12h`; receivers
      `null` и `alerts` с `telegram_configs` (`api_url:
      https://tg-relay.rupreht.ru`, `bot_token_file`/`chat_id_file` из
      `/etc/alertmanager/secrets/alertmanager-telegram/`, `send_resolved:
      true`) и `webhook_configs` (`url:
      http://alert-max-relay.monitoring.svc.cluster.local:8080/alerts`,
      `http_config.authorization` Bearer с `credentials_file:
      /etc/alertmanager/secrets/alertmanager-max/relay-token`,
      `send_resolved: true`); `alertmanagerSpec.secrets:
      [alertmanager-telegram, alertmanager-max]`). Проверка: `helm upgrade
      --install monitoring prometheus-community/kube-prometheus-stack --version
      96.8.1 --namespace monitoring -f
      k8s/monitoring/kube-prometheus-stack-values.yaml` без ошибок; `kubectl -n
      monitoring get secret
      alertmanager-monitoring-kube-prometheus-alertmanager-generated -o
      jsonpath='{.data.alertmanager\.yaml\.gz}' | base64 -d | gunzip | rg -n
      'receiver:|telegram_configs:|webhook_configs:|api_url:'` содержит обе
      интеграции, `api_url: https://tg-relay.rupreht.ru` и маршрут `Watchdog` в
      `null`-receiver.
- [ ] 4.3 Дождаться перезапуска/перечитывания Alertmanager и проверить
      готовность. Проверка: `kubectl -n monitoring rollout status
      statefulset/alertmanager-monitoring-kube-prometheus-alertmanager` — успех;
      `kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-alertmanager
      9093:9093 &` и `curl -s localhost:9093/-/ready` → `OK`; в `kubectl -n
      monitoring logs alertmanager-monitoring-kube-prometheus-alertmanager-0` нет
      ошибок парсинга конфига (`error loading config`).

## 5. Сценарии проверки [US1][US2][US3]

- [ ] 5.1 [US1][US2] Применить тестовое `PrometheusRule` из README (алерт
      `ObservabilitySmokeTestAlert`, `firing`), через 2–3 минуты проверить
      доставку в оба канала, затем удалить правило и дождаться `RESOLVED`.
      Проверка: `curl -s localhost:9093/metrics | rg
      'alertmanager_notifications_total\{integration="(telegram|webhook)"\}'` —
      оба счётчика выросли на ≥1, `alertmanager_notifications_failed_total` не
      растёт; сообщения с `ObservabilitySmokeTestAlert` есть в чатах Telegram и
      MAX (и `RESOLVED` после удаления правила).
- [ ] 5.2 [US1] Проверить негативный сценарий релея и независимость от
      блокировки Telegram. Проверка: `curl -s -o /dev/null -w '%{http_code}'
      -X POST https://tg-relay.rupreht.ru/botinvalid/sendMessage -d '{}'` →
      `403`; из пода `kubectl run tg-check --rm -i --restart=Never
      --image=busybox:1.38.0 -- sh -c 'wget -T 5 -O /dev/null
      https://api.telegram.org/; echo rc=$?'` → timeout (`rc=1`), при этом
      тестовый алерт из 5.1 доставлен в Telegram.
- [ ] 5.3 [US2] Проверить TLS MAX API по Russian Trusted Root CA. Проверка: из
      пода без CA `curl -sS https://platform-api2.max.ru/me` → `unable to get
      local issuer certificate`; из пода с CA из ConfigMap (`kubectl -n
      monitoring get cm alert-max-relay-ca -o
      jsonpath='{.data.ca\.pem}' > ca.pem`, `curl -sS --cacert ca.pem
      https://platform-api2.max.ru/me`) → `401 Unauthorized`; `rg -n
      'InsecureSkipVerify|-k' k8s/monitoring/alert-delivery/max-relay` —
      совпадений нет.
- [ ] 5.4 [US2] Проверить разбиение длинного алерта: отправить на
      `http://localhost:8080/alerts` (port-forward `svc/alert-max-relay`) JSON
      webhook Alertmanager с `annotations.description` на 9000 символов и
      `Authorization: Bearer <relay-token>`. Проверка: ответ `2xx`; в чате MAX
      пришло несколько сообщений, каждое ≤4000 символов, первое содержит
      `FIRING` и `alertname`.
- [ ] 5.5 [US3] Проверить `Watchdog`: в течение группового интервала смотреть
      `curl -s 'localhost:9093/api/v2/alerts?active=true' | jq -r
      '.[].labels.alertname' | sort -u` и чаты. Проверка: `Watchdog` есть в
      списке Alertmanager, но сообщений `Watchdog` в Telegram и MAX нет.

## 6. Доводка

- [ ] 6.1 Написать `k8s/monitoring/alert-delivery/README.md` по шаблону
      `.clinerules/IaC.md` (Файлы, Предварительные требования, Установка с
      порядком, Проверка с «Ожидаемо: …», Полезные параметры, Диагностика,
      Удаление/откат) и обновить `k8s/monitoring/README.md` (ссылка на
      компонент, диагностика: блокировка api.telegram.org, `401`/`403`
      релеев). Проверка: `rg -n '^## ' k8s/monitoring/alert-delivery/README.md`
      содержит обязательные разделы; в README и манифестах нет реальных
      токенов (`rg -n 'bot_token:|MAX_BOT_TOKEN=|TG_BOT_TOKEN=' k8s/monitoring`
      — только placeholders).
- [ ] 6.2 Обновить `docs/versions.md` (wrangler 4.176.0, `compatibility_date`,
      Go 1.27.5/`go 1.27`, дайджест `alert-max-relay`, Russian Trusted Root CA с
      отпечатком, `platform-api2.max.ru`, журнал проверок с датой) и
      `docs/plan.md` (строка наблюдаемости: доставка алертов Telegram-релей CF +
      MAX-релей; новых адресов в IP-плане нет). Проверка: `rg -n
      'alert-max-relay|tg-relay|Russian Trusted Root' docs/versions.md
      docs/plan.md` находит записи; `openspec validate
      alert-delivery-telegram-max --strict` проходит без ошибок.
- [ ] 6.3 Проверить идемпотентность: повторно применить `kubectl apply -f
      k8s/monitoring/alert-delivery/manifests.yaml`, выполнить `helm upgrade
      --install monitoring ... -f
      k8s/monitoring/kube-prometheus-stack-values.yaml` и `npx wrangler@4.176.0
      deploy`. Проверка: все команды завершаются кодом 0; `kubectl -n monitoring
      get pods -l app=alert-max-relay` — `Running`, `RESTARTS 0`; повторный
      деплой Worker не создаёт дублей маршрута.
- [ ] 6.4 Проверить откат по разделу «Откат» `design.md` (вернуть
      `alertmanager.config` с receiver `null` + `helm upgrade`, удалить манифест,
      Secret'ы и Worker; затем вернуть доставку по порядку применения). Если
      откат не выполнялся на живом кластере — зафиксировать причину в README.
      Проверка: после отката `alertmanager_notifications_total` не растёт; после
      возврата — растёт; результат и фактические выводы записаны в README.

## Workflow follow-up

- Заархивировать change (`openspec archive alert-delivery-telegram-max`) после
  закрытия Definition of Done и ревью; спека
  `openspec/specs/observability/centralized-telemetry/spec.md` обновится.

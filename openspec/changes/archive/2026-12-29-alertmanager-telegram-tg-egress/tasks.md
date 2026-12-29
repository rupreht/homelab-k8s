# Tasks: доставка алертов Alertmanager в Telegram через под-выход tg-egress (`alertmanager-telegram-tg-egress`)

## 1. Values Alertmanager

- [x] 1.1 В `k8s/monitoring/kube-prometheus-stack-values.yaml` вернуть
  `alertmanager.templateFiles.telegram.tmpl` (ограниченный шаблон
  `telegram.bounded.message`), receiver `alerts` с `telegram_configs`:
  `api_url: https://api.telegram.org`,
  `http_config: {enable_http2: false, proxy_url: http://tg-egress.tg-egress.svc.cluster.local:1080}`,
  `bot_token_file`/`chat_id_file` — ключи `bot-token`/`chat-id` Secret'а
  `alertmanager-telegram`; маршрут по умолчанию → `alerts`, `Watchdog` →
  `null` (receiver `null` остаётся); обновить шапку values. Проверка:
  `helm template monitoring images/onprem/assets/offline/charts/kube-prometheus-stack-96.8.1.tgz -n monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml | rg -n 'telegram_configs|proxy_url|api.telegram.org'` → есть совпадения.
- [x] 1.2 Вернуть `alertmanagerSpec.secrets: [alertmanager-telegram]` и
  обновить комментарий про Secret. Проверка: `helm template … | rg -n -B2 -A8 'kind: Alertmanager$' | rg -n 'alertmanager-telegram'` → совпадение.

## 2. Спеки и документация

- [x] 2.1 Дельта спеки `specs/observability/centralized-telemetry/spec.md`:
  заменить требование «Доставка уведомлений отключена» на «Доставка алертов в
  Telegram через под-выход tg-egress» и «Секрет канала уведомлений вне git»;
  обновить требование «Алерты и их маршрутизация в Alertmanager». Проверка:
  `openspec validate alertmanager-telegram-tg-egress --strict` → `is valid`.
- [x] 2.2 `k8s/monitoring/README.md`: схема, описание values, секреты,
  установка/проверка доставки (тестовое правило, метрики telegram, проверка
  через `tg-egress`), полезные параметры, диагностика, удаление/откат.
  Проверка: `rg -n 'tg-egress|telegram_configs|alertmanager-telegram' k8s/monitoring/README.md` → есть совпадения.
- [x] 2.3 `docs/plan.md` (строка Observability/«Что развёрнуто» и сводка) и
  `docs/versions.md` (запись журнала `29.12.2026` с командами и результатами).
  Проверка: `rg -n 'tg-egress|alertmanager-telegram' docs/plan.md docs/versions.md` → есть совпадения.

## 3. Живой кластер и проверка

- [x] 3.1 Создать Secret `monitoring/alertmanager-telegram` (ключи
  `bot-token` и `chat-id`, значения вне git). Проверка:
  `kubectl -n monitoring get secret alertmanager-telegram -o go-template='{{range $k,$v := .data}}{{$k}} {{end}}'` →
  `bot-token chat-id `.
- [x] 3.2 `helm -n monitoring upgrade --install monitoring
  images/onprem/assets/offline/charts/kube-prometheus-stack-96.8.1.tgz
  --version 96.8.1 --namespace monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml`
  и `kubectl -n monitoring rollout status
  sts/alertmanager-monitoring-kube-prometheus-alertmanager --timeout=180s` →
  `partitioned roll out complete`, оба пода `2/2 Running`. Проверка:
  `kubectl -n monitoring get secret alertmanager-monitoring-kube-prometheus-alertmanager-generated -o jsonpath='{.data.alertmanager\.yaml\.gz}' | base64 -d | gunzip | rg -n 'proxy_url|api_url|receiver:'` → `proxy_url: http://tg-egress.tg-egress.svc.cluster.local:1080`, `api_url: https://api.telegram.org`.
- [x] 3.3 Проверка доставки тестовым правилом `ObservabilitySmokeTestAlert`
  (из README): алерт появляется в Alertmanager, метрики
  `alertmanager_notifications_total{integration="telegram"}` и
  `alertmanager_notification_latency_seconds_count{integration="telegram"}`
  растут, все `alertmanager_notifications_failed_total{integration="telegram",reason=...}`
  = 0; правило удалить. Проверка:
  `curl -s localhost:<port-forward>/metrics | rg 'alertmanager_notifications_total\{integration="telegram"\}'` → значение ≥ 1.

## 4. Доводка

Выполнено 29.12.2026: Helm-ревизия 36 `deployed`, поды Alertmanager `2/2 Running`
(`nuc1`/`nuc2`), тестовый алерт доставлен через `tg-egress`
(`alertmanager_notifications_total{integration="telegram"} 1`, `failed_total`
все `0`), Secret содержит `bot-token` и `chat-id`.

- [x] 4.1 `openspec validate --all --strict` → `0 failed`; архивировать change
  (`openspec archive alertmanager-telegram-tg-egress --yes`) и убедиться, что
  канон `openspec/specs/observability/centralized-telemetry/spec.md` обновлён.
- [x] 4.2 Коммит в ветку `feat/alertmanager-telegram-tg-egress`, PR в `main`
  (без прямого коммита в `main`); в описании — команды проверки и результаты.

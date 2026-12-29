# Design: доставка алертов Alertmanager в Telegram через под-выход tg-egress

## Контекст

См. proposal.md — Why. Состояние на 29.12.2026:

- `monitoring`: kube-prometheus-stack 96.8.1 (ревизия 35, `deployed`),
  Alertmanager v0.35.1 — 2 реплики (`nuc1`/`nuc2`), receiver `null`
  (change `remove-alertmanager-telegram`), Secret `alertmanager-telegram`
  удалён, Cloudflare Worker `tg-relay` удалён.
- `tg-egress` (namespace `tg-egress`, репозиторий raspisatr, change
  `92-tg-egress`, `93-tg-egress-namespace`): Deployment/Service `tg-egress` +
  CronJob `tg-egress-refresh`; mixed-прокси sing-box на
  `tg-egress.tg-egress.svc.cluster.local:1080` (HTTP + SOCKS5), VPN-подписка
  в Secret'ах вне git; CiliumNetworkPolicy `raspisatr-tg-egress` открывает
  1080 подам `api`/`bot-telegram` (dev-raspisatr) и подам Alertmanager
  (`monitoring`, метка `app.kubernetes.io/name: alertmanager`).
- `api.telegram.org` из кластера напрямую недоступен (TCP-блокировка
  провайдера), через `tg-egress` — доступен (проверено: HTTP 302 /
  `getMe`).
- Telegram-бот `RuprechtHomeBot` (токен совпадает с `TELEGRAM_BOT_TOKEN`
  dev-стенда raspisatr) и чат дежурного (`chat_id` = `128040596`) известны
  оператору; токен в git не хранится.

## Goals / Non-Goals

**Goals:**

- вернуть доставку алертов в Telegram без внешнего релея: Alertmanager →
  `api.telegram.org` через HTTP-прокси `tg-egress`;
- сохранить ограниченный шаблон сообщения и маршрутизацию `Watchdog` → `null`;
- секрет канала (токен, chat id) — только в кластере, вне git;
- идемпотентное применение (`kubectl create secret … --dry-run=client -o yaml
  | kubectl apply -f -`, `helm upgrade --install`) и понятный откат.

**Non-Goals:**

- восстановление Cloudflare Worker `tg-relay` и dead-man switch на Durable
  Object (heartbeat);
- замена Telegram-бота на отдельного deploy-бота (используется существующий
  токен, документация фиксирует это только как placeholder);
- правка raspisatr (`deploy/k8s`, namespace `tg-egress`) — доступ Alertmanager
  к прокси уже открыт в CiliumNetworkPolicy репозитория raspisatr.

## Decisions

### D1. Telegram через `telegram_configs` + `http_config.proxy_url`

Alertmanager v0.35.1 поддерживает `telegram_configs.http_config.proxy_url`
(Go `http.Transport` с `CONNECT` через HTTP-прокси). Целевой конфиг:

- `receivers`: `alerts` с `telegram_configs`:
  - `api_url: https://api.telegram.org`;
  - `bot_token_file: /etc/alertmanager/secrets/alertmanager-telegram/bot-token`;
  - `chat_id_file: /etc/alertmanager/secrets/alertmanager-telegram/chat-id`;
  - `parse_mode: HTML`, `send_resolved: true`, ограниченный шаблон
    `{{ template "telegram.bounded.message" . }}`;
  - `http_config`: `enable_http2: false`, `proxy_url:
    http://tg-egress.tg-egress.svc.cluster.local:1080`;
- `route.receiver: alerts`, `Watchdog` → receiver `null`;
- `templateFiles.telegram.tmpl` — прежний ограниченный шаблон (до 5 firing +
  5 resolved, лимит Telegram 4096 символов);
- `alertmanagerSpec.secrets: [alertmanager-telegram]`.

Почему не `tg-relay`: релей удалён (Cloudflare Worker и домен сняты), а
под-выход `tg-egress` уже работает и даёт прямой доступ к Telegram. Почему не
`api_url` через реверс-прокси: лишний компонент; `proxy_url` делает стандартный
транспорт.

### D2. Секрет `monitoring/alertmanager-telegram`

Ключи `bot-token` (токен бота) и `chat-id` (id чата дежурного) создаются
вручную, в git не хранятся (ADR-0018, принцип «секретов в git нет»):

```bash
kubectl -n monitoring create secret generic alertmanager-telegram \
  --from-literal=bot-token='<ТОКЕН БОТА>' \
  --from-literal=chat-id='<CHAT_ID ДЕЖУРНОГО>' \
  --dry-run=client -o yaml | kubectl apply -f -
```

Секрет монтируется prometheus-operator в
`/etc/alertmanager/secrets/alertmanager-telegram/<ключ>`; файлы читаются
штатным `bot_token_file`/`chat_id_file`.

### D3. Привязка к сети и namespace

Alertmanager в `monitoring` ходит в `tg-egress.tg-egress.svc.cluster.local:1080`;
CiliumNetworkPolicy `raspisatr-tg-egress` (namespace `tg-egress`, raspisatr
`deploy/k8s/network-policy.yaml`) разрешает ingress на 1080 для подов с
метками `k8s:io.kubernetes.pod.namespace: monitoring` и
`app.kubernetes.io/name: alertmanager` (плюс `api`/`bot-telegram` из
`dev-raspisatr` и пробы kubelet). В `monitoring` своих NetworkPolicy нет —
egress Alertmanager не ограничен.

### D4. Порядок применения и откат

Порядок:

1. Secret `monitoring/alertmanager-telegram` (обязателен до `helm upgrade`, иначе
   Alertmanager не смонтирует его и не стартует).
2. `helm -n monitoring upgrade --install monitoring prometheus-community/kube-prometheus-stack
   --version 96.8.1 --namespace monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml`
   (в закрытом контуре — локальный `images/onprem/assets/offline/charts/kube-prometheus-stack-96.8.1.tgz`).
3. `kubectl -n monitoring rollout status sts/alertmanager-monitoring-kube-prometheus-alertmanager`.
4. Проверка: сгенерированный конфиг (`...-generated`), `spec.secrets`,
   тестовое правило `ObservabilitySmokeTestAlert`, метрики
   `alertmanager_notifications_total{integration="telegram"}` > 0 и
   `failed_total` = 0.

Откат:

1. `helm upgrade` со значениями из git до change'а (receiver `null` и
   `spec.secrets` пуст без доставки) — Alertmanager перестаёт слать в Telegram;
2. `kubectl -n monitoring delete secret alertmanager-telegram --ignore-not-found`.

Остаётся после отката: Secret (если не удалён) и PVC Alertmanager; метки/тома
не затрагиваются.

### D5. Риски

- **Блокировка/недоступность `tg-egress`** — уведомления не доставляются,
  растёт `alertmanager_notifications_failed_total`; алерты остаются в UI/API
  Alertmanager и Grafana. Проверка — метрики и `kubectl -n tg-egress get pods`.
- **Неверный токен/chat_id** — `authError`/`requestError` в
  `alertmanager_notifications_failed_total{integration="telegram"}`; лечится
  обновлением Secret и `rollout restart sts/alertmanager...`.
- **Кворум etcd / TopoLVM** — change не трогает ноды, PVC и кластерные
  компоненты; `helm upgrade` обновляет StatefulSet Alertmanager по одному поду
  (`podManagementPolicy: Parallel`, anti-affinity hard), обе реплики на разных
  нодах.

## Проверка принципов проекта

- секреты вне git — да (D2);
- идемпотентность — да (`create secret --dry-run=client | apply`, `helm upgrade
  --install`);
- пины версий — не меняются (kube-prometheus-stack 96.8.1, Alertmanager
  v0.35.1-distroless, образы в `images.list`);
- закрытый контур — новых образов/чартов нет; используется локальный tgz чарта;
- топология «не выводить две ноды» — изменение не затрагивает ноды/кворум.

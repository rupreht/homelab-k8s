# Proposal: удаление Telegram-доставки алертов (`remove-alertmanager-telegram`)

## Why

Канал уведомлений Alertmanager → Telegram (`tg-relay` на Cloudflare + Secret
`monitoring/alertmanager-telegram` + `telegram_configs`/`heartbeat` в values
чарта) снимается с эксплуатации по решению оператора (29.12.2026): доставка
в Telegram больше не нужна, алерты достаточно смотреть в UI/API Alertmanager
(`https://alertmanager.homelab.lan`) и в Grafana. Контур состоял из внешнего
компонента (Cloudflare Worker `tg-relay`, домен `tg-relay.rupreht.ru`, Durable
Object `Heartbeat`), ручного Secret'а в кластере и конфигурации Alertmanager
(`telegram_configs`, receiver `heartbeat`, шаблон `telegram.bounded.message`,
`alertmanagerSpec.secrets`). Держать его в репозитории, спеках и кластере —
значит сопровождать неиспользуемый внешний сервис и ручной секрет, а
документация/спеки противоречат фактическому состоянию.

## What Changes

- **Удалён** каталог `k8s/monitoring/alert-delivery/` целиком: Cloudflare
  Worker (`tg-relay/worker.js`, `worker.test.mjs`, `wrangler.toml`) и его
  README.
- **Alertmanager без доставки**: в `k8s/monitoring/kube-prometheus-stack-values.yaml`
  из `alertmanager.config` убраны `telegram_configs`, receiver `heartbeat`
  (webhook `/heartbeat`, Bearer `relay-token`), маршрут `Watchdog` и
  `templateFiles.telegram.tmpl`; из `alertmanagerSpec` убран `secrets`
  (`alertmanager-telegram`). Конфиг приведён к дефолту чарта: receiver
  `null` без интеграций, маршрут `Watchdog` → `null`, `inhibit_rules` и
  интервалы группировки сохранены.
- **Спеки**: из `observability/centralized-telemetry` удалены требования
  Telegram-доставки, маршрутизации в Telegram, секретов канала и пинов релея;
  требование к маршрутизации алертов переформулировано на receiver-заглушку
  `null`. Из `observability/alerting-resilience` удалены требования внешнего
  dead-man switch и защиты heartbeat-эндпоинта, а требования о живучести
  доставки/реплик переформулированы без Telegram (алерт виден в Alertmanager
  API/UI). `## Purpose` в каноне и дельты незаархивированных changes, которые
  упоминают Telegram-доставку, очищены от неё.
- **Документация**: `k8s/monitoring/README.md` (схема, «Файлы»,
  «Предварительные требования», «Установка», «Проверка», «Полезные параметры»,
  «Диагностика», «Удаление») и `docs/plan.md` — упоминания Telegram-доставки и
  релея удалены; `docs/versions.md` — новая запись журнала и удаление пина
  `tg-relay` из реестра (исторические записи остаются).
- **Комментарии шапок правил алертов** (`k8s/monitoring/*-alerts.yaml`,
  `k8s/hw-monitoring/hw-alerts.yaml`) — путь доставки описывается как
  «VMAlert → Alertmanager» без Telegram.
- **Живой кластер и Cloudflare**: `helm upgrade` kube-prometheus-stack с новыми
  values (Alertmanager перестаёт монтировать Secret), затем удаление Secret
  `monitoring/alertmanager-telegram`; удаление Cloudflare Worker `tg-relay`
  (`wrangler delete` — снимает Worker, custom domain `tg-relay.rupreht.ru` и
  Durable Object `Heartbeat`).

## Capabilities

### New Capabilities

<!-- нет -->

### Modified Capabilities

- `observability/centralized-telemetry`: удалены требования Telegram-доставки
  через релей, маршрутизации в Telegram, секретов канала и пинов релея;
  изменены требования к маршрутизации алертов (receiver-заглушка `null`),
  сценарий kube-proxy и формулировки без Telegram.
- `observability/alerting-resilience`: удалены требования внешнего dead-man
  switch и защиты heartbeat-эндпоинта; удалены упоминания Telegram из
  требований о живучести оценки правил и реплик Alertmanager.

## Impact

- затрагиваемые пути репозитория: `k8s/monitoring/alert-delivery/` (удаляется),
  `k8s/monitoring/kube-prometheus-stack-values.yaml`, `k8s/monitoring/README.md`,
  `k8s/monitoring/*-alerts.yaml`, `k8s/hw-monitoring/hw-alerts.yaml`,
  `docs/plan.md`, `docs/versions.md`, `openspec/specs/observability/*`,
  `openspec/changes/remove-alertmanager-telegram/`.
- живой кластер: `helm -n monitoring upgrade --install monitoring` (values
  `k8s/monitoring/kube-prometheus-stack-values.yaml`) — Alertmanager перестаёт
  монтировать Secret `alertmanager-telegram`; после успешного выката Secret
  `monitoring/alertmanager-telegram` удаляется. Поды Alertmanager
  перезапускаются; PVC, `replicas: 2`, anti-affinity, `inhibit_rules` и
  маршрутизация `Watchdog` → `null` не меняются.
- внешние эффекты: Cloudflare Worker `tg-relay` и custom domain
  `tg-relay.rupreht.ru` удаляются (`wrangler delete`); DNS-запись и Durable
  Object `Heartbeat` уходят вместе с Worker. Порты, LB-IP, LAN DNS и MikroTik
  не меняются.
- доступ: доставка алертов в Telegram прекращается — алерты остаются в
  Alertmanager UI/API (`https://alertmanager.homelab.lan`) и Grafana.
- пины: пин `wrangler@4.176.0` (Cloudflare Worker) уходит из реестра
  `docs/versions.md`, новых пинов нет.

## Вне области

- Новый канал уведомлений (MAX, e-mail, webhook и т. п.) — отдельный change:
  сейчас доставка отключена (receiver-заглушка `null`).
- Архивные changes (`openspec/changes/archive/`) и исторические записи
  `docs/versions.md` — не правятся (история решений).
- Telegram-транспорт приложения raspisatr (`k8s/raspisatr/`,
  `apps/raspisatr/`) — другой компонент, не относится к Alertmanager.
- Правки `proposal.md`/`design.md`/`tasks.md` других незаархивированных
  changes: их тексты — контекст своего времени; в них меняются только
  дельты спек, которые иначе вернули бы удалённые Telegram-требования в канон.
- История git и удаление коммитов, где Telegram-доставка добавлялась.

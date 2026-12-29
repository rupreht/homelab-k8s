# Proposal: доставка алертов Alertmanager в Telegram через под-выход tg-egress (`alertmanager-telegram-tg-egress`)

## Why

После change'а `remove-alertmanager-telegram` (29.12.2026) внешняя доставка
алертов отключена: Alertmanager отправляет всё в receiver-заглушку `null`,
алерты видны только в UI/API Alertmanager и Grafana. При этом в кластере
появился рабочий VPN-выход в Telegram — под-выход `tg-egress` (namespace
`tg-egress`), через который `api` и `bot-telegram` уже ходят в
`api.telegram.org` (change `92-tg-egress`, `93-tg-egress-namespace`
репозитория raspisatr). Прямой egress на Telegram из кластера заблокирован
провайдером, поэтому раньше доставку делал внешний Cloudflare Worker `tg-relay`,
который снят с эксплуатации. Оператор просит вернуть уведомления о сработавших
алертах в Telegram, используя существующий под-выход `tg-egress` вместо
внешнего релея.

## What Changes

- **Alertmanager снова доставляет алерты в Telegram**: в
  `k8s/monitoring/kube-prometheus-stack-values.yaml` возвращаются
  `templateFiles.telegram.tmpl` (ограниченный шаблон
  `telegram.bounded.message`), receiver `alerts` с `telegram_configs`
  (`api_url: https://api.telegram.org`, `http_config.proxy_url:
  http://tg-egress.tg-egress.svc.cluster.local:1080`, файлы
  `bot-token`/`chat-id` из Secret `alertmanager-telegram`), маршрут по
  умолчанию в `alerts` и `alertmanagerSpec.secrets: [alertmanager-telegram]`.
  `Watchdog` остаётся в receiver `null` (в чат не шлётся), `inhibit_rules`,
  группировка и интервалы — как в дефолте чарта.
- **Секрет вне git**: Secret `monitoring/alertmanager-telegram` с ключами
  `bot-token` (токен Telegram-бота) и `chat-id` (чат дежурного) создаётся
  оператором вручную (ADR-0018); в git — только команда создания и
  placeholder'ы.
- **Спеки**: в `observability/centralized-telemetry` требование «Доставка
  уведомлений отключена (receiver-заглушка `null`)» заменяется требованиями
  «Доставка алертов в Telegram через под-выход tg-egress» и «Секрет канала
  уведомлений вне git»; требование «Алерты и их маршрутизация в Telegram»
  переформулировано.
- **Документация**: `k8s/monitoring/README.md` (схема, values, установка,
  проверка доставки, полезные параметры, секреты, диагностика, удаление),
  `docs/plan.md`, `docs/versions.md` (запись журнала `29.12.2026`).
- **Живой кластер**: Secret `monitoring/alertmanager-telegram` создаётся
  вручную; выполняется `helm upgrade --install monitoring` (Alertmanager
  перезапускается, монтирует Secret); доставка проверяется тестовым правилом
  и метриками `alertmanager_notifications_{total,failed_total}{integration="telegram"}`.

## Capabilities

### New Capabilities

<!-- нет -->

### Modified Capabilities

- `observability/centralized-telemetry`: требование «Доставка уведомлений
  отключена» заменено требованием доставки алертов в Telegram через
  под-выход `tg-egress` и требованием хранения секрета канала вне git;
  требование «Алерты и их маршрутизация в Alertmanager» описывает доставку
  в Telegram через `tg-egress`.

## Impact

- затрагиваемые пути репозитория: `k8s/monitoring/kube-prometheus-stack-values.yaml`,
  `k8s/monitoring/README.md`, `docs/plan.md`, `docs/versions.md`,
  `openspec/specs/observability/centralized-telemetry/spec.md`,
  `openspec/changes/alertmanager-telegram-tg-egress/`.
- живой кластер: `monitoring` — Secret `alertmanager-telegram` (`bot-token`,
  `chat-id`), `helm -n monitoring upgrade --install monitoring`; поды
  Alertmanager перезапускаются; PVC, `replicas: 2`, anti-affinity и
  `inhibit_rules` не меняются.
- сеть: Alertmanager в `monitoring` ходит на `1080` под-выхода `tg-egress`
  (namespace `tg-egress`) — доступ открыт CiliumNetworkPolicy
  `raspisatr-tg-egress` в репозитории raspisatr (`deploy/k8s/network-policy.yaml`).
- внешние эффекты: сообщения алертов приходят в Telegram-чат дежурного через
  VPN-туннель `tg-egress`; Cloudflare-релей не восстанавливается.

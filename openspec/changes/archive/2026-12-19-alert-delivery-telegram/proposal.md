# Proposal

## Why

Алерты kube-prometheus-stack сейчас никуда не доставляются: Alertmanager в
namespace `monitoring` имеет единственный receiver `null`, и дежурный не узнаёт
о срабатывании правил. Прямой egress из кластера и LAN на
`https://api.telegram.org` заблокирован провайдером на уровне подсетей Telegram
(TCP 443/80 — timeout), поэтому обычная настройка Telegram-ресивера Alertmanager
не приведёт к доставке. Cloudflare при этом доступен из кластера (используется
для DNS-01 cert-manager), что позволяет проложить рабочий канал доставки без
VPN и без послабления сетевых ограничений. Доставка в MAX отложена до
отдельного change (первый этап — только Telegram).

## What Changes

- Маршрутизация алертов Alertmanager: вместо `null` — receiver с Telegram-каналом,
  работающий через релей Cloudflare; существующие правила алертов, группировка и
  инхибиторы сохраняют поведение, `Watchdog` остаётся в `null`.
- Релей на Cloudflare Worker (доступен из кластера): принимает запросы
  Alertmanager в формате Telegram Bot API по HTTPS на кастомном домене зоны
  `rupreht.ru`, проверяет relay-токен и отправляет сообщения в
  `api.telegram.org` с реальным токеном бота и chat id из секретов Worker.
- Секреты канала (токен бота, chat id, relay-токен) — только в Cloudflare
  secrets и Kubernetes Secret; в git — placeholders и команды создания.
- Эксплуатационная документация компонента, пины версий (wrangler,
  compatibility_date) и обновление текущего состояния в `docs/plan.md` и
  `docs/versions.md`.

## Capabilities

### New Capabilities

<!-- нет: доставка алертов относится к существующей наблюдаемости -->

### Modified Capabilities

- `observability/centralized-telemetry`: требование «Алерты и их маршрутизация в
  Alertmanager» расширяется до фактической доставки в Telegram через релей
  Cloudflare; добавляются требования к релею, секретам и воспроизводимости
  релея.

## Вне области

- Доставка алертов в MAX и любой второй канал (отложено до отдельного change).
- Маршрутизация и эскалация по severity/дежурствам, интерактивные кнопки и
  команды ботов, управление ботами из кластера.
- Замена или обход блокировки для других сервисов; VPN/туннели egress,
  изменение MikroTik NAT/firewall и публикация Grafana в WAN.
- Уведомления из Grafana (unified alerting), кастомные шаблоны сообщений,
  история уведомлений, автоматическая ротация токенов.

## Impact

- `k8s/monitoring/` — изменение конфигурации Alertmanager (values
  kube-prometheus-stack) и новый каталог релея Telegram (Cloudflare Worker:
  `worker.js`, `wrangler.toml`, тест, README компонента по шаблону
  `.clinerules/IaC.md`).
- `docs/plan.md`, `docs/versions.md` — текущее состояние Observability и пины
  (wrangler, compatibility_date Worker).
- Внешние эффекты: кастомный домен Worker в зоне Cloudflare `rupreht.ru`
  (`tg-relay.rupreht.ru`, TLS Cloudflare), секреты Cloudflare Worker;
  исходящий HTTPS из кластера на Cloudflare. Новых LB-IP, портов в LAN/WAN и
  правил MikroTik нет; прямой egress на `api.telegram.org` не требуется.
- Секрет `monitoring/alertmanager-telegram` (создаётся вручную, в git не
  коммитится).

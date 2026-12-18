# Proposal

## Why

Алерты kube-prometheus-stack сейчас никуда не доставляются: Alertmanager в
namespace `monitoring` имеет единственный receiver `null`, и дежурный не узнаёт
о срабатывании правил. Прямой egress из кластера и LAN на
`https://api.telegram.org` заблокирован провайдером на уровне подсетей Telegram
(TCP 443/80 — timeout), поэтому обычная настройка Telegram-ресивера Alertmanager
не приведёт к доставке. При этом из кластера доступны Cloudflare (есть в
контуре для DNS-01 cert-manager) и MAX Bot API (`platform-api2.max.ru`), что
позволяет проложить два рабочих канала доставки без VPN и без послабления
сетевых ограничений.

## What Changes

- Маршрутизация алертов Alertmanager: вместо `null` — доставка в два канала
  (Telegram и MAX) с подавлением `Watchdog`; существующие правила алертов и
  инхибиторы сохраняют поведение.
- Канал Telegram: прозрачный релей на Cloudflare Worker (доступен из кластера),
  который принимает запросы Alertmanager в формате Telegram Bot API и отправляет
  их в `api.telegram.org`, подставляя токен бота и chat id из секретов Worker.
- Канал MAX: внутрикластерный сервис-транслятор, принимающий webhook
  Alertmanager и отправляющий сообщение в MAX Bot API; TLS-доверие к
  `platform-api2.max.ru` через Russian Trusted Root CA.
- Секреты обоих каналов (токены ботов, chat id, relay-токены) — только в
  Kubernetes Secret и secret-переменных Worker; в git — placeholders и команды
  создания.
- Эксплуатационная документация компонента, пины версий/дайджесты и обновление
  текущего состояния в `docs/plan.md`.

## Capabilities

### New Capabilities

<!-- нет: доставка алертов относится к существующей наблюдаемости -->

### Modified Capabilities

- `observability/centralized-telemetry`: требование «Алерты и их маршрутизация в
  Alertmanager» расширяется до фактической доставки в Telegram и MAX;
  добавляются требования к релейным каналам, неразглашению секретов и поставке
  в закрытом контуре.

## Вне области

- Маршрутизация и эскалация по severity/дежурствам, дедупликация в мессенджерах
  сверх штатной группировки Alertmanager, интерактивные кнопки и команды ботов.
- Замена или обход блокировки для других сервисов; VPN/туннели egress,
  изменение MikroTik NAT/firewall и публикация Grafana в WAN.
- Уведомления из Grafana (unified alerting) и хранение истории уведомлений.
- Автоматическая ротация токенов ботов и секретов.

## Impact

- `k8s/monitoring/` — изменение конфигурации Alertmanager (values
  kube-prometheus-stack) и новый каталог релейной доставки (Cloudflare Worker
  `tg-relay`, внутрикластерный `max-relay`: исходник, манифест, скрипт сборки,
  README, публичный корневой сертификат Russian Trusted Root CA).
- `docs/plan.md`, `docs/versions.md` — текущее состояние Observability и пины
  (дайджест образа `max-relay`, версия wrangler/compatibility_date Worker).
- Внешние эффекты: кастомный домен Worker в зоне Cloudflare `rupreht.ru`
  (TLS Cloudflare), секреты Cloudflare Worker; исходящие HTTPS из кластера на
  Cloudflare и `platform-api2.max.ru`. Новых LB-IP, портов в LAN/WAN и правил
  MikroTik нет.
- Образа `max-relay` нет в апстрим-реестрах: он собирается из исходников
  репозитория и публикуется в приватный registry `192.168.88.210:5000`; путь
  поставки в закрытом контуре фиксируется в README и `docs/versions.md`.

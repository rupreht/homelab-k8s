# Design

## Context

См. `proposal.md` («Why»). Текущее состояние и ограничения, определяющие решение
(проверено 19.12.2026):

- Alertmanager `v0.35.1-distroless` (kube-prometheus-stack 96.8.1), 1 реплика на
  `nuc1`, PVC 1Gi; сгенерированный конфиг — единственный receiver `null`
  (`route.receiver: null`, маршрут `Watchdog` → `null`). Чарт берёт конфиг из
  `alertmanager.config` целиком (заменяет дефолтный, а не мержит), секреты
  монтирует через `alertmanagerSpec.secrets` в `/etc/alertmanager/secrets/<имя>`.
- Из кластера и LAN DNS работает, но подсети Telegram (`149.154.0.0/16` и IPv6
  `2001:67c:4e8::/48`) блокируются провайдером: TCP 80/443 — timeout с пода и
  с LAN-хоста; `api.cloudflare.com`, `www.google.com`, `example.com` (Cloudflare)
  — доступны.
- Alertmanager v0.35.1 поддерживает `telegram_configs` с `api_url`,
  `bot_token_file`, `chat_id_file`, `parse_mode` (по умолчанию `HTML`) — см.
  docs/configuration.md тега v0.35.1. Telegram-интеграция использует telebot:
  при инициализации клиента вызывает `getMe`, затем `sendMessage` (POST JSON) на
  `{api_url}/bot<token>/<method>`.
- Закрытый контур: секреты в git не хранятся; новый релей выбран внешним
  (Cloudflare), т.к. прямой egress на Telegram заблокирован (см. «Учёт
  сложности»). Доставка в MAX отложена до отдельного change.

## Goals / Non-Goals

**Goals:**

- Доставка всех алертов (кроме `Watchdog`) в Telegram-чат дежурного без прямого
  egress на `api.telegram.org` и без изменений MikroTik/сети.
- Нативный для Alertmanager формат, ретраи и `send_resolved`.
- Секреты вне git; воспроизводимый и идемпотентный деплой релея.

**Non-Goals:**

- Второй канал (MAX) — отдельный change.
- Кастомные шаблоны сообщений, кнопки/команды ботов, ротация токенов.
- Метрики/алерты самого релея, HA релея.

## Decisions

### D1. Alertmanager: receiver с Telegram-интеграцией через релей

Receiver `alerts` содержит одну интеграцию `telegram_configs`:
`send_resolved: true`, `api_url: https://tg-relay.rupreht.ru`, `parse_mode:
HTML`, `bot_token_file` и `chat_id_file` из Secret `alertmanager-telegram`
(`/etc/alertmanager/secrets/alertmanager-telegram/relay-token` и `.../chat-id`).
В `http_config` задано `enable_http2: false`: проверено 19.12.2026 — HTTP/2-поток
ответа Cloudflare на `tg-relay.rupreht.ru` не закрывается (тело приходит,
клиент висит до таймаута), Alertmanager получает `http2: client connection
lost`; HTTP/1.1 стабилен (~0,3 с на запрос).
`bot_token` — relay-токен (совпадает с `RELAY_SECRET` Worker), реальный токен
бота в кластер не попадает; `chat_id_file` — placeholder `1` (Worker всё равно
подменяет получателя на `TG_CHAT_ID`).

Маршрут по умолчанию → `alerts`, `Watchdog` → `null`; `group_by: [namespace]`,
`group_wait: 30s`, `group_interval: 5m`, `repeat_interval: 12h` и
`inhibit_rules` — как в дефолтном конфиге чарта.

Почему так: Alertmanager сам форматирует, обрезает по лимиту Telegram и ретраит
доставку; меняется только транспорт (`api_url`) и место хранения секретов.
Альтернативы: (а) webhook Alertmanager → Worker с собственной логикой
форматирования — отвергнут, теряются нативные шаблоны и `send_resolved`;
(б) egress-VPN/туннель для всего кластера — тяжело и меняет сеть.

### D2. Telegram: Cloudflare Worker `tg-relay`

Worker на кастомном домене `tg-relay.rupreht.ru` в зоне `rupreht.ru`
(`custom_domain: true`, TLS Cloudflare, `workers_dev = false`). Контракт:
- `POST|GET /bot<RELAY_SECRET>/<method>` — constant-time сравнение токена из
  пути с `RELAY_SECRET`, иначе `403`; неизвестный путь → `404`; нет env →
  `500`;
- проксирует запрос в `https://api.telegram.org/bot<TG_BOT_TOKEN>/<method>`;
  для `sendMessage` разбирает JSON, подменяет `chat_id` на `TG_CHAT_ID`
  (число) и отправляет остальные поля (`text`, `parse_mode`,
  `disable_notification` и т. п.) как есть; `getMe` и прочие методы
  проксируются без изменений; для HTTP/2-клиентов ответ может не завершаться —
  Alertmanager ходит по HTTP/1.1 (`enable_http2: false`);
- ответ Telegram возвращается с тем же статусом и телом; ошибка сети до
  Telegram → `502`; токены не логируются.

Почему кастомный домен, а не `*.workers.dev`: зона `rupreht.ru` уже
используется (DNS-01 cert-manager), домен на том же проксированном Cloudflare
тракте, который из кластера доступен; `workers.dev` в РФ нестабилен. Пины:
`wrangler@4.176.0` (`npm view wrangler version` на 19.12.2026),
`compatibility_date = "2026-12-18"` в `wrangler.toml`.

### D3. Файлы и размещение

- `k8s/monitoring/alert-delivery/tg-relay/worker.js` — код Worker;
- `k8s/monitoring/alert-delivery/tg-relay/wrangler.toml` — конфиг Worker
  (`name`, `main`, `compatibility_date`, custom domain);
- `k8s/monitoring/alert-delivery/tg-relay/worker.test.mjs` — юнит-тесты Worker
  (`node --test`, без внешних зависимостей, с моком `fetch`);
- `k8s/monitoring/alert-delivery/README.md` — README компонента по шаблону
  `.clinerules/IaC.md`;
- `k8s/monitoring/kube-prometheus-stack-values.yaml` — `alertmanager.config`
  (полный конфиг с receiver `alerts`) и `alertmanagerSpec.secrets:
  [alertmanager-telegram]`;
- `k8s/monitoring/README.md` — ссылка на компонент и обновлённая диагностика;
- `docs/versions.md`, `docs/plan.md` — пины и текущее состояние.

### D4. Подготовка Cloudflare (оператор)

Существующий `cloudflare-api-token` в `cert-manager` не подходит: он scoped
только на `Zone → DNS:Edit` для DNS-01 и не даёт прав на Workers; расширять его
не нужно (принцип наименьших привилегий). Предусловия: аккаунт Cloudflare с
зоной `rupreht.ru` (Dashboard → Websites → `rupreht.ru`, `Active`); Workers
включены (free plan достаточно — один Worker без KV/D1/R2); Node ≥ 20 и `npx`.

**Вариант A — интерактивный вход (локальная машина оператора):**

1. `cd k8s/monitoring/alert-delivery/tg-relay`
2. `npx wrangler@4.176.0 login` — открывает браузер, `Allow`;
   `npx wrangler@4.176.0 whoami` → email, Account ID, «You are logged in».
   OAuth-токен wrangler хранит локально (`~/.wrangler` / конфиг ОС), в git не
   попадает.
3. Секреты Worker (значения из менеджера секретов, в git не попадают):
   `npx wrangler@4.176.0 secret put TG_BOT_TOKEN`,
   `npx wrangler@4.176.0 secret put TG_CHAT_ID`,
   `RELAY_SECRET="$(openssl rand -hex 24)"; printf '%s' "$RELAY_SECRET" | npx
   wrangler@4.176.0 secret put RELAY_SECRET` (значение `RELAY_SECRET` сохранить
   — оно же `relay-token` в Kubernetes Secret `alertmanager-telegram`).
4. `npx wrangler@4.176.0 deploy` — создаёт Worker `tg-relay` и custom domain
   `tg-relay.rupreht.ru` (DNS-запись proxied + сертификат CF).

**Вариант B — API-токен (неинтерактивно):**

1. Dashboard → My Profile → API Tokens → Create Token → Custom token:
   Account → **Workers Scripts → Edit**; Account → **Account Settings → Read**
   (для `whoami`/Account ID); Zone (`rupreht.ru`) → **Workers Routes → Edit**,
   **DNS → Edit**, **Zone → Read** (либо шаблон «Edit Cloudflare Workers» +
   добавить Zone DNS Edit и Zone Read).
2. `export CLOUDFLARE_API_TOKEN=...`, `export CLOUDFLARE_ACCOUNT_ID=...`
   (не в git), проверить `npx wrangler@4.176.0 whoami`.
3. Далее шаги 3–4 варианта A — wrangler читает env-переменные автоматически.

### D5. Секреты и Kubernetes Secret

`kubectl -n monitoring create secret generic alertmanager-telegram
--from-literal=relay-token="$RELAY_SECRET" --from-literal=chat-id=1`
(`chat-id` — placeholder, Worker подменяет получателя; реальный chat id
хранится только в `TG_CHAT_ID` Worker). Секрет монтируется Alertmanager'ом через
`alertmanagerSpec.secrets`; при обновлении values Alertmanager перечитывает
конфиг через config-reloader. В git — только команды и placeholders.

## Целевая среда

Кластер v1.36.x, 3 ноды control-plane+worker; namespace `monitoring`;
Alertmanager — на `nuc1` (без изменений PVC/ресурсов); Cloudflare Worker —
внешний компонент (не в кластере). Применение values и создание Secret —
с машины оператора с доступом к кластеру; деплой Worker — с машины оператора с
интернетом (Cloudflare API/Dashboard); после деплоя кластеру интернет не нужен,
кроме исходящего HTTPS на `tg-relay.rupreht.ru`.

## Пины и поставка (закрытый контур)

| Компонент | Пин | Источник |
| --- | --- | --- |
| Alertmanager / kube-prometheus-stack | `v0.35.1-distroless` / чарт 96.8.1 | уже установлено, `docs/versions.md`; поддержка `telegram_configs.api_url`/`chat_id_file` — docs/configuration.md тега v0.35.1 |
| Cloudflare Worker `tg-relay` | `wrangler@4.176.0`, `compatibility_date = "2026-12-18"` | `npm view wrangler version` (19.12.2026); дата фиксируется в `wrangler.toml`; `docs/versions.md` |
| Node/npx (машина оператора) | Node `v26.15.0` / npx `11.21.3` | `node -v`, `npx --version` (19.12.2026) |

Поставка: код и конфиг Worker — в репозитории (`k8s/monitoring/alert-delivery/tg-relay/`),
деплой идемпотентен (`wrangler deploy`), версии зафиксированы; новых образов и
чартов нет, офлайн-наборы `images/` не меняются. Worker — внешний сервис
Cloudflare (см. «Учёт сложности»).

## Сетевые требования

| Источник | Назначение | Протокол/порт | Назначение |
| --- | --- | --- | --- |
| Alertmanager (pod, `nuc1`) | `tg-relay.rupreht.ru` (Cloudflare) | TCP/443 HTTPS | релей Telegram Bot API |
| Машина оператора | Cloudflare API (`wrangler deploy`) | TCP/443 HTTPS | развёртывание Worker (однократно) |

Новых LB-IP, публикаций в LAN/WAN, портов MikroTik и подсетей нет; прямой
egress на `api.telegram.org` не нужен. Сетевые политики Cilium в кластере не
ведутся (их нет и сейчас) — изменений нет.

## Порядок применения и откат

Порядок (идемпотентно при повторе):

1. Создать бота Telegram (BotFather), добавить в чат дежурного, получить токен
   и `chat_id`.
2. Задеплоить Worker (D4: login/API-токен, `secret put` ×3, `deploy`).
3. Создать Secret `alertmanager-telegram` (D5).
4. Обновить `k8s/monitoring/kube-prometheus-stack-values.yaml` и выполнить
   `helm upgrade --install monitoring prometheus-community/kube-prometheus-stack
   --version 96.8.1 -n monitoring -f
   k8s/monitoring/kube-prometheus-stack-values.yaml`.
5. Проверить сценарии спеки тестовым `PrometheusRule` (firing → сообщение в
   Telegram, `RESOLVED` после удаления правила), удалить тестовое правило.

Откат:

1. Вернуть `alertmanager.config` и `alertmanagerSpec.secrets` к прежним values
   (receiver `null`) и выполнить `helm upgrade --install monitoring ...` —
   доставка выключается, Watchdog остаётся в `null`.
2. `kubectl -n monitoring delete secret alertmanager-telegram
   --ignore-not-found`.
3. У Worker: `cd k8s/monitoring/alert-delivery/tg-relay && npx
   wrangler@4.176.0 delete` (снимает Worker и custom domain
   `tg-relay.rupreht.ru`).
4. Остаётся после отката: записи в `docs/versions.md` и README (история).

## Риски / Trade-offs

- [HTTP/2 до Cloudflare не завершает поток ответа] → Alertmanager ходит по
  HTTP/1.1 (`telegram_configs.http_config.enable_http2: false`); проверено
  тестовым алертом (firing и RESOLVED без ошибок).
- [Канал зависит от внешнего Cloudflare Worker] → Worker минимален (проверка
  токена + прокси), код и тесты в git; при сбое CF Alertmanager ретраит по
  notification log.
- [Утечка токенов] → токены только в Kubernetes Secret и CF secrets; relay-токен
  проверяется constant-time; токены не логируются; реальные значения не
  попадают в git.
- [Неверный `RELAY_SECRET`/`chat-id`] → релей вернёт `403`, Alertmanager
  залогирует ошибку доставки; диагностика в README (сверить значения).
- [Кворум etcd] → ноды и control-plane не перезапускаются; меняется только под
  Alertmanager (1 реплика, на `nuc1`) — кворум не затрагивается.
- [TopoLVM] → новых PVC нет, тонкий пул не затрагивается.
- [Ёмкость `nuc3`] → новых подов в кластере нет.
- [Ограничение закрытого контура] → Worker разворачивается в Cloudflare —
  внешняя зависимость, зафиксированная решением D2 (см. «Учёт сложности»).

## Учёт сложности

Отступление от принципа «закрытый контур»: Cloudflare Worker `tg-relay`
разворачивается вне кластера, потому что прямой egress на Telegram заблокирован
провайдером. Компенсация: код, конфиг и тесты Worker в git, версия `wrangler` и
`compatibility_date` зафиксированы, деплой идемпотентен, Worker не хранит
состояние и не содержит логики маршрутизации алертов.

## Проверка принципов проекта

| Гейт (`.clinerules/SDD.md`) | Статус | Пояснение |
| --- | --- | --- |
| Spec-first | да | план (proposal → specs → design → tasks) до кода |
| Воспроизводимость и пины | да | таблица «Пины и поставка»: чарт, wrangler, compatibility_date, Node; `latest` нет |
| Идемпотентность и обратимость | да | `kubectl apply`, `helm upgrade --install`, `wrangler deploy`; порядок применения и откат описаны |
| Проверяемость | да | каждый Scenario спеки — команда + ожидаемый вывод; юнит-тест Worker |
| Документация на русском, без секретов | да | README по шаблону, только placeholders и команды создания секретов |
| IP-план | да | новых подсетей нет, внешний FQDN `tg-relay.rupreht.ru` |
| Топология / кворум etcd | да | ноды и control-plane не перезапускаются |
| Хранилище TopoLVM | да | новых PVC нет |
| Закрытый контур | с учётом сложности | Worker — внешний CF (см. «Учёт сложности»); новых образов/чартов нет |

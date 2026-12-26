# Proposal: сжатие и кэширование статики raspisatr (вход в панель)

## Why

Отчёт PageSpeed Insights по мобильной версии
`https://raspisatr.homelab.rupreht.ru/app/login` (26.12.2026, 22:19 UTC) даёт
FCP/LCP/Speed Index 4.5 s при полностью здоровом бэкенде: ответ сервера
61 ms, TBT 0, CLS 0, десктопный прогон той же страницы — 0.84 s. Страница
состоит из трёх запросов: документ 1 675 B, `app.css` 9 574 B и
`bulma.min.css` **678 121 B**.

Причины тормозов (подтверждены `curl` 26.12.2026):

- `/static/bulma.min.css` отдаётся **без сжатия** (`content-length: 677931`
  даже при `Accept-Encoding: gzip, br`): ни у Envoy (Cilium Gateway), ни у
  sidecar-nginx `webui` не включён gzip. При этом `gzip -5` даёт 67 865 B,
  `gzip -9` — 64 852 B, brotli — 36 338 B (в 10–18 раз меньше).
- Отчёт Lighthouse: `render-blocking-insight` — экономия 3 800 ms
  (`bulma.min.css` блокирует рендер 3 814 ms, `app.css` — 514 ms),
  `unused-css-rules` — 535 KiB неиспользуемого CSS (на форме входа занято
  ~15 классов Bulma из всего фреймворка).
- Ни один ответ не несёт `Cache-Control`/`ETag`/`Last-Modified` — каждый
  визит заново тянет 678 КБ.

Итог: 678 КБ render-blocking CSS на Slow 4G ≈ 3.4 s передачи + RTT — ровно
те 3.8 s, что показывает Lighthouse. Бэкенд, БД, Valkey, сеть и TLS в
порядке (TTFB из LAN 25 ms, `x-envoy-upstream-service-time` 1–4 ms).

## What Changes

- `k8s/raspisatr/configmaps.yaml` (ConfigMap `raspisatr-proxy`, ключ
  `webui.conf`): включить gzip на sidecar-nginx `webui`
  (`gzip on`, `gzip_comp_level 5`, `gzip_min_length 1024`, `gzip_vary`,
  `gzip_proxied any`, типы — `text/css`, `text/plain`, `text/xml`,
  `application/javascript`, `application/json`, `image/svg+xml`; `text/html`
  сжимается всегда) и отдавать `/static/` с `Cache-Control: public,
  max-age=3600`.
- Документация: `k8s/raspisatr/README.md` (таблица «Файлы», «Проверка» —
  команды сжатия/кэша, «Ограничения Stage 1» — про отсутствие ALPN `h2` и
  про временный характер sidecar-сжатия), `docs/plan.md` (строка состояния
  `dev-raspisatr`).
- Спецификация: новая capability `network/raspisatr-static-delivery`.

Внешние эффекты: новых DNS-имён, LB-IP, портов, маршрутов и правил
MikroTik/Cloudflare нет; меняется только содержимое ответа `/static/*`
(сжатие и заголовок кэша).

## Capabilities

### New Capabilities

- `network/raspisatr-static-delivery`: статика панели
  (`https://raspisatr.homelab.rupreht.ru/static/*`) отдаётся с gzip-сжатием
  и заголовком кэша через sidecar-прокси `webui`, при этом `/app*`,
  `/healthz`, `/metrics` и периметр `CiliumNetworkPolicy` не меняются.

### Modified Capabilities

- нет (существующие спеки `network/public-ingress` и
  `network/raspisatr-pod-perimeter` описывают маршруты, TLS, доступ и
  периметр; они не меняются).

## Impact

- Затрагиваемые пути: `k8s/raspisatr/configmaps.yaml`,
  `k8s/raspisatr/README.md`, `docs/plan.md`, `openspec/`.
- Живой кластер (`dev-raspisatr`): ConfigMap `raspisatr-proxy` обновляется,
  nginx его сам не перечитывает — нужен `kubectl -n dev-raspisatr rollout
  restart deploy/webui` (одна реплика, кратковременный перерыв входа в
  панель ~5 с). Образы, теги, Deployment-спеки, Service'ы, HTTPRoute'ы,
  CNPG, Valkey, секреты, квоты и PVC не меняются.
- Внешние эффекты: нет (только `Content-Encoding: gzip`,
  `Vary: Accept-Encoding` и `Cache-Control` на `/static/*`).

## Вне области

- Правка кода и ассетов `raspisatr` (замена полного `bulma.min.css` на
  минимальный CSS / purge — 535 KiB неиспользуемого CSS, ~2 КБ вместо
  678 КБ; инлайн критического CSS; хеш в именах файлов для `immutable`-кэша) —
  отдельный change в репозитории `raspisatr`.
- Brotli: в образе `library/nginx-unprivileged:1.29-alpine` нет модуля
  `ngx_brotli`; добавление нового образа или сборки — вне области (gzip
  уже даёт 10×).
- Сжатие на уровне Gateway (`CiliumEnvoyConfig` с `compression` в Envoy):
  затронуло бы все хосты `public-gateway` (в т. ч. `sso` и `grafana`).
- HTTP/2 (ALPN `h2`) на `public-gateway`: известное ограничение
  TLS-листенера Cilium 1.20.5 (зафиксировано в `k8s/cilium/README.md` и
  `k8s/gateway-api/README.md`), не регрессия этого change.
- Кэш-заголовки для `/app*` и прочих динамических ответов `webui`.
- Снятие sidecar-прокси `webui` (change `remove-raspisatr-sidecar-proxy`,
  design D-4 вариант A): сжатие переедет в `webui` вместе с разбором
  `X-Forwarded-For` — отдельный change в `raspisatr`.

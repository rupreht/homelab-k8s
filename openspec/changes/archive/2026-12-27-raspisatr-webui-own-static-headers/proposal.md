# Proposal: статика raspisatr отдаётся самим webui (тег `v0.9.0-29-g9ae3535`)

## Why

Change `raspisatr-static-delivery` (26.12.2026) сжал статику и добавил
`Cache-Control: public, max-age=3600` в sidecar-nginx `webui` — это была
заплатка на стороне кластера. В репозитории `raspisatr` change
`webui-static-delivery` (ветка `feat/webui-static-delivery`, коммит
`9ae3535`, образы в registry — тег `v0.9.0-29-g9ae3535`) перенёс это в само
приложение:

- Bulma (677 931 B) и `app.css` удалены; auth-экраны (`/app/login`,
  `/app/register`, `/app/forgot`) получают собственный `auth.css` (3 593 B,
  gzip 1 434 B) **инлайном** в `<head>` — внешнего render-blocking CSS у
  страницы входа больше нет (документ 5 017 B вместо 1 675 B + 687 695 B
  двух CSS);
- `/static/*` раздаёт `internal/webui/static.go`: gzip (однократно на
  старте, `BestCompression`, порог 1 КБ, `Vary: Accept-Encoding`), `ETag`
  по SHA-256 + 304, `Cache-Control`: `public, max-age=31536000, immutable`
  для версионированных `?v=<AssetVersion>` (кроме `dev`) и
  `public, max-age=3600` иначе; `bulma.min.css`, `app.css`, `LICENSE.bulma`
  отдают `404`.

Пока в кластере стоит тег `v0.9.0-26-g20ee5dd`, всё это не работает, а после
выкатки нового тега `add_header Cache-Control "public, max-age=3600"` в
`location /static/` sidecar'а начнёт **дублировать** заголовок `Cache-Control`
(два значения с разным `max-age`, вместо `immutable` на год — час).

## What Changes

- `k8s/raspisatr/kustomization.yaml`: тег девяти образов `raspisatr/*`
  `v0.9.0-26-g20ee5dd` → `v0.9.0-29-g9ae3535` (образы собраны и запушены в
  registry 27.12.2026 из ветки `feat/webui-static-delivery`).
- `k8s/raspisatr/configmaps.yaml` (ConfigMap `raspisatr-proxy`, ключ
  `webui.conf`): удалить `location /static/` с `add_header Cache-Control`
  (кэш-заголовок теперь отдаёт `webui`); `gzip` на уровне `server` остаётся
  — он жмёт `text/html` документов, которых `webui` не сжимает.
- Документация: `k8s/raspisatr/README.md` (Файлы / Проверка / Ограничения),
  `docs/plan.md` (строка `dev-raspisatr`), `docs/versions.md` (пин тега и
  факт проверки).
- Спецификация: `network/raspisatr-static-delivery` — MODIFIED два
  требования (сжатие и кэш статики переезжают из sidecar в `webui`) + ADDED
  «Страница входа не тянет внешний CSS».

## Capabilities

### New Capabilities

- нет.

### Modified Capabilities

- `network/raspisatr-static-delivery`: gzip и `Cache-Control` статики
  отдаёт сам `webui` (sidecar — только прокси и сжатие HTML), у страницы
  входа нет внешнего CSS, `Cache-Control` ровно один (`immutable` для
  `?v=<AssetVersion>`, `3600` иначе).

## Impact

- Затрагиваемые пути: `k8s/raspisatr/kustomization.yaml`,
  `k8s/raspisatr/configmaps.yaml`, `k8s/raspisatr/README.md`,
  `docs/plan.md`, `docs/versions.md`, `openspec/`.
- Живой кластер (`dev-raspisatr`): перекатываются `api`, `dialog-service`,
  `webui`, `ops` и hook-Job'ы `raspisatr-migrate`/`-crm` (новый тег образов),
  ConfigMap `raspisatr-proxy` обновляется; `webui` перезапускается и
  подхватывает новый конфиг. Новых миграций в `9ae3535` нет (change 87 —
  только статика и webui), hook-Job'ы пересоздаются для сверки тега.
- Внешние эффекты: нет (DNS, LB-IP, порты, HTTPRoute, TLS, MikroTik,
  Cloudflare, секреты, PVC не меняются). Ответы `/static/*`: один
  `Cache-Control` вместо двух, `immutable` для версионированных URL, `ETag`.

## Вне области

- Снятие sidecar-прокси `webui` (design D-4 варианта A change
  `remove-raspisatr-sidecar-proxy`): нужен app-change `88-webui-client-ip`
  в `raspisatr` — чтение адреса клиента из доверенного заголовка Cilium
  Gateway вместо `X-Real-IP` (иначе лимит попыток входа схлопнется на IP
  ingress-прокси). Вместе с ним — сжатие HTML в `webui` (сейчас документы
  жмёт nginx sidecar'а).
- Brotli (нужна новая зависимость в `raspisatr`), HTTP/2 (ALPN `h2` у
  TLS-листенера Cilium 1.20.5), оптимизация `ui.css` (60 814 B → 13 213 B
  gzip) — вне области.
- Правка `deploy/nginx/raspisatr.conf` в `raspisatr` (убран `expires 1h`
  для `/static/`) — сделана в change 87 того же репозитория.

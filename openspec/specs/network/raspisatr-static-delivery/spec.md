# network/raspisatr-static-delivery Specification

## Purpose

Статика панели raspisatr на публичном входе (`https://raspisatr.homelab.rupreht.ru/static/*`,
change `raspisatr-static-delivery`, 26.12.2026) отдаётся сжатой (gzip) и с
заголовком кэша через sidecar-прокси `webui` в `dev-raspisatr`: до change
`/static/bulma.min.css` уходил несжатым (678 121 B) без `Cache-Control`,
из-за чего мобильный Lighthouse показывал FCP/LCP 4.5 s (render-blocking
3 800 ms). Сжатие и кэш живут в sidecar-nginx (`raspisatr-proxy`/`webui.conf`),
который остаётся у `webui` до app-change в `raspisatr` (design D-4 change
`remove-raspisatr-sidecar-proxy`); маршруты, TLS, пробы и периметр
(`network/raspisatr-pod-perimeter`) не меняются.

## Requirements

### Requirement: Вход в панель, проба и периметр после change не изменились

После включения сжатия и кэш-заголовков `webui` SHALL по-прежнему
обслуживать `/app/login` (`200`), отвечать на `/healthz` через sidecar на
порту `18091` (`200`), а периметр `CiliumNetworkPolicy` (`raspisatr-webui`:
только `reserved:ingress` и `host`) и остальные юниты (`api`,
`dialog-service`, `ops`) SHALL остаться без изменений.

#### Scenario: Публичный вход и проба работают

- **WHEN** выполняют
  `curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login`
  и `kubectl -n dev-raspisatr exec deploy/webui -c proxy -- wget -qO- --server-response http://127.0.0.1:18091/healthz`
- **THEN** первая команда печатает `200 0`, вторая — `HTTP/1.1 200 OK` и
  тело `ok` (или `{"status":"ok"}` — ответ юнита `webui`)

#### Scenario: Под webui перекатан и готов

- **WHEN** выполняют
  `kubectl -n dev-raspisatr get pods -l app.kubernetes.io/name=raspisatr-webui -o custom-columns='NAME:.metadata.name,CONTAINERS:.spec.containers[*].name,READY:.status.containerStatuses[*].ready'`
- **THEN** вывод — одна строка пода с контейнерами `webui,proxy` и
  `READY` = `true,true`

#### Scenario: Периметр и прочие юниты не изменились

- **WHEN** выполняют `kubectl -n dev-raspisatr get cnp` и
  `kubectl -n dev-raspisatr get deploy api dialog-service webui -o jsonpath='{range .items[*]}{.metadata.name}{"="}{range .spec.template.spec.containers[*]}{.name}{","}{end}{"\n"}{end}'`
- **THEN** в списке 5 политик (`raspisatr-api-internal`, `raspisatr-dialog`,
  `raspisatr-webui`, `raspisatr-ops`, `valkey`) со `VALID=True`, а вывод по
  Deployment'ам — `api=api,`, `dialog-service=dialog-service,`,
  `webui=webui,proxy,`

### Requirement: Статика панели сжимается самим webui

Статику `/static/*` в `dev-raspisatr` SHALL сжимать сам `webui` (образ тега
`v0.9.0-29-g9ae3535`): gzip для css/js/html/json/txt/svg от 1024 B, с
`Content-Encoding: gzip` и `Vary: Accept-Encoding` по `Accept-Encoding`
клиента; sidecar-nginx SHALL сжимать только HTML документов (`text/html`,
`gzip on` в `webui.conf` сохраняется).

#### Scenario: ui.css отдаётся сжатой самим webui

- **WHEN** выполняют
  `curl -sS -o /dev/null -D - -H 'Accept-Encoding: gzip' -w 'size=%{size_download}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/static/ui.css | rg -i 'content-encoding|vary|etag|size='`
- **THEN** вывод содержит `content-encoding: gzip`, `vary: Accept-Encoding`,
  `etag: "` и `size=` меньше `20000` (несжатый `ui.css` — 60 814 B)

#### Scenario: Клиент без Accept-Encoding получает несжатый ответ

- **WHEN** выполняют
  `curl -sS -o /dev/null -D - -H 'Accept-Encoding:' -w 'size=%{size_download}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/static/ui.css | rg -i 'content-encoding|size='`
- **THEN** строки `content-encoding` в выводе нет, а `size=` — `60814`

#### Scenario: Картинка не сжимается

- **WHEN** выполняют
  `curl -sS -o /dev/null -D - -H 'Accept-Encoding: gzip' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/static/logo-100.webp | rg -i 'content-type|content-encoding'`
- **THEN** вывод содержит `content-type: image/webp` и не содержит
  `content-encoding`

#### Scenario: HTML документа сжимает sidecar

- **WHEN** выполняют
  `curl -sS -o /dev/null -D - -H 'Accept-Encoding: gzip' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login | rg -i 'HTTP/|content-encoding'`
- **THEN** вывод содержит `HTTP/1.1 200` и `content-encoding: gzip`

### Requirement: Статика панели кэшируется с ETag и immutable

`Cache-Control` для `/static/*` SHALL отдавать сам `webui`: `public,
max-age=31536000, immutable` для версионированного URL
(`?v=<AssetVersion>`, если версия не `dev`) и `public, max-age=3600` для
неверсионированного; sidecar-nginx SHALL NOT добавлять свой
`Cache-Control` (заголовок ровно один).

#### Scenario: Версионированный URL получает immutable

- **WHEN** выполняют
  `curl -sS -o /dev/null -D - --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 'https://raspisatr.homelab.rupreht.ru/static/ui.css?v=v0.9.0-29-g9ae3535' | rg -i 'cache-control'`
- **THEN** вывод — одна строка
  `cache-control: public, max-age=31536000, immutable`

#### Scenario: Неверсионированный URL получает час

- **WHEN** выполняют
  `curl -sS -o /dev/null -D - --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/static/ui.css | rg -ci 'cache-control: public, max-age=3600'`
- **THEN** вывод — `1` (ровно один заголовок `Cache-Control`, значение
  `public, max-age=3600`)

#### Scenario: ETag и 304 работают

- **WHEN** выполняют
  `ET=$(curl -sS -o /dev/null -D - --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/static/ui.css | awk 'tolower($1)=="etag:"{print $2}' | tr -d '\r')` и затем
  `curl -sS -o /dev/null -w '%{http_code}\n' -H "If-None-Match: $ET" --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/static/ui.css`
- **THEN** первая команда печатает непустой `ETag` в кавычках, вторая —
  `304`

#### Scenario: Динамические страницы не кэшируются на час

- **WHEN** выполняют
  `curl -sS -o /dev/null -D - --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login | rg -i 'HTTP/|cache-control'`
- **THEN** вывод содержит `HTTP/1.1 200` и не содержит `cache-control`

### Requirement: Страница входа не тянет внешний CSS

Auth-экраны (`/app/login`, `/app/register`, `/app/forgot`) SHALL отдавать
стили инлайном в `<head>` (собственный `auth.css` из бинарника) и не
ссылаться на внешние таблицы стилей; удалённые ассеты Bulma SHALL отдавать
`404`.

#### Scenario: В документе входа только инлайновый стиль

- **WHEN** выполняют
  `curl -sS --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login | rg -c '<style>'`
  и `curl -sS --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login | rg -c 'rel="stylesheet"'`
- **THEN** первая команда печатает `1`, вторая — `0` (или пусто)

#### Scenario: Удалённые ассеты Bulma отдают 404

- **WHEN** выполняют
  `curl -sS -o /dev/null -w '%{http_code}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/static/bulma.min.css`
  и то же для `/static/app.css`
- **THEN** обе команды печатают `404`

#### Scenario: В кластере новый тег образов

- **WHEN** выполняют
  `kubectl -n dev-raspisatr get deploy webui -o jsonpath='{.spec.template.spec.containers[*].image}'`
  и `rg -n 'newTag' k8s/raspisatr/kustomization.yaml | sort -u`
- **THEN** вывод по кластеру содержит
  `192.168.88.210:5000/raspisatr/webui:v0.9.0-29-g9ae3535`, а в
  `kustomization.yaml` все девять `newTag` — `v0.9.0-29-g9ae3535`

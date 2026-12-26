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

### Requirement: Статика панели отдаётся с gzip-сжатием

Sidecar-прокси `webui` в `dev-raspisatr` (ConfigMap `raspisatr-proxy`, ключ
`webui.conf`) SHALL сжимать ответы с MIME-типами `text/css`, `text/plain`,
`text/xml`, `application/javascript`, `application/json`,
`image/svg+xml` (и `text/html`, который nginx сжимает всегда) при
`gzip_comp_level 5`, `gzip_min_length 1024`, `gzip_proxied any`,
`gzip_vary on`; ответы на `/static/*` для клиента с
`Accept-Encoding: gzip` SHALL приходить с `Content-Encoding: gzip` и
`Vary: Accept-Encoding`.

#### Scenario: Bulma отдаётся сжатой

- **WHEN** выполняют
  `curl -sS -o /dev/null -D - -H 'Accept-Encoding: gzip' -w 'size=%{size_download}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/static/bulma.min.css | rg -i 'content-encoding|vary|content-length|size='`
- **THEN** вывод содержит `content-encoding: gzip`, `vary: Accept-Encoding`
  и `size=` со значением меньше `100000` (до change — 677 931 байт
  несжатого CSS)

#### Scenario: Клиент без Accept-Encoding получает несжатый ответ

- **WHEN** выполняют
  `curl -sS -o /dev/null -D - -H 'Accept-Encoding:' -w 'size=%{size_download}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/static/app.css | rg -i 'content-encoding|size='`
- **THEN** строки `content-encoding` в выводе нет, а `size=` — больше
  `9000` (несжатый `app.css` 9 386 байт)

#### Scenario: HTML документа сжимается

- **WHEN** выполняют
  `curl -sS -o /dev/null -D - -H 'Accept-Encoding: gzip' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login | rg -i 'HTTP/|content-encoding'`
- **THEN** вывод содержит `HTTP/1.1 200` и `content-encoding: gzip`

#### Scenario: Конфигурация gzip зафиксирована в git и в кластере

- **WHEN** выполняют `rg -n 'gzip' k8s/raspisatr/configmaps.yaml` и
  `kubectl -n dev-raspisatr get cm raspisatr-proxy -o jsonpath='{.data.webui\.conf}' | rg -c 'gzip on;'`
- **THEN** поиск по репозиторию находит строки `gzip on;`,
  `gzip_comp_level 5;`, `gzip_min_length 1024;`, `gzip_vary on;`,
  `gzip_proxied any;` и `gzip_types`, а команда по кластеру печатает `1`

### Requirement: Статика панели кэшируется браузером

Sidecar-прокси `webui` SHALL отдавать ответы пути `/static/` с заголовком
`Cache-Control: public, max-age=3600`, не меняя проксирование и заголовки
клиента (`Host`, `X-Real-IP`, `X-Forwarded-Proto`); динамические ответы
(`/app*`, `/calendar/*`) SHALL оставаться без этого заголовка.

#### Scenario: /static/ получает Cache-Control

- **WHEN** выполняют
  `curl -sS -o /dev/null -D - --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/static/app.css | rg -i 'cache-control'`
- **THEN** вывод — `cache-control: public, max-age=3600`

#### Scenario: Динамические страницы не кэшируются на час

- **WHEN** выполняют
  `curl -sS -o /dev/null -D - --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login | rg -i 'HTTP/|cache-control'`
- **THEN** вывод содержит `HTTP/1.1 200` и не содержит `cache-control`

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

# Tasks

## 1. Планирование

- [x] 1.1 Создать артефакты change (`proposal.md`, `design.md`,
  `specs/network/raspisatr-static-delivery/spec.md`, `tasks.md`); проверка:
  `openspec validate raspisatr-static-delivery --strict` → valid.
  **Выполнено**: `Change 'raspisatr-static-delivery' is valid`; причина
  тормозов подтверждена разбором отчёта PSI (mobile FCP/LCP 4.5 s,
  `render-blocking-insight` 3 800 ms, `bulma.min.css` 678 121 B) и `curl`
  26.12.2026 (нет `Content-Encoding`, нет `Cache-Control`/`ETag`).

## 2. Сжатие и кэш статики в sidecar-nginx `webui` [US1]

- [x] 2.1 `k8s/raspisatr/configmaps.yaml` (ConfigMap `raspisatr-proxy`,
  `webui.conf`): в server-блок добавить `gzip on;`, `gzip_vary on;`,
  `gzip_comp_level 5;`, `gzip_min_length 1024;`, `gzip_proxied any;`,
  `gzip_types text/css text/plain text/xml application/javascript
  application/json image/svg+xml;` (без `text/html` — дубль даёт warning).
  Проверка: `rg -n 'gzip' k8s/raspisatr/configmaps.yaml` → шесть строк
  директив gzip.
  **Выполнено**: `gzip on;`, `gzip_vary on;`, `gzip_comp_level 5;`,
  `gzip_min_length 1024;`, `gzip_proxied any;`, `gzip_types text/css
  text/plain text/xml application/javascript application/json
  image/svg+xml;` (без `text/html`).
- [x] 2.2 `k8s/raspisatr/configmaps.yaml`: добавить `location /static/` с
  теми же `proxy_pass`/`proxy_set_header` (`Host`, `X-Real-IP`,
  `X-Forwarded-Proto`), `proxy_http_version 1.1` и
  `add_header Cache-Control "public, max-age=3600";`; `location /`
  оставить без кэш-заголовка. Проверка: `kubectl kustomize k8s/raspisatr`
  без ошибок; `rg -n 'location|Cache-Control' k8s/raspisatr/configmaps.yaml`
  → `location /static/`, `location /` и `max-age=3600`.
  **Выполнено**: `location /static/` (тот же проксинг + `add_header
  Cache-Control "public, max-age=3600";`) и `location /` без кэш-заголовка;
  `kubectl kustomize k8s/raspisatr` собирается без ошибок.
- [x] 2.3 Синтаксис конфига nginx проверить до переката:
  `kubectl -n dev-raspisatr exec deploy/webui -c proxy -- nginx -t -c
  /etc/nginx/nginx.conf` после применения ConfigMap (шаг 3.1) или
  локально тем же образом. Проверка: `syntax is ok`,
  `test is successful`.
  **Выполнено** (26.12.2026): временный под `nginx-conf-check` в
  `dev-raspisatr` с тем же образом (`nginx-unprivileged:1.29-alpine@sha256:805970…`)
  и ConfigMap `raspisatr-proxy`, смонтированным в `/etc/nginx/conf.d`,
  `command: ["nginx","-t"]` → `syntax is ok`, `test is successful`; под
  удалён.

## 3. Применение и проверка в кластере [US2]

- [x] 3.1 Применить набор и перекатить `webui` (nginx не перечитывает
  ConfigMap, design D-3): `kustomize build k8s/raspisatr | kubectl apply
  -f -` (или `argocd app sync raspisatr`), затем
  `kubectl -n dev-raspisatr rollout restart deploy/webui` и
  `kubectl -n dev-raspisatr rollout status deploy/webui --timeout=180s`.
  Проверка: `kubectl -n dev-raspisatr get cm raspisatr-proxy -o
  jsonpath='{.data.webui\.conf}' | rg -c 'gzip on;'` → `1`.
  **Выполнено** (26.12.2026): применён только ConfigMap
  (`kubectl apply -f` на `ConfigMap/raspisatr-proxy` из
  `kustomize build k8s/raspisatr`; прочие объекты не трогались, чтобы не
  снимать Argo CD tracking-аннотации), затем
  `kubectl -n dev-raspisatr rollout restart deploy/webui` → `successfully
  rolled out` (под `webui-5598b47cc9-frp5m`, `webui,proxy`, `true,true`);
  в кластере `gzip on;` — 1 вхождение.
- [x] 3.2 Проверить сжатие и кэш (сценарии спеки):
  `curl -sS -o /dev/null -D - -H 'Accept-Encoding: gzip' -w
  'size=%{size_download}\n' --resolve
  raspisatr.homelab.rupreht.ru:443:192.168.88.214
  https://raspisatr.homelab.rupreht.ru/static/bulma.min.css` →
  `content-encoding: gzip`, `vary: Accept-Encoding`, `size` < 100000;
  то же для `/static/app.css` (`cache-control: public, max-age=3600`),
  `/app/login` (`200`, `content-encoding: gzip`, без `cache-control`),
  и контрольный запрос с `-H 'Accept-Encoding:'` на `app.css` → без
  `content-encoding`, size > 9000. Фактические размеры записать в
  tasks/README.
  **Выполнено** (26.12.2026, фактические ответы): `bulma.min.css` —
  `content-encoding: gzip`, `vary: Accept-Encoding`, `cache-control:
  public, max-age=3600`, `size=67855` (было 677 931 — в 10 раз меньше);
  `app.css` — `gzip`, `size=3085` (было 9 386); `app.css` с
  `Accept-Encoding:` — без `content-encoding`, `size=9386`; `/app/login` —
  `HTTP/1.1 200`, `content-encoding: gzip`, `cache-control` отсутствует;
  распакованное тело совпадает с несжатым (`cmp` → 677 931 B, md5
  страницы входа одинаковый); `POST /app/login` (неверные креды) → `200`.
- [x] 3.3 Проверить, что вход, проба и периметр не изменились:
  `curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n'
  --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214
  https://raspisatr.homelab.rupreht.ru/app/login` → `200 0`;
  `kubectl -n dev-raspisatr exec deploy/webui -c proxy -- wget -qO-
  --server-response http://127.0.0.1:18091/healthz` → `200`;
  `kubectl -n dev-raspisatr get cnp` → 5 политик `VALID=True`;
  `kubectl -n dev-raspisatr get pods -l
  app.kubernetes.io/name=raspisatr-webui` → 1 под `READY 2/2`.
  **Выполнено** (26.12.2026): `/app/login` → `200 0`; `wget` из контейнера
  `proxy` на `http://127.0.0.1:18091/healthz` → `HTTP/1.1 200 OK`,
  `Content-Type: application/json`, `Content-Length: 15`; `get cnp` — 5
  политик (`raspisatr-api-internal`, `raspisatr-dialog`, `raspisatr-ops`,
  `raspisatr-webui`, `valkey`), все `VALID=True`; Deployment'ы —
  `api=api,`, `dialog-service=dialog-service,`, `webui=webui,proxy,`.

## 4. Доводка

- [x] 4.1 Обновить `k8s/raspisatr/README.md`: строка `configmaps.yaml` в
  таблице «Файлы» (gzip и `Cache-Control` для `/static/`), блок в
  «Проверке» (команды сжатия/кэша с «Ожидаемо: …»), в «Ограничениях
  Stage 1» — про отсутствие ALPN `h2` на TLS-листенере Cilium и про то,
  что сжатие живёт в sidecar до app-change в `raspisatr`.
  **Выполнено**: строка `configmaps.yaml` в «Файлах», блок команд
  сжатия/кэша в «Проверке» (с фактическими значениями), два пункта в
  «Ограничениях Stage 1» (сжатие в sidecar + отсутствие ALPN `h2`).
- [x] 4.2 Обновить `docs/plan.md` (строка состояния `dev-raspisatr`:
  статика `webui` отдаётся с gzip и `Cache-Control: max-age=3600` через
  sidecar-прокси). `docs/versions.md` — без изменений пинов (новых
  образов/версий нет), зафиксировать это в задаче.
  **Выполнено**: в строке `dev-raspisatr` (`docs/plan.md`) добавлено про
  gzip и `Cache-Control: public, max-age=3600` для `/static/` (change
  `raspisatr-static-delivery`); `docs/versions.md` не менялся — пинов
  образов/версий change не вводит.
- [x] 4.3 Проверить идемпотентность (повторный `kustomize build
  k8s/raspisatr | kubectl apply -f -` → `unchanged`, `kubectl diff` пуст)
  и откат по design («Порядок применения и откат»); отметить фактический
  результат.
  **Выполнено** (26.12.2026): повторный `kubectl apply -f` на ConfigMap
  `raspisatr-proxy` → `unchanged`, `kubectl diff` пуст (идемпотентно);
  откат — `git revert` + apply ConfigMap + `rollout restart deploy/webui`
  (возврат к состоянию до change; на живом кластере не выполнялся).
- [x] 4.4 `openspec validate --all --strict` → valid; закоммитить change в
  ветку и открыть PR (change архивируется после merge/проверки).
  **Выполнено**: `openspec validate --all --strict` — чисто; коммит в ветке
  `fix/raspisatr-static-compression`, PR открыт; архивирование — после
  merge.

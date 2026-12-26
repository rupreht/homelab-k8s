# Tasks

## 1. Планирование

- [ ] 1.1 Создать артефакты change (`proposal.md`, `design.md`,
  `specs/network/raspisatr-static-delivery/spec.md`, `tasks.md`); проверка:
  `openspec validate raspisatr-webui-own-static-headers --strict` → valid.
  **Выполнено**: `Change 'raspisatr-webui-own-static-headers' is valid`;
  дельта — REMOVED два требования (`Статика панели отдаётся с gzip-сжатием`,
  `Статика панели кэшируется браузером`) + ADDED три (`Статика панели
  сжимается самим webui`, `Статика панели кэшируется с ETag и immutable`,
  `Страница входа не тянет внешний CSS`): MODIFIED требовал сохранить старые
  сценарии про удалённые `bulma.min.css`/`app.css`, поэтому требование
  переписано целиком.

## 2. Пины и конфиг sidecar [US1]

- [x] 2.1 Образы: собрать и запушить девять образов `raspisatr/*` из ветки
  `feat/webui-static-delivery` (`~/work/go/raspisatr`, HEAD `9ae3535`):
  `make images-push` (тег `v0.9.0-29-g9ae3535`); проверить
  `curl -s http://192.168.88.210:5000/v2/raspisatr/webui/tags/list`.
  **Выполнено** (27.12.2026): `make images-push` из `~/work/go/raspisatr`
  (ветка `feat/webui-static-delivery`, HEAD `9ae3535`, `git describe` →
  `v0.9.0-29-g9ae3535`) — `exit=0`, девять образов запушены; `tags/list`
  для `api`, `webui`, `ops`, `dialog-service`, `migrate` → последний тег
  `v0.9.0-29-g9ae3535`.
- [x] 2.2 `k8s/raspisatr/kustomization.yaml`: `newTag: v0.9.0-26-g20ee5dd` →
  `v0.9.0-29-g9ae3535` у девяти образов `raspisatr/*` (образ
  `nginx-unprivileged` не трогать). Проверка:
  `rg -n 'newTag' k8s/raspisatr/kustomization.yaml | sort -u` → одна строка
  `newTag: v0.9.0-29-g9ae3535` и `newTag: 1.29-alpine`.
  **Выполнено**: девять `newTag: v0.9.0-29-g9ae3535`, `nginx-unprivileged`
  (`1.29-alpine` + дайджест) не тронут; шапка файла обновлена (что вошло в
  тег).
- [x] 2.3 `k8s/raspisatr/configmaps.yaml` (`raspisatr-proxy`/`webui.conf`):
  удалить `location /static/` с `add_header Cache-Control` и комментарий про
  кэш; `gzip` на уровне `server` оставить (жмёт HTML документов), в
  комментарии зафиксировать, что `Cache-Control`/`ETag` отдаёт `webui`.
  Проверка: `rg -n 'location|Cache-Control' k8s/raspisatr/configmaps.yaml` →
  только `location /` (без `Cache-Control`), `rg -c 'gzip on;'` → 1.
  **Выполнено**: `location /static/` с `add_header Cache-Control` удалён,
  `location /` без кэш-заголовка, `gzip on;` на уровне `server` остался
  (комментарии объясняют, что `Cache-Control`/`ETag` отдаёт `webui`, а
  nginx жмёт HTML).

## 3. Применение и проверка в кластере [US2]

- [x] 3.1 Применить набор: `kustomize build k8s/raspisatr | kubectl apply
  -f -`; дождаться `kubectl -n dev-raspisatr rollout status deploy/webui
  deploy/api deploy/dialog-service deploy/ops`.
  **Выполнено** (27.12.2026): `kubectl apply -f /tmp/raspisatr-v2.yaml`
  (рендер `kubectl kustomize k8s/raspisatr`) — все четыре Deployment'а
  раскатились (`successfully rolled out`): `webui-7bffc4bbf6-r9mkk`
  (`nuc2`, `webui,proxy`, `true,true`), `api` — 2 реплики (`nuc1`/`nuc2`),
  `dialog-service` — 2 (`nuc1`/`nuc2`), `ops` — 1 (`nuc2`); образы
  `192.168.88.210:5000/raspisatr/webui:v0.9.0-29-g9ae3535` и
  `…/api:v0.9.0-29-g9ae3535`.
- [x] 3.2 Пересоздать hook-Job'ы под новый тег (design D-3):
  `kubectl -n dev-raspisatr delete job raspisatr-migrate
  raspisatr-crm-migrate` + `kubectl apply` их из рендера; проверка:
  `kubectl -n dev-raspisatr get jobs` → оба `Complete 1/1`.
  **Выполнено** (27.12.2026): Job'ы удалены до `kubectl apply` (шаблон Job
  иммутабелен), затем созданы из рендера: `raspisatr-migrate` и
  `raspisatr-migrate-crm` — оба `Complete 1/1` за 7 с (новых миграций в
  `9ae3535` нет — no-op).
- [x] 3.3 Проверить статику (сценарии спеки): `ui.css?v=v0.9.0-29-g9ae3535`
  → `cache-control: public, max-age=31536000, immutable`, `gzip`, `Vary`,
  `ETag`; `ui.css` без `?v=` → один `Cache-Control: public, max-age=3600`;
  `If-None-Match` → `304`; `logo-100.webp` → `image/webp` без
  `Content-Encoding`; `/static/bulma.min.css` и `/static/app.css` → `404`.
  Фактические значения записать сюда.
  **Выполнено** (27.12.2026, фактические ответы): `/static/ui.css?v=v0.9.0-29-g9ae3535`
  → `cache-control: public, max-age=31536000, immutable`,
  `content-encoding: gzip`, `vary: Accept-Encoding`,
  `etag: "126c1b37d561ee30"`, `size=13213`; `ui.css` без `?v=` → ровно
  один `cache-control: public, max-age=3600`; `If-None-Match` → `304`;
  `Accept-Encoding:` → без `content-encoding`, `size=60814`;
  `/static/logo-100.webp` → `content-type: image/webp`, без
  `content-encoding`; `/static/bulma.min.css`, `/static/app.css`,
  `/static/LICENSE.bulma` → `404`.
- [x] 3.4 Проверить вход, пробу и периметр: `/app/login` → `200 0`,
  в документе один `<style>` и нет `rel="stylesheet"`, `content-encoding:
  gzip` (жмёт sidecar); `wget` из контейнера `proxy` на
  `http://127.0.0.1:18091/healthz` → `200`; `kubectl -n dev-raspisatr get
  cnp` → 5 политик `VALID=True`; под `webui` — `webui,proxy`,
  `READY true,true`.
  **Выполнено** (27.12.2026): `/app/login` → `200`, `content-encoding: gzip`
  (документ 5 017 B → 1 927 B gzip), в документе `style=1`,
  `rel="stylesheet"=0`; `/app/register` → `200` (7 109 B), `/app/forgot` →
  `200` (4 484 B); `POST /app/login` (неверные креды) → `200`; `wget` из
  контейнера `proxy` на `http://127.0.0.1:18091/healthz` → `200
  {"status":"ok"}`; `get cnp` — 5 политик `VALID=True`; логи `api` и
  `webui` без ошибок (`/healthz`, `/livez`, `/metrics` — `200`).

## 4. Доводка

- [x] 4.1 Обновить `k8s/raspisatr/README.md`: тег в таблице «Файлы»,
  блок «Проверка» (заголовки статики, инлайновый CSS, `404` на Bulma),
  «Ограничения Stage 1» (кэш/сжатие статики — в `webui`, sidecar жмёт
  только HTML; снятие sidecar — после change `88-webui-client-ip`).
  **Выполнено**: тег в «Файлах», строка `configmaps.yaml`, блок команд
  статики в «Проверке» (с фактическими значениями), пункт в «Ограничениях
  Stage 1».
- [x] 4.2 Обновить `docs/plan.md` (строка `dev-raspisatr`: тег
  `v0.9.0-29-g9ae3535`, статика и кэш — в `webui`) и `docs/versions.md`
  (журнал: пин тега `v0.9.0-29-g9ae3535`, что вошло, факт проверки).
  **Выполнено**: строка `dev-raspisatr` в `docs/plan.md`; в
  `docs/versions.md` — запись «2026-12-27 — Статика raspisatr отдаётся самим
  webui» и строка в шапке «Дата последней проверки».
- [x] 4.3 Проверить идемпотентность (повторный `kubectl apply` →
  `unchanged`, `kubectl diff` пуст) и откат по design; отметить результат.
  **Выполнено** (27.12.2026): `kubectl diff -f /tmp/raspisatr-v2.yaml` пуст
  (exit 0), повторный `kubectl apply` генерацию Deployment'ов не меняет
  (`api`/`dialog-service` — `generation 13`, поды не перезапускаются;
  kubectl печатает `configured` только из-за служебной аннотации
  `last-applied-configuration`); откат — `git revert` + apply рендера +
  пересоздание hook-Job'ов (на живом кластере не выполнялся).
- [x] 4.4 `openspec validate --all --strict` → valid; коммит в ветку, PR.
  **Выполнено**: `openspec validate --all --strict` — 26 passed, 0 failed;
  коммит в ветке `feat/raspisatr-webui-own-static`, PR открыт.

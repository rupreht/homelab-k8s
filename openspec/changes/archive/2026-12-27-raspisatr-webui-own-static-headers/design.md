# Design: статика raspisatr отдаётся самим webui

## Целевая среда

- Кластер homelab: 3× Intel NUC, kubeadm v1.36.8, Cilium 1.20.5 (Gateway
  API, LB IPAM, BGP), PSA `restricted`, namespace `dev-raspisatr`, Argo CD
  Application `raspisatr` (синк ручной, без prune).
- Факты на 27.12.2026:
  - в кластере образы `raspisatr/*` — тег `v0.9.0-26-g20ee5dd`; sidecar
    `webui` (`nginx-unprivileged:1.29-alpine`, `18091 → 8091`) с gzip и
    `location /static/` + `add_header Cache-Control "public, max-age=3600"`
    (change `raspisatr-static-delivery`);
  - в registry `192.168.88.210:5000` запушены девять образов с тегом
    `v0.9.0-29-g9ae3535` (`make images-push` 27.12.2026 из ветки
    `raspisatr` `feat/webui-static-delivery`, коммиты `bd1803a`, `9ae3535`;
    `git describe` → `v0.9.0-29-g9ae3535`; теги проверены `tags/list` для
    `api`, `webui`, `ops`, `dialog-service`, `migrate`);
  - что в `9ae3535` (change `webui-static-delivery` в `raspisatr`):
    `bulma.min.css`, `app.css`, `LICENSE.bulma` удалены; `auth.css`
    (3 593 B) инлайнится в `<head>` auth-шаблонов через `inlineCSS`;
    `internal/webui/static.go` отдаёт `/static/*` с gzip (однократно на
    старте, `BestCompression`, порог 1 КБ, `Vary: Accept-Encoding`),
    `ETag` (SHA-256) + 304, `Cache-Control`: `public, max-age=31536000,
    immutable` при `?v=<AssetVersion>` (если `AssetVersion != "dev"`),
    иначе `public, max-age=3600`; гейты `make build/test/lint/spec-validate`
    зелёные, `openspec validate webui-static-delivery --strict` — valid;
  - `webui` отдаёт HTML без сжатия (gzip только для `/static/*`).

## Пины и поставка (закрытый контур)

- Образы: `192.168.88.210:5000/raspisatr/*:v0.9.0-29-g9ae3535` — из
  локального registry (закрытый контур не нарушается), тег один на девять
  образов, как и раньше.
- `nginx-unprivileged:1.29-alpine@sha256:805970…` — без изменений (sidecar
  остаётся до change `88-webui-client-ip`).

## Решения

### D-1. Тег образов `v0.9.0-29-g9ae3535` на все девять образов

`k8s/raspisatr/kustomization.yaml`: `newTag: v0.9.0-26-g20ee5dd` →
`v0.9.0-29-g9ae3535` у девяти образов `raspisatr/*`. Тег один на все, как
предписывает `k8s/raspisatr/README.md` («Обновление образов»), хотя
изменился только `webui`: остальные бинари собраны из того же коммита
(`bd1803a` — попутный фикс устаревшего теста `dialog` после change 86,
`9ae3535` — сам change 87).

*Почему не оставлять старый тег для остальных:* расхождение тегов в
`kustomization.yaml` противоречит конвенции «один тег на релиз» и усложняет
следующий бамп.

### D-2. `Cache-Control` отдаёт `webui`, sidecar перестаёт его добавлять

Из `webui.conf` удаляется блок `location /static/` с `add_header
Cache-Control "public, max-age=3600"` (и комментарий D-2 предыдущего
change): `location /` и так проксирует `/static/*` на `127.0.0.1:8091` с
теми же `proxy_set_header`. `webui` (`9ae3535`) отдаёт `Cache-Control` сам:
`public, max-age=31536000, immutable` для `?v=<AssetVersion>`, `public,
max-age=3600` для неверсионированных URL.

*Почему обязательно убрать:* `add_header` в nginx **добавляет** второе
значение `Cache-Control`, а не заменяет; два заголовка с `max-age=3600` и
`max-age=31536000, immutable` — конфликт, браузер возьмёт не тот, что
задумано.

*Почему `gzip` в sidecar остаётся:* `webui` сжимает только `/static/*`;
HTML документов (`/app/login` — 5 017 B, страницы панели) по-прежнему жмёт
nginx sidecar'а (`gzip_types` не меняется, `text/html` сжимается всегда).
После снятия sidecar (change `88-webui-client-ip`) сжатие HTML переедет в
`webui`.

### D-3. Порядок применения и пересоздание hook-Job'ов

1. `kustomize build k8s/raspisatr | kubectl apply -f -` (или `argocd app
   sync raspisatr`, без prune) — ConfigMap `raspisatr-proxy` и новый тег
   образов; `webui` перекатывается на новый под (новый образ + новый
   конфиг), `api`/`dialog-service`/`ops` — на новый тег.
2. Hook-Job'ы `raspisatr-migrate`/`raspisatr-crm-migrate` (Argo CD PreSync)
   пересоздать под новый тег: `kubectl -n dev-raspisatr delete job
   raspisatr-migrate raspisatr-crm-migrate` + `kubectl apply` этих Job'ов
   из рендера; новых миграций в `9ae3535` нет, goose пройдёт no-op и оба
   Job'а завершатся `Complete`.
3. `kubectl -n dev-raspisatr rollout status deploy/webui deploy/api
   deploy/dialog-service deploy/ops`.
4. Проверки из спеки (заголовки `/static/*`, инлайновый CSS на
   `/app/login`, `404` на `bulma.min.css`, `ETag`/304, `/healthz`,
   периметр).

Откат:

1. `git revert` коммита change → `kustomize build k8s/raspisatr | kubectl
   apply -f -` (возвращает тег `v0.9.0-26-g20ee5dd` и `location /static/`
   с `add_header Cache-Control`);
2. hook-Job'ы пересоздать так же (шаг 2 выше);
3. Остаётся: ничего — PVC/Secret/ConfigMap данных не затрагиваются.

## Риски

- **Перекат четырёх Deployment'ов**: `api` и `dialog-service` — по 2
  реплики с `maxUnavailable: 1` и hard anti-affinity (`nuc1`/`nuc2`),
  `webui` и `ops` — по 1 реплике (кратковременный перерыв входа в панель
  ~5–10 с). Данные, сессии, PVC не затрагиваются; кворум etcd не под
  угрозой.
- **`AssetVersion` в образе**: тег образа содержит `git describe`
  (`v0.9.0-29-g9ae3535`), `AssetVersion != "dev"` → `immutable`
  срабатывает; проверено `curl` в кластере (сценарий спеки).
- **Кэш на стороне клиента**: у клиентов, закэшировавших
  `/static/bulma.min.css` на час (change `raspisatr-static-delivery`),
  файл теперь `404`; страницы входа/регистрации/восстановления его больше
  не запрашивают (CSS инлайн), так что битых стилей не будет.
- **Hook-Job'ы**: пересоздание `raspisatr-migrate`/`-crm` запускает goose
  на живой БД; новых миграций нет (change 87 — только `internal/webui`),
  поэтому ожидается no-op; при неожиданной ошибке Job остаётся `Failed` и
  не влияет на поды (миграции в кластере не запускаются бинарём).
- **`gzip` в sidecar + gzip в `webui`**: двойного сжатия нет — nginx не
  сжимает ответ с уже выставленным `Content-Encoding`.
- **TopoLVM, ёмкость `nuc3`, IP-план, MikroTik/Cloudflare/TLS**: не
  затрагиваются.

## Проверка принципов проекта

| Гейт `.clinerules/SDD.md` | Статус |
| --- | --- |
| Spec-First: change с proposal/design/specs/tasks до кода | да, артефакты этого change |
| Воспроизводимость и пины: тег `v0.9.0-29-g9ae3535` в registry, проверено `tags/list` 27.12.2026; новых образов/дайджестов нет | да |
| Идемпотентность и обратимость: `kubectl apply`/`kustomize build`, откат в разделе выше | да |
| Проверяемость: каждый сценарий спеки — команда с ожидаемым выводом | да |
| Документация на русском, без секретов | да |
| IP-план: новых подсетей/адресов/портов нет | да |
| Топология: одновременного простоя двух нод нет (перекаты по одному поду) | да |
| Хранилище: TopoLVM не затрагивается | да |
| Закрытый контур: образы из локального registry | да |
| Учёт сложности: бамп тега + удаление одного location в ConfigMap | да |

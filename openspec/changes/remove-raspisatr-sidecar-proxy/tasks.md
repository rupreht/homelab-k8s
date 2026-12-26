# Tasks

## 1. Планирование

- [ ] 1.1 Создать артефакты change (`proposal.md`, `design.md`,
  `specs/network/raspisatr-pod-perimeter/spec.md`, `tasks.md`); проверка:
  `openspec validate remove-raspisatr-sidecar-proxy --strict` → valid.

## 2. Образы, слушатели и снятие sidecar-прокси [US1]

- [ ] 2.1 `k8s/raspisatr/kustomization.yaml`: у всех девяти образов
  `raspisatr/*` `newTag: 1de5fdc → v0.9.0-26-g20ee5dd`; удалить запись
  образа `192.168.88.210:5000/library/nginx-unprivileged` (с `digest`).
  Проверка:
  `rg -n 'newTag|nginx-unprivileged' k8s/raspisatr/kustomization.yaml` →
  9 строк `newTag: v0.9.0-26-g20ee5dd`, `nginx-unprivileged` отсутствует.
- [ ] 2.2 `k8s/raspisatr/configmaps.yaml`: `TRANSPORT_ADDR: ":8085"`,
  `DIALOG_HTTP_ADDR: ":8086"`, `WEBUI_ADDR: ":8091"`; удалить ConfigMap
  `raspisatr-proxy` и комментарии про sidecar-прокси. Проверка:
  `rg -n '18085|18086|18091|raspisatr-proxy|sidecar' k8s/raspisatr/configmaps.yaml`
  → пусто.
- [ ] 2.3 `k8s/raspisatr/api.yaml`: удалить контейнер `proxy`, том
  `proxy-conf` и порт `internal-proxy`; добавить `containerPort: 8085`
  (`name: internal`) у контейнера `api`; у Service `api` порт `internal`
  `targetPort: 18085 → 8085`; пробы: readiness `httpGet /healthz:8080`
  `timeoutSeconds: 12`, liveness `httpGet /livez:8080` `timeoutSeconds: 12`.
  Проверка: `kustomize build k8s/raspisatr` без ошибок и
  `rg -n 'proxy|18085' k8s/raspisatr/api.yaml` → пусто.
- [ ] 2.4 `k8s/raspisatr/dialog-service.yaml`: удалить контейнер `proxy`,
  том `proxy-conf` и порт прокси; пробы — readiness
  `httpGet /healthz:8086`, liveness `httpGet /livez:8086`
  (`timeoutSeconds: 12`); у Service `dialog-service` `targetPort: 18086 →
  8086`. Проверка: `rg -n 'proxy|18086|tcpSocket' k8s/raspisatr/dialog-service.yaml`
  → пусто.
- [ ] 2.5 `k8s/raspisatr/webui.yaml` (вариант A design D-4 — после
  app-change в `raspisatr`; вариант B — сразу): удалить контейнер `proxy`,
  том `proxy-conf`, порт прокси; пробы — readiness
  `httpGet /healthz:8091`, liveness `httpGet /livez:8091`
  (`timeoutSeconds: 12`); у Service `webui` `targetPort: 18091 → 8091`.
  Проверка: `rg -n 'proxy|18091' k8s/raspisatr/webui.yaml` → пусто.
- [ ] 2.6 `k8s/raspisatr/ops.yaml`: liveness `httpGet /livez:8090`,
  readiness `httpGet /healthz:8090` `timeoutSeconds: 12`; комментарий про
  sidecar api убрать. Проверка:
  `rg -n 'livez|timeoutSeconds' k8s/raspisatr/ops.yaml` → обе пробы и
  `timeoutSeconds: 12`.

## 3. Периметр: CiliumNetworkPolicy [US2]

- [ ] 3.1 Создать `k8s/raspisatr/network-policy.yaml` (четыре
  `CiliumNetworkPolicy`: `raspisatr-api-internal`, `raspisatr-dialog`,
  `raspisatr-webui`, `raspisatr-ops`) по таблице design D-3 и добавить
  файл в `resources` `k8s/raspisatr/kustomization.yaml`. Проверка:
  `kustomize build k8s/raspisatr | rg -c 'kind: CiliumNetworkPolicy'` → `4`.
- [ ] 3.2 Применить политики до переката:
  `kubectl apply -f k8s/raspisatr/network-policy.yaml`; проверка:
  `kubectl -n dev-raspisatr get cnp` → 4 политики `VALID=True`.
- [ ] 3.3 Проверить периметр: из пода `webui`
  `curl -s -o /dev/null -w '%{http_code}\n' http://api:8085/healthz` → `200`;
  из пода в `monitoring` тот же запрос с `-m 3` → `000`; запрос из
  `monitoring` к `dialog-service:8086` с `-m 3` → `000`. Факт записать в
  README.

## 4. Применение и проверка стенда [US3]

- [ ] 4.1 Применить набор:
  `kustomize build k8s/raspisatr | kubectl apply -f -` (или после PR —
  `argocd app sync raspisatr`); дождаться
  `kubectl -n dev-raspisatr rollout status deploy/api deploy/dialog-service deploy/webui deploy/ops`.
  Проверка: `kubectl -n dev-raspisatr get pods -o custom-columns='NAME:.metadata.name,NODE:.spec.nodeName,CONTAINERS:.spec.containers[*].name,READY:.status.containerStatuses[*].ready'`
  → у `api-*`/`dialog-service-*` по одному контейнеру, реплики на `nuc1` и
  `nuc2`, все `true`.
- [ ] 4.2 Проверить публичный вход:
  `curl -sS -o /dev/null -w '%{http_code}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login`
  → `200`; вход в панель под `ADMIN_LOGIN` работает, ошибок в логах
  `webui`/`api` нет (`kubectl -n dev-raspisatr logs deploy/api --tail=50`).
- [ ] 4.3 Проверить метрики: в VMSelect (порт-форвард
  `svc/vmselect-metrics 8481:8481`)
  `up{namespace="dev-raspisatr",service="api"} == 1` → оба пода `api-*`
  со значением `1`; `raspisatr_http_requests_total` растёт после запроса к
  `/app/login`.
- [ ] 4.4 Проверить лимит входа webui по design D-4 (для варианта A —
  sidecar `webui` ещё стоит, поведение прежнее; для варианта B —
  зафиксировать в README, что ключ лимита = IP ingress-прокси до
  app-change в `raspisatr`).

## 5. Доводка

- [ ] 5.1 Обновить `k8s/raspisatr/README.md`: таблица «Файлы»
  (`kustomization.yaml`, `configmaps.yaml`, `api.yaml`,
  `dialog-service.yaml`, `webui.yaml`, `ops.yaml`, новый
  `network-policy.yaml`), раздел «Проверка» (команды из сценариев спеки с
  «Ожидаемо: …»), убрать упоминания sidecar-прокси и портов
  `18085`/`18086`/`18091`.
- [ ] 5.2 Обновить `docs/plan.md` (строка состояния `dev-raspisatr`: тег
  `v0.9.0-26-g20ee5dd`, без sidecar-прокси) и `docs/versions.md` (пин
  тега образов + факт проверки 26.12.2026).
- [ ] 5.3 Проверить идемпотентность (повторный `kustomize build
  k8s/raspisatr | kubectl apply -f -` → `unchanged`) и откат по design
  («Порядок применения и откат»); отметить фактический результат.
- [ ] 5.4 `openspec validate --all --strict` → valid; архивировать change
  (`openspec archive remove-raspisatr-sidecar-proxy`), спека
  `network/raspisatr-pod-perimeter` появляется в `openspec/specs/`.

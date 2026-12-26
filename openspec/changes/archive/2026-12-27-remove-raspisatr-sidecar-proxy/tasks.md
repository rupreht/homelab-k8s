# Tasks

## 1. Планирование

- [x] 1.1 Создать артефакты change (`proposal.md`, `design.md`,
  `specs/network/raspisatr-pod-perimeter/spec.md`, `tasks.md`); проверка:
  `openspec validate remove-raspisatr-sidecar-proxy --strict` → valid.
  **Выполнено**: `Change 'remove-raspisatr-sidecar-proxy' is valid`;
  оператор 26.12.2026 выбрал вариант A (design D-4), источники периметра
  сверены с `raspisatr/docs/services.md`.

## 2. Образы, слушатели и снятие sidecar-прокси [US1]

- [x] 2.1 `k8s/raspisatr/kustomization.yaml`: у всех девяти образов
  `raspisatr/*` `newTag: 1de5fdc → v0.9.0-26-g20ee5dd`; образ
  `library/nginx-unprivileged` оставить (sidecar `webui`, вариант A).
  Проверка: `rg -n 'newTag|nginx-unprivileged' k8s/raspisatr/kustomization.yaml`
  → 9 строк `newTag: v0.9.0-26-g20ee5dd`, `nginx-unprivileged` на месте.
  **Выполнено**: 9 тегов `v0.9.0-26-g20ee5dd`; `nginx-unprivileged` с
  дайджестом оставлен с комментарием про `webui`.
- [x] 2.2 `k8s/raspisatr/configmaps.yaml`: `TRANSPORT_ADDR: ":8085"`,
  `DIALOG_HTTP_ADDR: ":8086"`; из ConfigMap `raspisatr-proxy` удалить
  `api.conf` и `dialog.conf` (оставить `webui.conf`), комментарии про
  sidecar-прокси поправить. Проверка:
  `rg -n '18085|18086|api\.conf|dialog\.conf' k8s/raspisatr/configmaps.yaml`
  → пусто, `webui.conf` на месте.
- [x] 2.3 `k8s/raspisatr/api.yaml`: удалить контейнер `proxy`, том
  `proxy-conf` и порт `internal-proxy`; добавить `containerPort: 8085`
  (`name: internal`) у контейнера `api`; у Service `api` порт `internal`
  `targetPort: 18085 → 8085`; пробы: readiness `httpGet /healthz:8080`
  `timeoutSeconds: 12`, liveness `httpGet /livez:8080` `timeoutSeconds: 12`.
  Проверка: `kubectl kustomize k8s/raspisatr` без ошибок и
  `rg -n 'proxy|18085' k8s/raspisatr/api.yaml` → только комментарии об
  истории change. **Выполнено**: контейнер один (`api`), `internal: 8085`,
  Service `8085 → 8085`, пробы `httpGet /healthz:8080` и `/livez:8080`
  (`timeoutSeconds: 12`); в кластере `api=api,`.
- [x] 2.4 `k8s/raspisatr/dialog-service.yaml`: удалить контейнер `proxy`,
  том `proxy-conf` и порт прокси; пробы — readiness
  `httpGet /healthz:8086`, liveness `httpGet /livez:8086`
  (`timeoutSeconds: 12`); у Service `dialog-service` `targetPort: 18086 →
  8086`. Проверка: `rg -n 'proxy|18086|tcpSocket' k8s/raspisatr/dialog-service.yaml`
  → пусто.
- [x] 2.5 `k8s/raspisatr/webui.yaml`: не трогается — вариант A, sidecar
  `webui` остаётся до app-change в `raspisatr` (D-4); в шапке файла
  зафиксирована причина. Проверка:
  `rg -n 'name: proxy' k8s/raspisatr/webui.yaml` → одна строка (sidecar на
  месте). **Выполнено**: шапка `webui.yaml` и `configmaps.yaml` дополнена
  причиной (D-4 вариант A), sidecar и Service `8091 → 18091` оставлены.
- [x] 2.6 `k8s/raspisatr/ops.yaml`: liveness `httpGet /livez:8090`,
  readiness `httpGet /healthz:8090` `timeoutSeconds: 12`; комментарий про
  sidecar api убрать. Проверка:
  `rg -n 'livez|timeoutSeconds' k8s/raspisatr/ops.yaml` → обе пробы и
  `timeoutSeconds: 12`.

## 3. Периметр: CiliumNetworkPolicy [US2]

- [x] 3.1 Создать `k8s/raspisatr/network-policy.yaml` (четыре
  `CiliumNetworkPolicy`: `raspisatr-api-internal`, `raspisatr-dialog`,
  `raspisatr-webui`, `raspisatr-ops`) по таблице design D-3 (источники —
  `raspisatr/docs/services.md`) и добавить файл в `resources`
  `k8s/raspisatr/kustomization.yaml`. Проверка:
  `kustomize build k8s/raspisatr | rg -c 'kind: CiliumNetworkPolicy'` → `4`.
- [x] 3.2 Применить политики до переката:
  `kubectl apply -f k8s/raspisatr/network-policy.yaml`; проверка:
  `kubectl -n dev-raspisatr get cnp` → 4 политики `VALID=True`.
  **Выполнено** (26.12.2026): применено до переката, все 4 `VALID=True`.
- [x] 3.3 Проверить периметр: из пода `webui`
  `curl -s -o /dev/null -w '%{http_code}\n' http://api:8085/healthz` → `200`;
  из пода в `monitoring` тот же запрос с `-m 3` → `000`; запрос из
  `monitoring` к `dialog-service:8086` с `-m 3` → `000`. Факт записать в
  README. **Выполнено** (26.12.2026, временные busybox-поды из приватного
  registry): под с метками `webui` → `api:8085/healthz` `200 {"status":"ok"}`,
  `dialog:8086` и `api:8080` — timeout; под с метками `api` (с толерацией
  taint `dedicated=blocked`, т.к. hard anti-affinity не пускает на
  `nuc1`/`nuc2`) → `dialog:8086/healthz` `200 {"status":"ok"}`; под в
  `monitoring` → `api:8085` и `dialog:8086` — timeout.

## 4. Применение и проверка стенда [US3]

- [x] 4.1 Применить набор:
  `kustomize build k8s/raspisatr | kubectl apply -f -`; дождаться
  `kubectl -n dev-raspisatr rollout status deploy/api deploy/dialog-service deploy/ops`.
  Проверка: `kubectl -n dev-raspisatr get pods -o custom-columns='NAME:.metadata.name,NODE:.spec.nodeName,CONTAINERS:.spec.containers[*].name,READY:.status.containerStatuses[*].ready'`
  → у `api-*`/`dialog-service-*` по одному контейнеру, реплики на `nuc1` и
  `nuc2`, все `true`. **Выполнено** (26.12.2026): `api-*` (2, `nuc1`/`nuc2`,
  контейнер `api`), `dialog-service-*` (2, `nuc1`/`nuc2`, контейнер
  `dialog-service`), `ops-*` (1, `nuc2`), `webui-*` (1, `nuc2`,
  `webui,proxy`) — все `READY=true`; hook-Job'ы `raspisatr-migrate`/`-crm`
  пересозданы под новый тег (`kubectl delete job` + apply), оба `Complete`.
- [x] 4.2 Проверить публичный вход:
  `curl -sS -o /dev/null -w '%{http_code}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login`
  → `200`; ошибок в логах `webui`/`api`/`dialog-service` нет
  (`kubectl -n dev-raspisatr logs deploy/api --tail=50`).
  **Выполнено** (26.12.2026): `GET /app/login` → `200`, `POST /app/login`
  (неверные креды) → `200` (страница ошибки, внутренний вызов webui→api
  прошёл), `/media/x` → `404` (приложение), в логах `api`/`dialog-service`
  ошибок контуров нет (только прежние `resync` без кред ботов Stage 2).
- [x] 4.3 Проверить метрики: в VMSelect (порт-форвард
  `svc/vmselect-metrics 8481:8481`)
  `up{namespace="dev-raspisatr",service="api"} == 1` → оба пода `api-*`
  со значением `1`. **Выполнено** (26.12.2026): `up` = `1` для
  `api-f6b76698c-775jj` (`nuc1`) и `api-f6b76698c-llk2w` (`nuc2`); в логах
  `api` запросы `/metrics` от подов `monitoring` — `200`.
- [x] 4.4 Проверить лимит входа `webui`: вариант A — sidecar `webui`
  остаётся, поведение прежнее (ключ лимита — реальный IP клиента из
  `X-Forwarded-For`); зафиксировать в README, что снятие sidecar `webui` —
  следующий шаг после app-change в `raspisatr`. **Выполнено**: поведение
  прежнее (`POST /app/login` через sidecar `webui` — `200`), ограничение
  зафиксировано в `k8s/raspisatr/README.md` («Ограничения Stage 1»).

## 5. Доводка

- [x] 5.1 Обновить `k8s/raspisatr/README.md`: таблица «Файлы»
  (`kustomization.yaml`, `configmaps.yaml`, `api.yaml`,
  `dialog-service.yaml`, `ops.yaml`, новый `network-policy.yaml`), раздел
  «Проверка» (команды из сценариев спеки с «Ожидаемо: …»), убрать
  упоминания sidecar-прокси у `api`/`dialog-service` и портов
  `18085`/`18086` (у `webui` sidecar и `18091` описать как временные).
  **Выполнено**: таблица «Файлы», блок команд периметра в «Проверке»,
  ограничение про sidecar `webui`.
- [x] 5.2 Обновить `docs/plan.md` (строка состояния `dev-raspisatr`: тег
  `v0.9.0-26-g20ee5dd`, `api`/`dialog-service` без sidecar-прокси, периметр
  CiliumNetworkPolicy) и `docs/versions.md` (пин тега образов + факт
  проверки 26.12.2026).
- [x] 5.3 Проверить идемпотентность (повторный `kustomize build
  k8s/raspisatr | kubectl apply -f -` → `unchanged`) и откат по design
  («Порядок применения и откат»); отметить фактический результат.
  **Выполнено** (26.12.2026): повторный `kubectl apply -f /tmp/raspisatr.yaml`
  → `kubectl diff` пуст (идемпотентно); откат — `git revert` + apply набора
  + `kubectl delete -f k8s/raspisatr/network-policy.yaml` (не проверялся на
  живом кластере: возврат sidecar-версии манифестов равнозначен уже
  проверенному состоянию до change, помечено как непроверенный).
- [x] 5.4 `openspec validate --all --strict` → valid; архивировать change
  (`openspec archive remove-raspisatr-sidecar-proxy`), спека
  `network/raspisatr-pod-perimeter` появляется в `openspec/specs/`.
  **Выполнено**: `openspec validate --all --strict` чистый, change
  заархивирован.

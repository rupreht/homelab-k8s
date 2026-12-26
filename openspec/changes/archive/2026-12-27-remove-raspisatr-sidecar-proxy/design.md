# Design: снятие sidecar-прокси в `dev-raspisatr`

## Целевая среда

- Кластер homelab: 3× Intel NUC (`nuc1`/`nuc2` — рабочие для raspisatr,
  `nuc3` отгорожена taint `dedicated=blocked:NoSchedule`), kubeadm v1.36.8,
  Cilium 1.20.5 (tunnel VXLAN, Gateway API, LB IPAM, BGP), PSA `restricted`,
  namespace `dev-raspisatr`, Argo CD приложение `raspisatr` (синк ручной).
- Факты на 26.12.2026 (живой кластер):
  - `deployment/api`, `deployment/dialog-service`, `deployment/webui` —
    по 2 контейнера (юнит + `proxy` `nginx-unprivileged`), образы
    `raspisatr/*:1de5fdc`;
  - в namespace единственная CiliumNetworkPolicy — `valkey` (от оператора
    hyperspike), своей политики у прикладных подов нет;
  - трафик Cilium Gateway → backend приходит с identity `reserved:ingress`
    (проверено `cilium-dbg monitor --type trace`: `identity ingress->…` на
    `webui:18091`, src `10.42.2.72`), трафик kubelet-проб — с identity
    `host`; `cilium-envoy` работает как host-network DaemonSet;
  - `CiliumGatewayClassConfig` (`v2alpha1`) не умеет менять заголовки
    запроса (только `httpOptions.grpcWebTranslation` и
    `envoy.serverHeaderTransformation`, проверено `kubectl explain`);
  - registry `192.168.88.210:5000`: у всех девяти образов `raspisatr/*`
    есть тег `v0.9.0-26-g20ee5dd` (`/v2/raspisatr/api/tags/list`).

## Пины и поставка (закрытый контур)

- Образы raspisatr: `v0.9.0-26-g20ee5dd` (registry `192.168.88.210:5000`,
  = HEAD репозитория `raspisatr` `20ee5dd`, включает change
  `86-cluster-runtime` / коммит `9de7511`: петля снята, `X-Real-IP`
  принимается с любого адреса, `/livez` у всех бинарей, `/healthz` у
  `dialog-service`). Тег проверен `tags/list` 26.12.2026.
- Образ `192.168.88.210:5000/library/nginx-unprivileged:1.29-alpine@sha256:805970…`
  остаётся в `kustomization.yaml` только для sidecar'а `webui` (снимается
  вместе с ним после app-change, design D-4 вариант A); новых внешних
  образов не добавляется.
- Закрытый контур не нарушается: новых загрузок из интернета нет.

## Решения

### D-1. Слушатели `api` и `dialog-service` — pod-IP (`:PORT`), без sidecar-прокси

`TRANSPORT_ADDR: ":8085"` (api), `DIALOG_HTTP_ADDR: ":8086"`
(dialog-service) — как предписывает контракт `deploy/k8s/README.md`.
Контейнеры `proxy`, тома `proxy-conf`, порты `18085`/`18086` и конфиги
`api.conf`/`dialog.conf` в ConfigMap `raspisatr-proxy` удаляются; Service'ы
`api` (internal), `dialog-service` смотрят на порты юнитов (`8085`/`8086`).
`containerPort` юнита приводится к его порту (у `api` добавляется
`internal: 8085`).

`webui` со своим sidecar (`18091 → 8091`, `webui.conf` остаётся в
ConfigMap `raspisatr-proxy`) в этом change не трогается: без sidecar
`webui` теряет `X-Real-IP` (см. D-4, вариант A, подтверждён оператором
26.12.2026).

*Почему не оставлять прокси:* он не даёт периметра (принимает запрос из
любого пода кластера и переотправляет с петли, loopback-guard проходит),
а стоит лишнего контейнера, образа, ConfigMap и расхождения портов; сам
loopback-guard снят в change 86 `raspisatr`.

### D-2. Пробы — на порту юнита: readiness `/healthz`, liveness `/livez`

- `api`: readiness `httpGet /healthz:8080`, liveness `httpGet /livez:8080`
  (контрольная поверхность; `/healthz` пингует БД, `/livez` — нет).
- `dialog-service`: readiness `httpGet /healthz:8086`, liveness
  `httpGet /livez:8086` (раньше был `tcpSocket` на прокси — юнит получил
  `/healthz` и `/livez` в change 86).
- `ops`: readiness `httpGet /healthz:8090`, liveness `httpGet /livez:8090`.
- `webui`: пробы остаются на прокси `18091` до снятия sidecar (D-4 A).
- Всем пробам `timeoutSeconds: 12`: у `api`/`ops` `/healthz` пингует пул
  PostgreSQL с внутренним дедлайном 10 с (контракт `deploy/k8s/README.md`),
  дефолтная секунда давала бы ложные провалы readiness.

### D-3. Периметр — CiliumNetworkPolicy в `dev-raspisatr`

Новый `k8s/raspisatr/network-policy.yaml` (четыре `CiliumNetworkPolicy`,
только `ingress` — egress не ограничиваем, чтобы не ломать DNS, CNPG,
Valkey и будущие выходы в интернет):

| Политика (endpointSelector) | Кому и на какой порт |
| --- | --- |
| `raspisatr-api-internal` (`app.kubernetes.io/name=raspisatr-api`) | `8085` — подам namespace `dev-raspisatr` с меткой `app.kubernetes.io/name in [raspisatr-webui, raspisatr-ops, raspisatr-dialog-service, raspisatr-bot-telegram, raspisatr-bot-max, raspisatr-billing-driver-yookassa]` (периферия по `raspisatr/docs/services.md`); `8080` — `fromEntities: [ingress]` (публичные пути Gateway), namespace `monitoring` (скрейп `/metrics`), `fromEntities: [host]` (пробы kubelet) |
| `raspisatr-dialog` (`app.kubernetes.io/name=raspisatr-dialog-service`) | `8086` — только подам `app.kubernetes.io/name=raspisatr-api` в этом namespace; `host` (пробы kubelet) |
| `raspisatr-webui` (`app.kubernetes.io/name=raspisatr-webui`) | `18091` (сейчас, через sidecar) и `8091` (после снятия sidecar) — `fromEntities: [ingress]`; `host` (пробы kubelet) |
| `raspisatr-ops` (`app.kubernetes.io/name=raspisatr-ops`) | `8090` — только `fromEntities: [host]` (пробы kubelet) |

*Почему `fromEntities: [ingress]`:* Cilium Gateway (Envoy) ходит в backend с
identity `reserved:ingress` (проверено `cilium-dbg monitor` 26.12.2026);
это точнее, чем `host`/`remote-node`, и не открывает порты любому
процессу на нодах. Пробы kubelet приходят с локальной ноды (identity
`host`).

*Почему не `CiliumClusterwideNetworkPolicy`:* политика нужна только этому
namespace; clusterwide-политика затронула бы чужие поды.

*Что остаётся доступным (согласовано с оператором 26.12.2026, источники —
`raspisatr/docs/services.md`):* поды namespace `dev-raspisatr`
(`webui`, `ops`, `dialog-service`, `bot-telegram`, `bot-max`,
`billing-driver-yookassa`) → `api:8085`; `api` → `dialog-service:8086`;
Cilium Gateway → `webui:18091`/`8091` и `api:8080`; VMAgent (`monitoring`) →
`api:8080` `/metrics`; kubelet (ноды) → пробы `api:8080`,
`dialog-service:8086`, `webui:18091`, `ops:8090`. Всё остальное (в т.ч.
поды других namespace и поды `monitoring`, кроме скрейпа `api:8080`) —
закрыто. `mail-relay` в списке нет: он не ходит в `api` (наоборот, `api`
ходит в него, но `MAIL_RELAY_URL` в dev пуст).

### D-4. Адрес клиента для лимита входа `webui` (требует решения оператора)

*Факт.* `server.TrustedClientIP` в `raspisatr` читает только `X-Real-IP`,
иначе берёт `r.RemoteAddr`. Сейчас `X-Real-IP` ставит sidecar `webui` из
`X-Forwarded-For` Gateway (доверяя только pod-сети `10.42.0.0/16`). Без
sidecar запрос приходит от Envoy (identity `ingress`, `RemoteAddr` — адрес
ingress-прокси, не клиента): Gateway ставит `X-Forwarded-For` (и
`X-Envoy-External-Address` для внешних клиентов), но **не** `X-Real-IP`;
настроить заголовок в `CiliumGatewayClassConfig` нельзя. Лимит попыток
входа (4 неудачных на ключ) схлопнется на 3 ключа — по IP ingress-прокси
на ноду: чужой перебор блокирует вход всем, кто попал на ту же ноду.

- **Вариант A (решение оператора 26.12.2026):** снять sidecar `api` и
  `dialog-service` этим change; sidecar `webui` оставить до отдельного
  change в `raspisatr` (webui читает адрес клиента из доверенного
  заголовка Gateway — последний хоп `X-Forwarded-For` или
  `X-Envoy-External-Address`, с валидацией IP), после сборки нового тега
  образов sidecar `webui` снимается отдельным шагом.
- **Вариант B:** снять все три sidecar'а сразу, приняв деградацию лимита
  входа (ключ — IP ingress-прокси) до app-change в `raspisatr` — отклонён
  оператором.
- **Вариант C:** оставить sidecar `webui` навсегда — отклонён (цель —
  избавиться от sidecar-прокси).

## Порядок применения и откат

Порядок (после PR в `main`):

1. `kubectl apply -f k8s/raspisatr/network-policy.yaml` (политики до
   переката, чтобы новые порты не оказались открытыми).
2. `kustomize build k8s/raspisatr | kubectl apply -f -` либо
   `argocd app sync raspisatr` (ручной синк, без prune).
3. Дождаться `kubectl -n dev-raspisatr rollout status deploy/api
   deploy/dialog-service deploy/webui` (RollingUpdate `maxUnavailable: 1`,
   hard anti-affinity по hostname — вторая реплика встанет на свободную
   ноду `nuc1`/`nuc2`).

Откат:

1. `git revert` коммита change → `kustomize build k8s/raspisatr |
   kubectl apply -f -` (возвращает контейнеры `proxy`, ConfigMap
   `raspisatr-proxy`, Service `targetPort` `18085`/`18086`/`18091` и тег
   `1de5fdc`).
2. `kubectl -n dev-raspisatr delete ciliumnetworkpolicy raspisatr-api-internal
   raspisatr-dialog raspisatr-webui raspisatr-ops` (или `kubectl delete -f
   k8s/raspisatr/network-policy.yaml`).
3. Остаётся: PVC/Secret/ConfigMap данных не затрагиваются; после отката
   поды снова работают через sidecar на образе `1de5fdc`.

## Риски

- **Лимит попыток входа webui (D-4)**: при варианте A деградации нет
  (sidecar `webui` остаётся до app-change в `raspisatr`).
- **Периметр (D-3) строже текущего состояния**: сегодня внутренние порты
  доступны любому поду кластера через прокси; после change — только
  перечисленным источникам. Если забыть источник (например, будущий
  `bot-max` или m2m-путь `/internal/transports/*` от внешнего front
  nginx), вызовы получат timeout. Список источников — в D-3; расширение —
  правкой `network-policy.yaml`.
- **Пробы kubelet** идут с identity `host`; при смене CNI/режима политик
  (например, отключение `enable-policy`) поведение изменится — проверка в
  сценариях спеки.
- **Кворум etcd/топология**: change не трогает ноды и control-plane;
  перекат Deployment'ов идёт по одному поду (`maxUnavailable: 1`), обе
  реплики `api`/`dialog-service` остаются на разных нодах (`nuc1`/`nuc2`).
- **TopoLVM**: PVC не затрагиваются.
- **Ёмкость `nuc3`**: не затрагивается (`nodeAffinity` фиксирует
  `nuc1`/`nuc2`); снятие sidecar'ов даже снижает потребление (минус
  ~20m CPU / 24Mi на под).
- **Образ `v0.9.0-26-g20ee5dd`**: тег уже в registry, но это HEAD ветки
  `k8s-deploy` `raspisatr`; перед применением сверить, что он включает
  `9de7511` (`git merge-base --is-ancestor 9de7511 v0.9.0-26-g20ee5dd` —
  тег указывает на `20ee5dd`, `9de7511` его предок).

## Проверка принципов проекта

| Гейт `.clinerules/SDD.md` | Статус |
| --- | --- |
| Spec-First: change с proposal/design/specs/tasks до кода | да, артефакты этого change |
| Воспроизводимость и пины: тег образа фиксирован, дайджест nginx удаляется | да (`v0.9.0-26-g20ee5dd` из registry, проверено 26.12.2026) |
| Идемпотентность и обратимость: `kubectl apply`/`kustomize build`, откат в разделе выше | да |
| Проверяемость: каждый сценарий спеки — команда с ожидаемым выводом | да |
| Документация на русском, без секретов | да |
| IP-план: новых подсетей/адресов нет | да |
| Топология: одновременного простоя двух нод нет | да |
| Хранилище: TopoLVM не затрагивается | да |
| Закрытый контур: новых внешних образов нет, nginx удаляется | да |
| Учёт сложности: новая CiliumNetworkPolicy и решение D-4 требуют явного согласования оператора | зафиксировано в D-3/D-4 и в ответе оператору |

# Proposal: убрать sidecar-прокси из подов `dev-raspisatr`

## Why

В `dev-raspisatr` поды `api`, `dialog-service` и `webui` держат второй
контейнер — sidecar-прокси `nginx-unprivileged` (design `k8s-deploy` D-6,
change `raspisatr-letsencrypt-tls`/`raspisatr-public-ingress` эпохи, образ
`1de5fdc`). Он появился как обход loopback-инварианта: юниты слушали
`127.0.0.1` и отклоняли запросы не с петли (ADR-0023), а прокси принимал
запрос на pod-IP и переотправлял его на петлю.

Обход больше не нужен. В репозитории `raspisatr` change
`86-cluster-runtime` (22.12.2026, коммит `9de7511`) снял проверку «только с
петли» из всех внутренних контуров, разрешил `X-Real-IP` с любого адреса
соединения, добавил `/livez` всем бинарям и `/healthz` у `dialog-service`, а
контракт `deploy/k8s/README.md` прямо предписывает в кластере адреса
слушателей `:PORT` на pod-IP и NetworkPolicy как периметр. Образ с этими
изменениями уже в приватном registry: тег `v0.9.0-26-g20ee5dd` (HEAD
`raspisatr`, включает `9de7511`), тогда как развёрнутый `1de5fdc` собран до
change 86.

Цена sidecar'а сейчас:

- три лишних контейнера и третьего образа (`nginx-unprivileged`) в подах,
  ConfigMap `raspisatr-proxy` с тремя nginx-конфигами;
- расхождение портов: Service `api:8085` → `18085`, `dialog-service:8086` →
  `18086`, `webui:8091` → `18091`; пробы `webui` и `dialog-service` идут
  через прокси, а не через юнит;
- периметром прокси всё равно не был: он принимал запрос из любого пода
  кластера и переотправлял его с петли, то есть loopback-guard проходил
  насквозь; настоящей границы (NetworkPolicy) в namespace нет.

## What Changes

- `k8s/raspisatr/kustomization.yaml`: тег всех девяти образов
  `1de5fdc` → `v0.9.0-26-g20ee5dd`; образ
  `library/nginx-unprivileged` остаётся — он нужен sidecar'у `webui` до
  app-change в `raspisatr` (design D-4, вариант A).
- `k8s/raspisatr/configmaps.yaml`: слушатели `api` и `dialog-service`
  переводятся на pod-IP (`TRANSPORT_ADDR: ":8085"`,
  `DIALOG_HTTP_ADDR: ":8086"`); из ConfigMap `raspisatr-proxy` удаляются
  `api.conf` и `dialog.conf`, остаётся `webui.conf`.
- `k8s/raspisatr/api.yaml`, `dialog-service.yaml`: удаляются контейнер
  `proxy`, том `proxy-conf` и порты прокси; Service'ы смотрят на порты
  юнитов (`api` internal `8085`, `dialog-service` `8086`); пробы —
  `httpGet /healthz` и `/livez` на порту юнита (`timeoutSeconds: 12`, у
  `api` — пинг БД до 10 с). `webui` со своим sidecar не трогается
  (вариант A: снимается отдельным шагом после app-change в `raspisatr`).
- `k8s/raspisatr/ops.yaml`: liveness `/livez`, readiness `/healthz` с
  `timeoutSeconds: 12` (по контракту `deploy/k8s/README.md`).
- новый `k8s/raspisatr/network-policy.yaml`: CiliumNetworkPolicy —
  внутренний контур `api:8085` доступен только периферии namespace по
  `docs/services.md` (`webui`, `ops`, `dialog-service`, `bot-telegram`,
  `bot-max`, `billing-driver-yookassa`), `dialog-service:8086` — только
  `api`, публичные порты (`api:8080`, `webui:18091`/`8091`) — только
  identity `ingress` (Cilium Gateway), скрейп метрик — из `monitoring`,
  пробы kubelet — от `host`.
- документация: `k8s/raspisatr/README.md`, `docs/plan.md`,
  `docs/versions.md` (пин тега и факт проверки).
- спецификация: новая capability `network/raspisatr-pod-perimeter`.

## Capabilities

### New Capabilities

- `network/raspisatr-pod-perimeter`: `api` и `dialog-service` в
  `dev-raspisatr` без sidecar-прокси, юниты слушают pod-IP на портах
  Service'ов, пробы идут на порт юнита, а границу доступа держит
  CiliumNetworkPolicy.

### Modified Capabilities

- нет (существующие спеки `network/public-ingress`,
  `cluster/node-memory-resilience`, `access/developer-access` описывают
  маршруты, размещение и доступ и не меняются).

## Impact

- Затрагиваемые пути: `k8s/raspisatr/` (`kustomization.yaml`,
  `configmaps.yaml`, `api.yaml`, `dialog-service.yaml`, `webui.yaml`,
  `ops.yaml`, новый `network-policy.yaml`, `README.md`), `docs/plan.md`,
  `docs/versions.md`, `openspec/`.
- Живой кластер (`dev-raspisatr`): Deployment'ы `api`, `dialog-service`,
  `webui` перекатываются (RollingUpdate `maxUnavailable: 1`, anti-affinity
  по hostname сохраняется); Service'ы меняют `targetPort`; добавляется
  CiliumNetworkPolicy. Публичные маршруты (`HTTPRoute`), TLS, MikroTik,
  Cloudflare, секреты, квоты, PVC — не меняются.
- Внешние эффекты: нет новых DNS-имён, LB-IP и портов; наружу по-прежнему
  опубликованы только пути webui/api через `public-gateway`.

## Вне области

- Изменение кода `raspisatr` (в том числе разбор адреса клиента из
  `X-Forwarded-For`/`X-Envoy-External-Address` для лимита попыток входа —
  отдельный change в репозитории `raspisatr`; после него снимается sidecar
  `webui`, вариант A design D-4).
- mTLS между внутренними контурами (ADR-0023, «остаётся на потом»).
- Включение выключенных юнитов (`bot-telegram`, `bot-max`, `mail-relay`,
  `billing-driver-yookassa`) и их сетевые политики.
- Правка публичных `HTTPRoute`, Gateway, TLS, правил MikroTik и Cloudflare.
- Правка `k8s/raspisatr/migrate-jobs.yaml` и `disabled-units.yaml`
  (там нет sidecar-прокси; тег образов меняется только в
  `kustomization.yaml`).

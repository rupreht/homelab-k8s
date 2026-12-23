# Proposal

## Why

Командам (dev-тенанты и приложения кластера) нужен декларативный способ завести
себе key-value хранилище (кэш, сессии, счётчики, очереди), но в кластере нет ни
оператора, ни платформенного инстанса: единственный Redis встроен в Argo CD
(`argocd-redis`) и приложениям недоступен. Платформа ставит **только
Valkey-оператор** и даёт проверенный пример: с этого момента команда сама
заказывает `Valkey` в своём namespace (`kubectl apply` CR), без участия
администратора и без общего на всех инстанса.

## What Changes

- Установка Valkey-оператора (hyperspike/valkey-operator 0.6.0) в namespace
  `valkey-operator-system`: CRD (`valkeys`, `valkeyusers`, …), образы из
  приватного registry по дайджесту, чарт из офлайн-набора; оператор следит за
  всеми namespace (`watchNamespaces: []`).
- Самообслуживание команд: aggregated `ClusterRole` `valkey-editor` (входит в
  `edit`) — в namespace тенанта (`dev-<логин>`, где уже есть `edit`) можно
  создавать/править/удалять `valkeys.hyperspike.io` и
  `valkeyusers.hyperspike.io`; `tenant.sh` и квоты не меняются.
- Пример-шаблон в `k8s/valkey/examples/`: `Valkey` (одиночный standalone, PVC
  1Gi на TopoLVM, RDB+AOF, размещение `nuc1`/`nuc2`, ресурсы + `exporterResources`,
  Cilium-политика, метрики `release=monitoring`) и `ValkeyUser` (ACL-пользователь
  на приложение) — совместим с `restricted` Pod Security и ResourceQuota `dev-*`.
- Наблюдаемость оператора: ServiceMonitor и PrometheusRule чарта с меткой
  `release=monitoring` (VMAgent `scraper` + VMAlert `ruler`), ClusterRoleBinding
  на чтение метрик оператора для `monitoring/vmagent-scraper`.
- `k8s/valkey/README.md` по шаблону `.clinerules/IaC.md`: установка оператора,
  «как заказать Valkey» (применить пример в своём namespace), «как выдать доступ
  приложению», проверка, удаление; пины в `docs/versions.md` и
  `images/common/images.list`, чарт в офлайн-набор.

### Вне области

- Платформенный общий инстанс Valkey и namespace `valkey` — не создаются:
  каждый заказывает себе сам.
- Отказоустойчивость (реплики, Sentinel+HAProxy, многошардовый cluster mode) —
  в примере одиночный сервер; HA — отдельный change.
- Резервные копии в S3 (`ValkeyBackup`) и восстановление — отдельный change.
- TLS внутри кластера (`spec.tls`, `rediss://`) — отдельный change при
  необходимости.
- Публикация в LAN/WAN (LoadBalancer/LB-IP, Gateway, HTTPRoute, DNS MikroTik).
- Доставка через Argo CD (Application в `apps/`): всё применяется вручную
  (`helm` / `kubectl apply`), как CNPG и VictoriaMetrics.
- Создание CR за команду, правки `k8s/access/tenant.sh` и квот тенанта,
  замена `argocd-redis` / собственных Redis приложений.
- Права команд на админские CRD оператора (`valkeybackups`, `valkeyglobals`,
  `valkeyscheduledbackups`, `valkeystreamgroups`).

## Capabilities

### New Capabilities

- `cluster/valkey-operator`: самообслуживание Valkey — оператор установлен из
  закрытого контура и обслуживает все namespace, `edit` в своём namespace даёт
  право заказать `Valkey`/`ValkeyUser`, пример совместим с `restricted` и
  квотами тенанта, инстансы и оператор наблюдаемы (`release=monitoring`),
  удаление оператора не теряет данные.

### Modified Capabilities

<!-- нет: access/developer-access (edit в dev-* уже есть, tenant.sh не меняется),
     cluster/gitops-delivery (Argo CD не участвует), observability/* (контракт
     release=monitoring просто используется) — требования не меняются -->

## Impact

- `k8s/valkey/` — новый компонент: `operator-values.yaml`, `rbac.yaml`
  (aggregated `valkey-editor`), `metrics-rbac.yaml`, `examples/valkey.yaml`,
  `examples/valkeyuser.yaml`, `README.md`.
- `images/common/images.list` — дайджесты образов оператора, Valkey и
  экспортёра; `images/onprem/build.sh`, `images/cloud/scripts/05-assets.sh` —
  чарт `valkey-operator` в офлайн-наборе.
- `docs/versions.md` (пины и журнал проверок), `docs/plan.md` (текущее
  состояние и решения) — обновляются по ходу реализации.
- Внешние эффекты: namespace `valkey-operator-system` (Deployment оператора,
  Service метрик); cluster-scoped объекты — 6 CRD `*.hyperspike.io`,
  `ClusterRole valkey-operator-manager-role`, `ClusterRole valkey-editor`
  (входит в `edit`), `ClusterRoleBinding valkey-operator-metrics-reader`;
  ServiceMonitor + PrometheusRule (→ `VMRule`) в общем Alertmanager/Telegram.
  IP-план, LB-IP, DNS и MikroTik не затрагиваются; инстансы Valkey появятся
  позже в namespace команд (PVC TopoLVM на `nuc1`/`nuc2`, `nuc3` отгорожена
  taint `dedicated=blocked:NoSchedule`).

# Design

## Context

См. proposal.md — Why. Фактическое состояние (проверено 20.12.2026 в кластере):

- Helm-релиз `cilium` в `kube-system`, чарт `cilium/cilium` `1.20.5`
  (источник: `k8s/cilium/values.yaml`, `docs/versions.md`, `helm show values
  cilium/cilium --version 1.20.5`).
- `k8s/cilium/values.yaml`: `operator.replicas: 1`, `operator.priorityClassName:
  system-cluster-critical`, `operator.resources.requests: cpu 50m / memory 64Mi`,
  `limits: cpu 200m / memory 128Mi`; `operator.podDisruptionBudget` не задан
  (дефолт чарта `enabled: false`).
- В кластере: Deployment `kube-system/cilium-operator` — `replicas: 1`
  (`c76f7bf99`), `strategy.rollingUpdate.maxUnavailable: 100%` (унаследован от
  дефолта чарта при 1 реплике? фактически `maxUnavailable: 50%`/`maxSurge: 25%`
  из чарта), `podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution` по
  `kubernetes.io/hostname` уже присутствует в чарте, `hostNetwork: true`,
  `hostPort` 9234 (`health`) и 9963 (`prometheus`). Пробы: readiness
  `httpGet 127.0.0.1:9234/healthz timeout 3s period 5s failureThreshold 5`,
  liveness `timeout 3s initialDelay 60s period 10s failureThreshold 3`.
- Потребление оператора до инцидента: 11m CPU / 84Mi memory (`kubectl -n
  kube-system top pod -l io.cilium/app=operator`) — выше memory requests 64Mi.
- 20.12.2026 при недоступности API (staged-рестарт etcd/control-plane и
  перезапуск kube-vip) оператор 5 раз терял lease
  `kube-system/cilium-operator-resource-lock` (`context deadline exceeded` →
  `Leader election lost, shutting down.`), пробы `/healthz` отвечали дольше 3 с.
- `operator.podDisruptionBudget` в чарте 1.20.5: `enabled: false`,
  `minAvailable: null`, `maxUnavailable: 1`; при установке `minAvailable`
  требуется явно `maxUnavailable: null` (комментарий в values чарта).
- Образ оператора `quay.io/cilium/operator-generic:v1.20.5@sha256:c6e7de66...`
  уже в `images/common/images.list`; новых образов/чартов не требуется.
- Расследование `topolvm-node` (рестарты 14–20) показало, что их причина —
  тот же недоступный API (`failed to get server groups: Get
  "https://10.96.0.1:443/api": dial tcp 10.96.0.1:443: i/o timeout`), а не
  порядок lvmd: после восстановления API поды сами пришли в `Running`. В этот
  change не входит.

## Goals / Non-Goals

**Goals:**

- `cilium-operator` терпит отказ одного пода/ноды: 2 реплики на разных нодах,
  PDB `minAvailable: 1`, active/standby через встроенный leader election;
- requests/limits оператора с запасом над наблюдаемым потреблением (84Mi) и
  пиками реконсиляции, без вытеснения первым при давлении на ноду;
- изменение только через `k8s/cilium/values.yaml` и `helm upgrade --install`
  (идемпотентно, без правок шаблонов чарта);
- документированный порядок применения, проверки и откат.

**Non-Goals:**

- Изменение таймаутов/периодов проб: в чарте 1.20.5 они захардкожены в
  `templates/cilium-operator/deployment.yaml` (values для них нет);
- перевод `kube-apiserver` на все etcd-endpoints, правка static-манифестов
  control-plane, `kube-vip`, `eno1`, RAM `nuc3`;
- изменение версии чарта/образа Cilium, параметров IPAM/BGP/L2/Gateway API;
- ресурсы и приоритеты других подов `kube-system`.

## Целевая среда

- 3× Intel NUC (`nuc1`/`nuc2`/`nuc3`), Debian 13.8, kubeadm v1.36.8, все ноды
  control-plane + worker, etcd-кворум 2/3 (`docs/plan.md`).
- Cilium 1.20.5 (Helm chart `cilium/cilium` 1.20.5, namespace `kube-system`,
  values `k8s/cilium/values.yaml`), `kubeProxyReplacement: true`,
  `bgpControlPlane.enabled: true`, `gatewayAPI.enabled: true`,
  `l2announcements.enabled: true`.
- Ёмкость самой маленькой ноды `nuc3`: 4 CPU / ~3.9 GiB; на остальных —
  12/16 GiB (`docs/plan.md`).

## Пины и поставка (закрытый контур)

- Версия Helm-чарта пинится как и сейчас:
  `helm upgrade --install cilium cilium/cilium --version 1.20.5` (источник пина:
  `k8s/cilium/values.yaml`, `docs/versions.md`; проверено
  `helm show values cilium/cilium --version 1.20.5`).
- Образ оператора не меняется:
  `quay.io/cilium/operator-generic:v1.20.5@sha256:c6e7de6665aa9701db86c4fe46828a75a0d167afe084a9ffb5bce34b2c4fa8c4`
  (дайджест из чарта 1.20.5, уже в `images/common/images.list`).
- Закрытый контур не затрагивается: новых образов, чартов, пакетов и сетевых
  загрузок нет; изменение только в `k8s/cilium/values.yaml` и повторном
  `helm upgrade` из локального кеша/`images/onprem`.

## Сетевые требования

- Новых портов, подсетей, DNS-имён, LB-IP и BGP-анонсов нет.
- Оператор остаётся `hostNetwork: true` с `hostPort` 9234 (`/healthz`) и 9963
  (`/metrics`); два пода не могут оказаться на одной ноде из-за
  `podAntiAffinity` (`kubernetes.io/hostname`), поэтому конфликта `hostPort`
  нет.
- `KUBERNETES_SERVICE_HOST=192.168.88.2`, `KUBERNETES_SERVICE_PORT=6443` (VIP
  kube-vip) не меняются; LB-IP сервисов Gateway API и L2-анонсы не затрагиваются.

## Decisions

### D1. Две реплики оператора (`operator.replicas: 2`)

```yaml
operator:
  replicas: 2
```

- В чарте Cilium 1.20.5 дефолт `operator.replicas: 2` и уже включён
  `podAntiAffinity` с `requiredDuringSchedulingIgnoredDuringExecution` по
  `kubernetes.io/hostname`; в нашем `values.yaml` реплика была явно снижена до 1.
- Cilium operator поддерживает active/standby через leader election (lease
  `kube-system/cilium-operator-resource-lock`): лидер ведёт реконсиляцию, второй
  под держит кеши и готов перехватить лидерство при отказе/рестарте первого.
- Альтернатива `replicas: 1` отвергнута: любой blip API или eviction ноды
  оставляет IPAM/BGP/Gateway API без лидера.
- Rolling update остаётся дефолтным чарта (`maxSurge: 25%`, `maxUnavailable:
  50%`): при 2 репликах это по одному поду за шаг; на 3 нодах surge-под
  размещается на свободной ноде (anti-affinity).

### D2. PodDisruptionBudget `minAvailable: 1`

```yaml
  podDisruptionBudget:
    enabled: true
    minAvailable: 1
    maxUnavailable: null
```

- Чарт 1.20.5 создаёт PDB `cilium-operator` с `minAvailable: 1`; при двух
  репликах `status.disruptionsAllowed` = 1 — `kubectl drain`/добровольное
  вытеснение не может убрать оба пода одновременно.
- В values чарта указано: при `minAvailable` нужно `maxUnavailable: null`
  (иначе оба поля конфликтуют в PDB) — прописываем явно.
- `unhealthyPodEvictionPolicy` не задаём (дефолт Kubernetes); для 2 подов это
  не критично, но при желании можно `AlwaysAllow` отдельным изменением.

### D3. Resources: requests 100m/128Mi, limits 500m/256Mi

```yaml
  resources:
    requests:
      cpu: 100m
      memory: 128Mi
    limits:
      cpu: 500m
      memory: 256Mi
```

- Наблюдаемое потребление 11m/84Mi: memory requests 128Mi выше факта (под не
  попадает в группу «usage > requests» при node-pressure eviction),
  limits 256Mi — ≈3× от наблюдаемого пика, чтобы не ловить OOMKill при старте и
  реконсиляции; cpu limit 500m (было 200m) убирает троттлинг при всплесках
  reconcile/leader election, requests 100m — с запасом над 11m.
- `priorityClassName: system-cluster-critical` уже задан — сохраняется.
- Альтернатива `Guaranteed` (requests == limits) отвергнута: не нужна на
  маленькой `nuc3` и снижает гибкость по памяти.
- Ёмкость: прирост суммарно +150m CPU / +192Mi memory в requests (было
  1×50m/64Mi → станет 2×100m/128Mi); на `nuc3` (4 CPU / 3.9 GiB) запас есть,
  тем более что по anti-affinity на одной ноде будет максимум один под оператора.

### D4. Пробы не меняем (ограничение чарта 1.20.5)

В `templates/cilium-operator/deployment.yaml` пробы захардкожены (`timeoutSeconds:
3`, readiness period 5s / failureThreshold 5, liveness initialDelay 60s / period
10s / failureThreshold 3); values для их изменения в 1.20.5 нет. Форк/патч
шаблона чарта в этом change не делаем: при двух репликах кратковременный blip
API перезапускает максимум один под, второй остаётся Ready и перехватывает
leader election. Остаточный риск (длительная недоступность API роняет обе
реплики) зафиксирован в Risks.

## Risks / Trade-offs

- [Длительная недоступность API] → обе реплики могут потерять lease и
  перезапуститься одновременно (как 20.12.2026); митигация — не допускать
  одновременного рестарта control-plane/etcd и kube-vip (отдельные runbook'и);
  пробы не настраиваются в чарте 1.20.5.
- [hostPort 9234/9963] → при `hostNetwork` два пода на одной ноде конфликтуют;
  исключено обязательным `podAntiAffinity` по `hostname` (чарт), проверяется
  сценарием «оба пода на разных нодах».
- [Rolling update] → дефолтные `maxSurge: 25%`/`maxUnavailable: 50%` при 2
  репликах создают/удаляют по одному поду; на 3 нодах surge-под размещается на
  третьей ноде. Во время выкатки один под всегда остаётся Ready.
- [Память/CPU на nuc3] → +100m/128Mi requests на максимум одной ноде (из-за
  anti-affinity) — допустимо для 4 CPU / 3.9 GiB; лимиты 500m/256Mi не
  резервируются.
- [PDB и eviction] → PDB защищает только от добровольных вытеснений
  (drain), не от node-pressure eviction; от последнего защищают requests и
  `system-cluster-critical`.
- [etcd-кворум] → change не перезапускает etcd/apiserver/kube-vip; `helm
  upgrade` обновляет только Deployment оператора (и PDB), кворум не затрагивается.
- [TopoLVM] → не затрагивается; тома TopoLVM локальные без репликации — риск
  не меняется.
- [Откат] → возврат прежних значений `values.yaml` + `helm upgrade` уменьшает
  Deployment до 1 реплики и удаляет PDB; Lease и метки не остаются.

## Migration Plan

1. Обновить `k8s/cilium/values.yaml`: `operator.replicas: 2`,
   `operator.podDisruptionBudget {enabled: true, minAvailable: 1,
   maxUnavailable: null}`, `operator.resources` (D3). Проверить рендер:
   `helm template cilium cilium/cilium --version 1.20.5 -n kube-system -f
   k8s/cilium/values.yaml -s templates/cilium-operator/deployment.yaml -s
   templates/cilium-operator/poddisruptionbudget.yaml` — в Deployment
   `replicas: 2` и новые resources, в PDB `minAvailable: 1`.
2. Применить идемпотентно:
   `helm upgrade --install cilium cilium/cilium --version 1.20.5 -n kube-system
   -f k8s/cilium/values.yaml`; дождаться
   `kubectl -n kube-system rollout status deploy/cilium-operator`.
3. Проверить сценарии спеки: 2 пода на разных нодах, PDB `ALLOWED=1`,
   ресурсы/QoS, удаление одного пода и сохранение лидера/`cilium status`;
   `cilium bgp peers` — 3/3 established, Gateway/LB не затронуты.
4. Обновить `k8s/cilium/README.md`, `docs/plan.md`, `docs/versions.md`;
   проверить идемпотентность повторным `helm upgrade`; архивировать change
   после ревью PR.

Откат: вернуть в `k8s/cilium/values.yaml` `operator.replicas: 1`,
`operator.podDisruptionBudget.enabled: false` (или удалить блок) и прежние
`operator.resources` (50m/64Mi → 200m/128Mi); выполнить
`helm upgrade --install cilium cilium/cilium --version 1.20.5 -n kube-system -f
k8s/cilium/values.yaml`; проверить `kubectl -n kube-system get deploy
cilium-operator -o jsonpath='{.spec.replicas}'` → `1` и отсутствие PDB
`cilium-operator`. Остатков (PV, Secret, метки, LB-IP) нет; Lease
`cilium-operator-resource-lock` переходит на оставшийся под.

## Проверка принципов проекта

| Гейт (.clinerules/SDD.md) | Статус |
| --- | --- |
| Идемпотентность | да: повторный `helm upgrade --install` с теми же values не меняет Deployment/PDB и не перезапускает поды |
| Секреты вне git | да: секреты не затрагиваются |
| Пины версий | новых пинов нет: чарт `cilium/cilium` 1.20.5 и образ `operator-generic` v1.20.5 с дайджестом не меняются |
| Закрытый контур | да: новых образов/чартов/пакетов нет, всё уже есть в `images/common/images.list` и локальном кеше |
| IP-план | да: подсети, LB-IP, VIP, порты не меняются |
| Ёмкость nuc3 | ок: +100m CPU / +128Mi memory в requests максимум на одной ноде (anti-affinity), из 4 CPU / 3.9 GiB |
| Кворум etcd | ок: etcd/apiserver/kube-vip не перезапускаются, меняется только Deployment оператора + PDB |
| TopoLVM | не затрагивается; локальные тома без репликации — риск фиксируется явно |
| Откат | да: возврат прежних values + `helm upgrade`; проверка — 1 реплика и PDB удалён |

## Open Questions

- Нужно ли отдельным change'ом перевести `kube-apiserver` с локального etcd
  (`127.0.0.1:2379`) на все три endpoint'а, чтобы рестарт etcd на ноде не ронял
  API этой ноды, — вне этого change.

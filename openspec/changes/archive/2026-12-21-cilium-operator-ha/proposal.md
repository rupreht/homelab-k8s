# Proposal

## Why

`cilium-operator` — единственный под (`replicas: 1`), который ведёт IPAM, BGP
Control Plane и Gateway API. 20.12.2026 при кратковременной недоступности API
(поочерёдный рестарт etcd/control-plane из-за staged-патча метрик и перезапуск
kube-vip) оператор не продлил lease `cilium-operator-resource-lock`, завершился
с `Leader election lost, shutting down.` и перезапустился 5 раз; пробы
`127.0.0.1:9234/healthz` с `timeoutSeconds: 3` не успевали ответить, а resources
(`requests 50m/64Mi`, `limits 200m/128Mi`) не имели запаса при наблюдаемом
потреблении 11m/84Mi. Отказ единственного пода оставляет кластер без лидера
IPAM/BGP/Gateway API, а любой blip API гарантированно роняет оператор.

## What Changes

- `k8s/cilium/values.yaml`: `operator.replicas: 2` (active/standby через leader
  election), включён `PodDisruptionBudget` (`minAvailable: 1`), подняты
  resources оператора: requests `cpu: 100m`, `memory: 128Mi`; limits `cpu:
  500m`, `memory: 256Mi`.
- Раскатка тем же `helm upgrade --install cilium cilium/cilium --version 1.20.5`
  в `kube-system` (идемпотентно).
- Новая capability `cluster/cilium-operator-ha`: HA-развёртывание оператора,
  PDB и ресурсы с запасом.
- Документация: `k8s/cilium/README.md` (раздел про operator HA и проверку),
  `docs/plan.md`, `docs/versions.md`.

## Capabilities

### New Capabilities

- `cluster/cilium-operator-ha`: отказоустойчивость `cilium-operator`
  (две реплики на разных нодах, PodDisruptionBudget, requests/limits с
  запасом), сохраняющая лидера IPAM/BGP/Gateway API при отказе одного пода.

### Modified Capabilities

<!-- нет: существующие спеки не меняются -->

## Impact

- затрагиваемые пути репозитория: `k8s/cilium/values.yaml`,
  `k8s/cilium/README.md`, `docs/plan.md`, `docs/versions.md`,
  `openspec/specs/cluster/cilium-operator-ha/spec.md` (через дельта-спеку change).
- внешние эффекты: Deployment `kube-system/cilium-operator` получает 2 пода
  (`hostNetwork`, `hostPort` 9234/9963) на разных нодах — встроенный
  `podAntiAffinity` по `kubernetes.io/hostname` уже в чарте; создаётся PDB
  `cilium-operator` (`minAvailable: 1`); версия Cilium 1.20.5, образ, CRD,
  BGP/L2-анонсы, LB-пул, порты и VIP не меняются; новых образов/чартов нет,
  закрытый контур не затрагивается (образ уже в `images/common/images.list`).
- ёмкость: суммарно по кластеру requests оператора были 1×50m/64Mi, станут
  2×100m/128Mi — прирост +150m CPU / +192Mi memory; на самой маленькой `nuc3`
  (4 CPU / ~3.9 GiB) поды разносятся anti-affinity максимум по двум нодам,
  запас достаточный.

## Вне области

- Изменение таймаутов/периодов liveness/readiness-проб оператора: в чарте
  Cilium 1.20.5 они захардкожены в шаблоне Deployment (values для них нет) —
  форк/патч шаблона чарта не делаем.
- Перевод `kube-apiserver` на все три etcd-endpoint вместо локального,
  изменение static-манифестов control-plane, `kube-vip` и его приоритета.
- Физический линк `eno1` (флап 100 Mbps) и RAM `nuc3` — отдельные задачи
  эксплуатации, не входят в этот change.
- Ресурсы/приоритеты остальных подов `kube-system` (agents, envoy, DNS,
  metrics-server), PDB для них.
- Изменение версии Cilium/образа, параметров IPAM, BGP, L2-анонсов и Gateway
  API.

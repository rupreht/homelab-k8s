# Proposal

## Why

Static-поды `kube-vip-*` (по одному на каждой control-plane ноде, держат VIP
API-сервера `192.168.88.2:6443`) в манифесте имеют `resources: {}` и не задают
`priorityClassName`: QoS = `BestEffort`, `spec.priority = 0`. При нехватке
памяти/CPU на ноде kubelet вытесняет такие поды первыми, а OOM-score у них
худший — при этом падение kube-vip на лидере оставляет кластер без VIP
(единственный endpoint API), то есть HA control-plane деградирует именно в
момент нехватки ресурсов.

Остальные control-plane static-поды (`etcd-*`, `kube-apiserver-*`,
`kube-controller-manager-*`, `kube-scheduler-*`) уже имеют
`priorityClassName: system-node-critical` (`spec.priority: 2000001000`) и
requests (etcd `cpu: 100m memory: 100Mi`, apiserver `cpu: 250m`, и т. д.) —
kube-vip на их фоне единственный незащищённый компонент.

## What Changes

- `k8s/kube-vip/kube-vip.yaml`: контейнеру `kube-vip` задаются
  `resources.requests` и `resources.limits` (QoS `Burstable`), поду —
  `priorityClassName: system-node-critical` (как у остальных control-plane
  static-подов).
- Раскатка на ноды: обновление манифеста `/etc/kubernetes/manifests/kube-vip.yaml`
  и шаблона `/opt/offline/kube-vip/kube-vip.yaml` на каждой control-plane ноде
  (standby первыми, лидер последним), с сохранением per-node `vip_interface`.
  Новые образы `images/onprem` получат значения автоматически (build.sh копирует
  `k8s/kube-vip/kube-vip.yaml` в offline-extras).
- Спека `cluster/control-plane-ha`: требование, что kube-vip static pod имеет
  requests/limits и системный приоритет на всех control-plane нодах.
- Документация: `k8s/kube-vip/README.md` (параметры, проверка, предупреждение о
  генераторе манифеста), `docs/plan.md`, `docs/versions.md` (запись проверки).

## Capabilities

### New Capabilities

- `cluster/control-plane-ha`: гарантии ресурсов (requests/limits) и
  системного приоритета для static-пода kube-vip, удерживающего VIP
  API-сервера.

### Modified Capabilities

<!-- нет: существующие спеки не меняются -->

## Impact

- затрагиваемые пути репозитория: `k8s/kube-vip/kube-vip.yaml`,
  `k8s/kube-vip/README.md`, `docs/plan.md`, `docs/versions.md`,
  `openspec/specs/cluster/control-plane-ha/spec.md` (через дельта-спеку change),
  шаблон offline-extras собирается из `k8s/kube-vip/kube-vip.yaml` без правок
  `images/onprem/`.
- внешние эффекты: перезапуск static-пода kube-vip по одному на ноду (kubelet
  подхватывает изменённый манифест); VIP и API через `192.168.88.2:6443`
  остаются доступными; версия kube-vip `v1.3.2`, образ, порты, VIP, Lease и
  RBAC не меняются; новых образов/чартов/LB-IP нет, закрытый контур не
  затрагивается.
- ёмкость: суммарно по кластеру +60m CPU / +192Mi memory в requests (по 20m/64Mi
  на ноду) — на самой маленькой `nuc3` (4 CPU / ~3.9 GiB) запас достаточный.

## Вне области

- requests/limits для остальных control-plane static-подов (etcd,
  kube-apiserver, kube-controller-manager, kube-scheduler) и подов `kube-system`
  (metrics-server и т. п.) — отдельное изменение.
- Изменение значений PriorityClass в `k8s/priority-classes/` (используется
  встроенный в Kubernetes `system-node-critical`).
- LimitRange/ResourceQuota в `kube-system`.
- Смена версии kube-vip, образа, таймингов leader election, `vip_interface`,
  включение `svc_enable` (Service LB остаётся у Cilium).

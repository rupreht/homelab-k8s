# Design

## Контекст

- Кластер homelab: 3× Intel NUC (`nuc1`, `nuc2`, `nuc3`), kubeadm v1.36.8,
  Cilium 1.20.5, TopoLVM 0.43.0 (чарт `topolvm` 17.4.0, ns `topolvm-system`).
- `nuc3` — 4 CPU / ~3.9 GiB capacity, allocatable memory `3217544Ki`;
  отгорожена taint `dedicated=blocked:NoSchedule` (см. change
  `valkey-cache-operator`, задача 1.1).
- В кластере фактически: `topolvm-lvmd-0` и `topolvm-node` работают на всех
  трёх нодах (включая `nuc3`), но `status.desiredNumberScheduled: 2`,
  `numberMisscheduled: 1` — оба DaemonSet'а c тьюторингом только
  `node-role.kubernetes.io/control-plane`.
- `topolvm-controller` (Deployment) фактически имеет `spec.replicas: 2` и поды
  на `nuc1`/`nuc2`; в `values.yaml` при этом `controller.replicaCount: 3`.
- Платформенные DaemonSet'ы `cilium`, `cilium-envoy`, `node-exporter`,
  `otel-agent-collector` имеют toleration `operator: Exists` и на `nuc3`
  считаются штатными (`desiredNumberScheduled: 3`, `misscheduled: 0`).

## Решение

### D1. Toleration на taint `dedicated` для DaemonSet'ов TopoLVM

В `k8s/storage/topolvm/values.yaml` в `lvmd.tolerations` и `node.tolerations`
добавляется:

```yaml
    - key: dedicated
      operator: Exists
      effect: NoSchedule
```

Тогда DaemonSet-контроллер включает `nuc3` в `desiredNumberScheduled` (3),
поды на `nuc3` перестают быть misscheduled, а после `helm upgrade` шаблон подов
обновляется и на `nuc3`. Toleration с operator `Exists` по ключу `dedicated`
покрывает значение `blocked` и не привязан к одному value.

### D2. Контроллер — 2 реплики, без toleration на `dedicated`

`topolvm-controller` — Deployment с обязательным anti-affinity по
`kubernetes.io/hostname`; при 3 репликах третья вынужденно планировалась бы на
`nuc3` (единственная свободная нода), но `nuc3` отгорожена taint и мала по
памяти. Фактически в кластере контроллер с 21.12.2026 работает в 2 репликах
(`nuc1`/`nuc2`), чего достаточно для CSI-контроллера. Поэтому:

- `controller.replicaCount` в `values.yaml` приводится к `2`, чтобы
  `helm upgrade` не создал Pending-под на `nuc3`;
- toleration на `dedicated` контроллеру не добавляется — taint сам не пустит
  его на `nuc3`, если кто-то увеличит replicas.

### D3. Раскатка и откат

Раскатка — идемпотентный `helm upgrade --install`:

```bash
helm upgrade --install topolvm /tmp/topo/topolvm-17.4.0.tgz \
  --namespace topolvm-system --version 17.4.0 \
  -f k8s/storage/topolvm/values.yaml
```

Порядок применения: (1) сверить `helm template` с текущим манифестом (ожидаемы
только tolerations в DaemonSet'ах и `replicas: 2` у Deployment); (2) выполнить
`helm upgrade --install`; (3) проверить статус DaemonSet'ов, поды на всех трёх
нодах, 2 реплики контроллера, `MemoryPressure=False` на `nuc3`, отсутствие
алерта.

Откат: убрать toleration `dedicated` из `lvmd.tolerations`/`node.tolerations` и
вернуть `controller.replicaCount: 3` в `values.yaml`, выполнить
`helm upgrade --install` тем же чартом. После отката: поды на `nuc3` останутся
(taint не вытесняет), `numberMisscheduled` снова станет `1` — это исходное
состояние; PVC/PV, LV и thin-pool не затрагиваются в обе стороны.

## Риски

- **Rolling update DaemonSet'ов** (`maxUnavailable: 1`): lvmd и topolvm-node
  перезапускаются по одному; смонтированные тома остаются смонтированными
  kubelet'ом, новые PVC на время рестарта могут ждать готовности CSI-пода
  выбранной ноды. На `nuc3` PVC нет (проверено change
  `nuc3-node-memory-resilience`), на `nuc1`/`nuc2` рестарт идёт последовательно.
- **Память `nuc3`**: набор подов на `nuc3` не увеличивается (lvmd/node уже
  работают), контроллер остаётся в 2 репликах — ёмкость `nuc3` не деградирует.
- **TopoLVM без репликации**: изменение не трогает LV/PV/PVC и StorageClass;
  проверка после раскатки — `kubectl get pvc -A` без смены статусов `Bound`.

## Трассировка

| Требование proposal | Где реализовано |
| --- | --- |
| Убрать `KubeDaemonSetMisScheduled` по TopoLVM | D1, спека «DaemonSet'ы tolerate taint dedicated», tasks 2.1–3.1 |
| Не добавлять нагрузку на `nuc3` | D2, спека «Контроллер — 2 реплики на nuc1/nuc2», tasks 2.2–3.2 |
| Идемпотентность и откат | D3, tasks 1.2, 3.3 |

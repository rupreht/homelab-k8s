# Proposal

## Why

Инцидент 21.12.2026 на `nuc3` (4 CPU / ~3.9 GiB): после применения резервов
kubelet `512Mi + 512Mi` и `evictionHard 300Mi` allocatable memory стал
`2590856Ki` (~2.53 GiB), что оказалось меньше реального потребления
control-plane (`kube-apiserver` ~1.8 GiB, `etcd`, `cilium`, статические поды
вместе ~2.4–2.8 GiB). Нода вошла в постоянный `MemoryPressure`, kubelet
вытеснял `node-exporter`, `otel-agent-collector` и `topolvm-controller`, а
DaemonSet-контроллер удалял Failed-поды (`Found failed daemon pod ... on node
nuc3, will try to kill it.`). Для остановки инцидента конфиг kubelet на `nuc3`
был откатан к дефолту, поэтому сейчас живая конфигурация расходится со спекой
`cluster/node-memory-resilience`, а мониторинг не выделяет этот класс проблем
в понятный warning до начала массового вытеснения.

Нужны: реалистичные для 3.9 GiB резервы и пороги вытеснения, защита
мониторинговых DaemonSet от первоочередного вытеснения и алерты, которые
покажут давление памяти, вытеснение и Failed-поды на ноде раньше, чем
разрастётся eviction storm.

## What Changes

- Пересмотр значений `KubeletConfiguration` для всех трёх нод:
  `systemReserved.memory` и `kubeReserved.memory` `512Mi` → `256Mi`,
  `evictionHard.memory.available` `300Mi` → `200Mi`,
  `evictionSoft.memory.available` `500Mi` → `350Mi` (grace `1m`); CPU- и
  ephemeral-storage-резервы, `evictionPressureTransitionPeriod` и доли
  `nodefs`/`imagefs` не меняются. На `nuc3` это даёт allocatable memory
  `3217544Ki` (~3.07 GiB) и `kubepods.slice/memory.max` `3504480256` байт.
- Обновление идемпотентных скриптов `k8s/kubelet-resources/`
  (`patch-kubelet-config.py`, `apply-node-config.sh`), ConfigMap
  `kube-system/kubelet-config` и `/var/lib/kubelet/config.yaml` на нодах по
  одной (`nuc1 → nuc2 → nuc3`).
- Защита мониторинга: `priorityClassName: high-priority` для DaemonSet
  `prometheus-node-exporter` (Helm values) и `otel-agent-collector` (CR
  `OpenTelemetryCollector`), чтобы при вытеснении они шли последними среди
  некритических подов.
- Алерты: `customRules` для штатных `KubeNodePressure` (`for 2m`,
  `severity warning`) и `KubeNodeEviction` (`for 1m`, `severity warning`) в
  `kube-prometheus-stack-values.yaml`; новый `PrometheusRule`
  `monitoring/node-memory-alerts` (`release=monitoring`, группа
  `node-memory.rules`) с алертами `NodeMemoryAvailableLow`,
  `NodePodFailed`, `MonitoringDaemonSetDegraded`.
- Документация: `k8s/kubelet-resources/README.md`,
  `k8s/monitoring/README.md`, `docs/plan.md`, `docs/versions.md`.

## Capabilities

### New Capabilities

- `observability/node-health-alerts`: алерты о давлении памяти на ноде,
  вытеснении/Failed-подах и деградации мониторинговых DaemonSet, доставляемые
  в Alertmanager → Telegram.

### Modified Capabilities

- `cluster/node-memory-resilience`: новые значения резервов/порогов kubelet и
  производные allocatable/`kubepods.slice/memory.max`; требование о
  `priorityClassName: high-priority` для мониторинговых DaemonSet.

## Impact

- затрагиваемые пути: `k8s/kubelet-resources/` (`patch-kubelet-config.py`,
  `apply-node-config.sh`, `README.md`), `k8s/monitoring/`
  (`kube-prometheus-stack-values.yaml`, `otel-collectors.yaml`,
  `node-memory-alerts.yaml`, `README.md`), `docs/plan.md`,
  `docs/versions.md`, `openspec/`.
- внешние эффекты: рестарт kubelet по одной ноде (`nuc1 → nuc2 → nuc3`,
  etcd-кворум 2/3 сохраняется); `helm upgrade` релиза `monitoring` и
  пересоздание подов `prometheus-node-exporter`/`otel-agent-collector`;
  новые алерты доставляются существующим receiver `alerts` (Telegram).
- сеть, LB-IP, DNS, порты, секреты не меняются; новых образов и чартов нет
  (закрытый контур не затрагивается).

## Вне области

- Апгрейд RAM `nuc3` до 16 GB и возврат третьего `vmstorage`/инстанса CNPG —
  отдельный change после замены железа.
- Жёсткий `memory limit` для `kube-apiserver` и его `--target-ram-mb`:
  риск OOMKill control-plane выше пользы на 3.9 GiB (решение и риски — в
  `design.md`).
- Изменение остальных priorityClass, ресурсов приложений и размещения
  stateful-нагрузок (уже запрещено спекой `cluster/node-memory-resilience`).
- Алерты по логам (`Found failed daemon pod` из kube-controller-manager):
  инцидент покрывается метриками kube-state-metrics/kubelet/node-exporter.

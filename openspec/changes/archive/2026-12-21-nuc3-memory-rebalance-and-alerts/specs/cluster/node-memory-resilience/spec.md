# Spec Delta

## MODIFIED Requirements

### Requirement: Резервы и пороги вытеснения kubelet заданы на всех нодах

Kubelet на каждой ноде SHALL использовать KubeletConfiguration с
`systemReserved` (`cpu: 250m`, `memory: 256Mi`, `ephemeral-storage: 1Gi`),
`kubeReserved` (`cpu: 500m`, `memory: 256Mi`, `ephemeral-storage: 1Gi`),
`evictionHard` (`memory.available: 200Mi`, `nodefs.available: 10%`,
`imagefs.available: 15%`), `evictionSoft` (`memory.available: 350Mi`, grace
`1m`) и `evictionPressureTransitionPeriod: 30s`.

#### Scenario: ConfigMap и конфиг kubelet содержат резервы

- **WHEN** выполняют
  `kubectl -n kube-system get cm kubelet-config -o jsonpath='{.data.kubelet}'`
  и на каждой ноде
  `sudo awk '/systemReserved|kubeReserved|evictionHard|evictionSoft|evictionPressureTransitionPeriod|memory.available|memory: 256Mi|gracePeriod|30s/' /var/lib/kubelet/config.yaml`
- **THEN** вывод содержит `memory: 256Mi` в `systemReserved` и `kubeReserved`,
  `memory.available: 200Mi` в `evictionHard`, `memory.available: 350Mi` и
  `gracePeriod: 1m` в `evictionSoft`, `evictionPressureTransitionPeriod: 30s`

### Requirement: Распределяемая память nuc3 ограничена резервами

После применения конфигурации `nuc3` SHALL предоставлять подам не более
`3217544Ki` allocatable memory, а cgroup `kubepods.slice` SHALL иметь
`memory.max` не более `3504480256` байт (ёмкость минус `systemReserved` и
`kubeReserved`).

#### Scenario: Allocatable и лимит kubepods на nuc3 соответствуют резервам

- **WHEN** выполняют
  `kubectl get node nuc3 -o jsonpath='{.status.allocatable.memory}{"\n"}'` и
  на `nuc3` — `cat /sys/fs/cgroup/kubepods.slice/memory.max`
- **THEN** вывод — `3217544Ki` и `3504480256`, а у `nuc1`/`nuc2`
  `allocatable.memory` равен `11418792Ki` и `15515076Ki`

### Requirement: Штатная работа nuc3 не вызывает memory reclaim storm

При штатной нагрузке `kubepods.slice` на `nuc3` SHALL оставаться ниже
`memory.max`, счётчик `memory.events.local` `max` SHALL NOT увеличиваться
(иерархический `memory.events` может расти при достижении лимитов дочерними
cgroup подов), `MemAvailable` SHALL быть не менее 500 MiB, а `MemoryPressure`
SHALL оставаться `False` без вытеснения подов.

#### Scenario: Запас памяти на nuc3 сохраняется под нагрузкой

- **WHEN** на `nuc3` фиксируют
  `awk '/^max /{print $2}' /sys/fs/cgroup/kubepods.slice/memory.events.local`,
  выдерживают 5 минут под обычной нагрузкой и снимают
  `awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo`, а также
  `kubectl get node nuc3 -o jsonpath='{.status.conditions[?(@.type=="MemoryPressure")].status}'`
  и `kubectl -n monitoring get pods --field-selector spec.nodeName=nuc3 -o wide`
- **THEN** значение `max` не изменилось, `MemAvailable` ≥ `500`,
  `MemoryPressure` = `False`, среди подов `nuc3` нет `Evicted`/`Failed`,
  `systemctl is-active kubelet` возвращает `active`

## ADDED Requirements

### Requirement: Мониторинговые DaemonSet защищены приоритетом high-priority

DaemonSet'ы `prometheus-node-exporter` и `otel-agent-collector` SHALL иметь
`priorityClassName: high-priority` (`2000000`), чтобы при вытеснении kubelet
они уступали место только подам с меньшим приоритетом и не удалялись первыми.

#### Scenario: Поды мониторинга имеют priorityClassName high-priority

- **WHEN** выполняют
  `kubectl -n monitoring get ds monitoring-prometheus-node-exporter -o jsonpath='{.spec.template.spec.priorityClassName}'`,
  `kubectl -n monitoring get opentelemetrycollector otel-agent -o jsonpath='{.spec.priorityClassName}'`
  и `kubectl -n monitoring get pods -l app.kubernetes.io/name=otel-agent-collector -o jsonpath='{range .items[*]}{.spec.priorityClassName}{"\n"}{end}'`
- **THEN** все три вывода равны `high-priority`, а `kubectl get priorityclass
  high-priority -o jsonpath='{.value}'` печатает `2000000`

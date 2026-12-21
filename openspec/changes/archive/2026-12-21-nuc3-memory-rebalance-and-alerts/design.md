# Design

## Целевая среда

- Кластер homelab: 3× Intel NUC (Debian 13.8, kubeadm v1.36.8, containerd
  2.4.2), все ноды control-plane + worker, etcd-кворум 2/3, Cilium 1.20.5,
  TopoLVM 0.43.0.
- Память нод (capacity по `kubectl get node`): `nuc1` `12147880Ki` (~11.6 GiB),
  `nuc2` `16244164Ki` (~15.5 GiB), `nuc3` `3946632Ki` (~3.76 GiB).
- На `nuc3` работают control-plane static-поды (`kube-apiserver` ~1.75–1.89 GiB
  working set, `etcd` ~180 MiB, `cilium-agent` ~320 MiB, scheduler/controller/
  kube-vip), DaemonSet'ы `topolvm-node`, `topolvm-lvmd`, `node-exporter`,
  `otel-agent`. Тяжёлые stateful-нагрузки (`vmstorage`, `tempo`, `registry`,
  CNPG, Keycloak) уже перенесены на `nuc1`/`nuc2` предыдущим change
  `nuc3-node-memory-resilience`.
- Мониторинг: `kube-prometheus-stack` 96.8.1 (Prometheus выключен,
  VictoriaMetrics `VMCluster` + `VMAgent`/`VMAlert`), `PrometheusRule`
  конвертируются оператором в `VMRule`, доставка в Alertmanager → Telegram
  (`tg-relay`, receiver `alerts`). `kube-state-metrics` v2.21.0, node-exporter
  1.13.1, OTel Collector contrib 0.165.0.

## Проблема и решение

### D1. Значения резервов и порогов kubelet

Инцидент 21.12.2026: при `systemReserved.memory=512Mi`,
`kubeReserved.memory=512Mi`, `evictionHard.memory.available=300Mi` kubelet на
`nuc3` считал доступной память cgroup `kubepods.slice` (`memory.max` =
`2967609344`, allocatable `2590856Ki`) и постоянно видел
`allocatableMemory.available < 300Mi`: в логах kubelet `Eviction manager:
must evict pod(s) to reclaim resourceName="memory"`, в кандидатах первыми шли
critical-поды (не вытесняются), затем `node-exporter`, `otel-agent-collector`,
`topolvm-node`/`topolvm-controller`, которые вытеснялись и пересоздавались по
кругу; DaemonSet-контроллер удалял Failed-поды (`Found failed daemon pod ...`).
После откатов конфиг на `nuc3` вернулся к дефолту (`allocatable 3844232Ki`,
`memory.max 4041351168`, `evictionHard 100Mi`) — инцидент остановлен, но
канон спеки разошёлся с реальностью.

Новые значения (одинаковые для всех трёх нод, меняются только memory-резервы
и memory-пороги; CPU/ephemeral-storage/доли nodefs/imagefs/transition period
сохраняются):

| Параметр | Было | Стало |
| --- | --- | --- |
| `systemReserved.memory` | `512Mi` | `256Mi` |
| `kubeReserved.memory` | `512Mi` | `256Mi` |
| `evictionHard.memory.available` | `300Mi` | `200Mi` |
| `evictionSoft.memory.available` / grace | `500Mi` / `1m` | `350Mi` / `1m` |
| `evictionHard.nodefs.available` / `imagefs.available` | `10%` / `15%` | без изменений |
| `systemReserved`/`kubeReserved` CPU | `250m` / `500m` | без изменений |
| `systemReserved`/`kubeReserved` ephemeral-storage | `1Gi` / `1Gi` | без изменений |
| `evictionPressureTransitionPeriod` | `30s` | без изменений |

Расчёт для `nuc3` (capacity `3946632Ki`):

- allocatable memory = `3946632Ki − 256Mi − 256Mi − 200Mi` =
  `3946632 − 262144 − 262144 − 204800` = `3217544Ki` (~3.07 GiB);
- `kubepods.slice/memory.max` = `(3946632 − 262144 − 262144) × 1024` =
  `3422344 × 1024` = `3504480256` байт (~3.26 GiB);
- для `nuc1`/`nuc2` allocatable memory = capacity − `256Mi − 256Mi − 200Mi`:
  `11418792Ki` и `15515076Ki` соответственно.

Почему такие значения:

- фактическое потребление `kubepods.slice` на `nuc3` ~2.7–2.9 GiB (в пике
  `kube-apiserver` до ~1.89 GiB), поэтому `memory.max` `3.26 GiB` оставляет
  ~0.5 GiB запаса до cgroup-лимита, а allocatable `3.07 GiB` оставляет
  ~0.3–0.4 GiB до порога `allocatableMemory.available` `200Mi`;
- `system.slice` (kubelet ~190 MiB, containerd ~68 MiB, journald и пр.) в
  текущем состоянии ~0.6 GiB current с учётом page cache; суммарный резерв
  `512Mi` не отнимает у control-plane критический запас, но оставляет
  место для system/kube компонентов при вытеснении;
- `evictionSoft` `350Mi` для node-сигнала `memory.available` ниже
  наблюдаемого `MemAvailable` (`min 518MiB`, `avg 653MiB` за 24 ч), поэтому не
  вызывает ложных soft-вытеснений, но предупреждает до hard-порога;
- K8s 1.36 копирует hard `memory.available` в сигнал
  `allocatableMemory.available`, поэтому `200Mi` — единый hard-порог для
  node- и cgroup-сигналов.

Изменения вносятся в `k8s/kubelet-resources/patch-kubelet-config.py`
(`MAPPING_BLOCKS`) и `apply-node-config.sh` (читает ConfigMap → локальный
`/var/lib/kubelet/config.yaml`, бэкап и рестарт kubelet).

### D2. Без жёсткого memory limit для kube-apiserver

`kube-apiserver` — static-под `system-node-critical` без memory limit. Ставить
ему `limits.memory` на `nuc3` (3.9 GiB) опасно: при превышении cgroup-лимита
ядро убьёт процесс (`OOMKilled`), API-сервер перезапустится, возможен краткий
отказ API/etcd-операций и потеря кворума при совпадении с другими работами.
Вместо лимита — реалистичные резервы (D1), `priorityClassName`
`system-node-critical` (уже есть у static-подов), алерты (D4) и последующий
апгрейд RAM `nuc3` (вне области). `--target-ram-mb` для apiserver не
меняется: параметр влияет на watch-cache и требует отдельного обоснования и
проверки всех control-plane нод.

### D3. Защита мониторинговых DaemonSet приоритетом

Используется существующий `PriorityClass` `high-priority` (`value: 2000000`,
`k8s/priority-classes/priorityclass.yaml`); namespace `monitoring` уже имеет
метку `priority.homelab.io/allow-high-priority=true`, поэтому
`ValidatingAdmissionPolicy restrict-high-priority` пропускает поды. Значение
ниже `system-cluster-critical` (2000000000) и `system-node-critical`
(2000001000): critical-поды control-plane/Cilium по-прежнему выше.

- `k8s/monitoring/kube-prometheus-stack-values.yaml`:
  `prometheus-node-exporter.priorityClassName: high-priority` (чарт
  `prometheus-node-exporter` рендерит поле из `.Values.priorityClassName`,
  проверено в чарте `kube-prometheus-stack-96.8.1`);
- `k8s/monitoring/otel-collectors.yaml`: `spec.priorityClassName: high-priority`
  у CR `OpenTelemetryCollector otel-agent` (CRD
  `opentelemetrycollectors.opentelemetry.io/v1beta1` содержит поле
  `priorityClassName`, оператор переносит его в pod template DaemonSet).

Ограничение: приоритет влияет на порядок вытеснения (после критерия
«использование выше requests»), но не отменяет hard-порог — поэтому пороги
калибруются в D1, а факт вытеснения виден в алертах D4.

### D4. Алерты инцидента

Штатные правила `kube-prometheus-stack` уже содержат `KubeNodePressure`
(`for 10m`, `severity info`) и `KubeNodeEviction` (`for 0s`, `severity info`),
но они не дают заметного warning и поздно срабатывают; `NodeMemoryHighUtilization`
смотрит на >90% использования (на `nuc3` штатно ~84%, не достигает порога).
В `k8s/monitoring/kube-prometheus-stack-values.yaml` добавляется:

```yaml
customRules:
  KubeNodePressure:
    for: 2m
    severity: warning
  KubeNodeEviction:
    for: 1m
    severity: warning
```

(`customRules` — top-level ключ values чарта, шаблоны правил используют
`dig "<Alert>" "<field>" ... .Values.customRules`.)

Новый `PrometheusRule` `k8s/monitoring/node-memory-alerts.yaml`
(`metadata.labels.release: monitoring`, группа `node-memory.rules`,
`severity: warning`, аннотации на русском):

1. `NodeMemoryAvailableLow`:
   ```promql
   (
     label_replace(
       node_memory_MemAvailable_bytes{job="node-exporter"},
       "internal_ip", "$1", "instance", "([^:]+):.*"
     ) < 500 * 1024 * 1024
   )
   * on(internal_ip) group_left(node)
   kube_node_info
   ```
   `for: 5m`. Абсолютный порог 500 MiB соответствует требованию спеки
   `cluster/node-memory-resilience`; `label_replace` + `kube_node_info`
   (метка `internal_ip`) даёт имя ноды в алерте (у метрик node-exporter нет
   метки `node`).
2. `NodePodFailed`:
   ```promql
   max by (namespace, pod, node) (
     (kube_pod_status_phase{phase="Failed"} == 1)
     * on(namespace, pod) group_left(node)
     kube_pod_info
   )
   ```
   `for: 2m`. Ловит Failed-поды (в том числе вытесненные DaemonSet-поды до
   удаления контроллером) и показывает namespace/pod/node.
3. `MonitoringDaemonSetDegraded`:
   ```promql
   kube_daemonset_status_number_ready{namespace="monitoring",daemonset=~"monitoring-prometheus-node-exporter|otel-agent-collector"}
   <
   kube_daemonset_status_desired_number_scheduled{namespace="monitoring",daemonset=~"monitoring-prometheus-node-exporter|otel-agent-collector"}
   ```
   `for: 5m`. Деградация DaemonSet'ов мониторинга видна через 5 минут вместо
   штатных 15 минут `KubeDaemonSetRolloutStuck`.

Проверка выражений на историческом срезе инцидента
(`2026-12-21T11:10:00Z`, 16:10 +05): `allocatableMemory.available` на `nuc3`
даёт `rate(kubelet_evictions[5m]) > 0`, `kube_pod_status_phase{phase="Failed"}`
с join `kube_pod_info` — поды `node-exporter`, `otel-agent-collector`,
`topolvm-controller-*` на `nuc3`, `kube_node_status_condition{condition="MemoryPressure",status="true"}`
— `nuc3`. Эти проверки фиксируются в README мониторинга.

### D5. Пины и поставка (закрытый контур)

- Новых версий чартов, образов и пакетов нет. Используются закреплённые:
  `kube-prometheus-stack` 96.8.1 (app v0.96.0), kube-state-metrics v2.21.0,
  node-exporter 1.13.1, OTel Collector contrib 0.165.0, Kubernetes v1.36.8.
- Поставка: манифесты и values — в репозитории (`k8s/kubelet-resources/`,
  `k8s/monitoring/`); Helm-чарт в закрытом контуре ставится из
  `/opt/offline/charts/kube-prometheus-stack-96.8.1.tgz` (README
  `k8s/monitoring/README.md`), команды `helm upgrade --install` из values.
- Новых секретов нет; Telegram-доставка использует существующие Secret
  `alertmanager-telegram` и receiver `alerts`.

### D6. Сетевые требования

Изменение не открывает и не закрывает сетевые доступы: LB-IP, Gateway,
DNS, порты, MikroTik-правила и CNP не меняются. Алерты доставляются
существующим путём VMAlert → Alertmanager → `tg-relay` → Telegram; скрейп
метрик node-exporter/kube-state-metrics/kubelet не меняется.

## Порядок применения и откат

### Применение

1. Подготовка: бэкапы etcd (`etcdctl snapshot save`), ConfigMap
   `kube-system/kubelet-config` (`/tmp/kubelet-config-before.yaml`), values
   релиза `monitoring` (`helm -n monitoring get values monitoring >
   /tmp/monitoring-values-before.yaml`); проверить `kubectl get nodes` (3×
   `Ready`), etcd 3/3 `started`.
2. ConfigMap: `python3 k8s/kubelet-resources/patch-kubelet-config.py`
   (бэкап `/tmp/kubelet-config-<ts>.yaml`, идемпотентно).
3. Ноды по одной `nuc1 → nuc2 → nuc3`: скопировать обновлённый
   `apply-node-config.sh`, запустить `sudo bash /tmp/apply-node-config.sh`;
   между нодами проверять `Ready`, `allocatable.memory` и etcd 3/3 healthy.
4. Мониторинговые DaemonSet'ы: `helm upgrade --install monitoring ... -f
   k8s/monitoring/kube-prometheus-stack-values.yaml` (пин 96.8.1, локальный
   tgz в закрытом контуре), затем
   `kubectl apply -f k8s/monitoring/otel-collectors.yaml`; дождаться
   раскатки DaemonSet'ов.
5. Алерты: `kubectl apply -f k8s/monitoring/node-memory-alerts.yaml`;
   проверить `vmrule node-memory-alerts` (`operational`) и `/api/v1/rules`
   VMAlert.
6. Наблюдение 5–10 минут на `nuc3`: `MemoryPressure=False`,
   `memory.events.local max` не растёт, `MemAvailable ≥500MiB`, нет Evicted/Failed,
   `kubelet active`.

### Откат

1. Алерты: `kubectl delete -f k8s/monitoring/node-memory-alerts.yaml`
   (VMRule удаляется оператором); вернуть `customRules` и
   `priorityClassName` в values (или `helm rollback monitoring <rev>`) и
   применить `helm upgrade --install ...`; вернуть
   `k8s/monitoring/otel-collectors.yaml` (`kubectl apply`).
2. Kubelet на нодах по одной `nuc3 → nuc2 → nuc1`:
   `sudo bash /tmp/apply-node-config.sh --rollback /var/backups/kubelet-resources-<ts>`;
   затем
   `python3 k8s/kubelet-resources/patch-kubelet-config.py --rollback /tmp/kubelet-config-<ts>.yaml`.
3. После отката остаются: бэкапы в `/tmp/kubelet-config-*` и
   `/var/backups/kubelet-resources-*` (удаляются вручную), история Helm-ревизий;
   PVC, секреты, LB-IP и данные не затрагиваются. Повторное применение —
   идемпотентно.

## Риски

- **Кворум etcd 2/3**: рестарт kubelet выполняется строго по одной ноде, между
  нодами проверяются `Ready` и `etcdctl member list`/`endpoint health`; две
  ноды одновременно не перезапускаются.
- **TopoLVM без репликации**: kubelet-рестарт не меняет PVC/PV и не удаляет
  локальные тома; на `nuc3` нет stateful-томов (проверено предыдущим change),
  но при раскатке контролируется, что поды `topolvm-node`/`lvmd` вернулись в
  `Running`.
- **Ёмкость `nuc3` 3.9 GiB**: новые резервы оставляют allocatable ~3.07 GiB
  при фактическом потреблении `kubepods.slice` ~2.7–2.9 GiB; запас на
  `kube-apiserver` ограничен (~0.2–0.5 GiB), поэтому алерты D4 обязательны, а
  апгрейд RAM до 16 GB остаётся вне области. Жёсткий memory limit apiserver не
  ставится (D2).
- **Helm upgrade мониторинга**: пересоздаёт поды node-exporter/otel-agent/
  kube-state-metrics (короткий разрыв скрейпа метрик), данные VictoriaMetrics,
  Alertmanager, Grafana, Loki, Tempo не затрагиваются (PVC не меняются).
- **Ложные soft-вытеснения**: если `MemAvailable` на `nuc3` штатно опустится
  ниже `350Mi` дольше `1m`, kubelet начнёт soft-вытеснение; тогда `evictionSoft`
  корректируется отдельным change по фактам (алерты покажут раньше).

## Проверка принципов проекта

| Гейт / принцип | Статус | Как проверено |
| --- | --- | --- |
| Spec-First | выполнено | change `nuc3-memory-rebalance-and-alerts`: proposal/specs/design/tasks до реализации |
| Пины и воспроизводимость | выполнено | новых версий нет; используются пины `kube-prometheus-stack 96.8.1`, k8s v1.36.8; источник — `docs/versions.md`/чарт в кэше Helm |
| Закрытый контур | выполнено | Helm-чарт из `/opt/offline/charts/`, манифесты в git, новых образов нет |
| Идемпотентность | выполнено | `patch-kubelet-config.py` и `apply-node-config.sh` печатают «уже актуально»; `kubectl apply`/`helm upgrade --install` идемпотентны |
| Обратимость | выполнено | бэкапы ConfigMap и локальных конфигов, `--rollback`, `helm rollback`, `kubectl delete` правил |
| Проверяемость (Evidence over claims) | выполнено | команды и ожидаемые выводы в `tasks.md`/README; исторический срез алертов в README |
| Документация на русском, без секретов | выполнено | README/аннотации на русском, секретов не добавляется |
| Топология / etcd 2/3 | выполнено | kubelet перезапускается по одной ноде, проверки кворума между шагами |
| Хранилище TopoLVM | выполнено | PV/PVC не меняются; проверка подов TopoLVM после раскатки |
| Ёмкость `nuc3` | учтено | расчёт allocatable/`memory.max`, риски и алерты в D1/D2/D4 |
| Процесс в git | выполнено | ветка `feat/nuc3-memory-rebalance-alerts`, коммит после проверок |

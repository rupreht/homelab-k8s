# Tasks

Трассировка сценариев: [US1] — резервы/пороги kubelet и ConfigMap/локальный
конфиг; [US2] — allocatable и `kubepods.slice/memory.max`; [US3] — штатная
работа `nuc3` без reclaim storm; [US4] — `priorityClassName: high-priority` у
мониторинговых DaemonSet; [US5] — алерты `node-memory.rules` и настройка
`KubeNodePressure`/`KubeNodeEviction`, доставка через VMRule.

## 1. Подготовка

- [x] 1.1 Снять страховочные бэкапы и зафиксировать baseline:
  на `nuc1` выполнить
  `sudo crictl exec $(sudo crictl ps -q --name etcd | head -n1) etcdctl --endpoints=https://127.0.0.1:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt --key=/etc/kubernetes/pki/etcd/server.key snapshot save /var/backups/etcd-before-nuc3-rebalance.db`,
  сохранить `kubectl -n kube-system get cm kubelet-config -o yaml >
  /tmp/kubelet-config-before-rebalance.yaml`,
  `helm -n monitoring get values monitoring > /tmp/monitoring-values-before.yaml`,
  `kubectl get nodes -o custom-columns=NAME:.metadata.name,CAP:.status.capacity.memory,ALLOC:.status.allocatable.memory
  > /tmp/nodes-memory-before.txt`,
  `kubectl -n monitoring get ds monitoring-prometheus-node-exporter
  otel-agent-collector -o wide > /tmp/monitoring-ds-before.txt`,
  `ssh 192.168.88.13 'cat /sys/fs/cgroup/kubepods.slice/memory.events; cat /proc/meminfo | head -3' > /tmp/nuc3-mem-before.txt`;
  ожидаемо: файлы созданы, `snapshot save` печатает `Snapshot saved at ...`,
  в `/tmp/nodes-memory-before.txt` `nuc3 ALLOC=3844232Ki`
  (трассировка: design «Порядок применения», риски кворум/TopoLVM) [US1] [US2].
- [x] 1.2 Проверить состояние кластера до изменений:
  `kubectl get nodes` → 3× `Ready`; `kubectl -n kube-system exec etcd-nuc1 --
  etcdctl ... member list -w table` → 3 `started`;
  `kubectl -n monitoring get pods -o wide | rg 'node-exporter|otel-agent'` →
  3 пода `node-exporter` и 3 `otel-agent` в `Running`;
  `ssh 192.168.88.13 'systemctl is-active kubelet; awk "/MemAvailable/{print
  int(\$2/1024)}" /proc/meminfo'` → `active`, ≥ `500`;
  ожидаемо: всё соответствует, `MemoryPressure` у `nuc3` = `False`
  (трассировка: design D1, риски) [US3].

## 2. Основа: скрипты, values и манифесты

- [x] 2.1 В `k8s/kubelet-resources/patch-kubelet-config.py` обновить
  `MAPPING_BLOCKS` и комментарии под design D1: `systemReserved.memory`
  `256Mi`, `kubeReserved.memory` `256Mi`, `evictionHard.memory.available`
  `200Mi`, `evictionSoft.memory.available` `350Mi` (grace `1m`); проверить:
  `python3 -m py_compile k8s/kubelet-resources/patch-kubelet-config.py` → код
  `0`, `rg -n "256Mi|200Mi|350Mi" k8s/kubelet-resources/patch-kubelet-config.py`
  → все три значения в `MAPPING_BLOCKS` (трассировка: design D1, спека
  «Резервы и пороги вытеснения kubelet заданы на всех нодах») [US1].
- [x] 2.2 В `k8s/kubelet-resources/apply-node-config.sh` актуализировать
  комментарии/usage (новые значения и ожидаемые allocatable/`memory.max`),
  логику не менять; проверить: `bash -n
  k8s/kubelet-resources/apply-node-config.sh` → код `0`, `rg -n
  "256Mi|200Mi|350Mi|3217544|3504480256" k8s/kubelet-resources/apply-node-config.sh`
  → значения упомянуты или нет комментариев со старыми `512Mi/300Mi/500Mi`
  (трассировка: design D1) [US1] [US2].
- [x] 2.3 В `k8s/kubelet-resources/README.md` обновить таблицу значений,
  расчёт allocatable (`3217544Ki`) и `kubepods.slice/memory.max`
  (`3504480256`), команды проверки (включить `nuc1`/`nuc2`
  `11418792Ki`/`15515076Ki`, `memory: 256Mi`, `200Mi`, `350Mi`) и раздел
  диагностики (5-минутный контроль `memory.events.local max` / `MemAvailable`);
  проверить: `rg -n "256Mi|200Mi|350Mi|3217544|3504480256|11418792|15515076"
  k8s/kubelet-resources/README.md` → все значения присутствуют, старых
  `512Mi`/`300Mi`/`500Mi` в активных инструкциях нет (трассировка: DoD,
  design D1) [US1] [US2] [US3].
- [x] 2.4 В `k8s/monitoring/kube-prometheus-stack-values.yaml` добавить
  top-level `customRules` для `KubeNodePressure` (`for: 2m`,
  `severity: warning`) и `KubeNodeEviction` (`for: 1m`, `severity: warning`),
  а в `prometheus-node-exporter` — `priorityClassName: high-priority`; обновить
  комментарии; проверить:
  `helm template monitoring /opt/offline/charts/kube-prometheus-stack-96.8.1.tgz
  --version 96.8.1 -n monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml
  > /tmp/kps-rendered.yaml` (или локальный кэш чарта, если `/opt/offline` нет
  на рабочей машине), затем
  `rg -n "priorityClassName: high-priority" /tmp/kps-rendered.yaml` и
  `rg -n -A8 "alert: KubeNodePressure" /tmp/kps-rendered.yaml | rg "2m|warning"`
  → есть `priorityClassName: high-priority` у DaemonSet node-exporter и
  `for: 2m`/`severity: warning` у `KubeNodePressure`
  (трассировка: design D3/D4, спеки [US4]/[US5]) [US4] [US5].
- [x] 2.5 В `k8s/monitoring/otel-collectors.yaml` в CR
  `OpenTelemetryCollector otel-agent` добавить `priorityClassName:
  high-priority` (рядом с `nodeSelector`/`resources`), обновить комментарий
  «почему»; проверить:
  `kubectl apply --dry-run=server -f k8s/monitoring/otel-collectors.yaml` →
  `opentelemetrycollector.opentelemetry.io/otel-agent configured (dry run)`
  (трассировка: design D3, спека [US4]) [US4].
- [x] 2.6 Создать `k8s/monitoring/node-memory-alerts.yaml` (`PrometheusRule`
  `monitoring/node-memory-alerts`, `labels.release: monitoring`, группа
  `node-memory.rules`) с правилами `NodeMemoryAvailableLow` (`for: 5m`,
  `severity: warning`, порог `500 * 1024 * 1024` и join `kube_node_info`),
  `NodePodFailed` (`for: 2m`, `severity: warning`, join `kube_pod_info`),
  `MonitoringDaemonSetDegraded` (`for: 5m`, `severity: warning` для
  `monitoring-prometheus-node-exporter|otel-agent-collector`); проверить:
  `kubectl apply --dry-run=server -f k8s/monitoring/node-memory-alerts.yaml` →
  `prometheusrule.monitoring.coreos.com/node-memory-alerts created (dry run)`
  и `rg -n "NodeMemoryAvailableLow|NodePodFailed|MonitoringDaemonSetDegraded|500 \* 1024 \* 1024"
  k8s/monitoring/node-memory-alerts.yaml` → все три правила и порог на месте
  (трассировка: design D4, спека `observability/node-health-alerts`) [US5].

## 3. Сценарии

### P1. Kubelet-конфигурация и allocatable

- [x] 3.1 Применить ConfigMap и проверить новые значения:
  `python3 k8s/kubelet-resources/patch-kubelet-config.py`; затем
  `kubectl -n kube-system get cm kubelet-config -o jsonpath='{.data.kubelet}'
  | rg -n "systemReserved|kubeReserved|memory.available|evictionSoft|30s"` →
  `memory: 256Mi` в обоих резервах, `memory.available: 200Mi` в
  `evictionHard`, `350Mi`/`gracePeriod: 1m` в `evictionSoft`, `30s` (сценарий
  «ConfigMap и конфиг kubelet содержат резервы») [US1].
- [x] 3.2 Раскатать конфиг на `nuc1`:
  `scp k8s/kubelet-resources/apply-node-config.sh 192.168.88.11:/tmp/` и
  `ssh 192.168.88.11 'sudo bash /tmp/apply-node-config.sh'`; проверить
  `kubectl get node nuc1 -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}'`
  → `True`, `etcdctl endpoint health --cluster` → 3 healthy,
  `allocatable.memory` → `11418792Ki`; затем повторить для `nuc2`
  (`192.168.88.12`, ожидаемо `15515076Ki`) и `nuc3` (`192.168.88.13`,
  ожидаемо `3217544Ki`) с теми же проверками между нодами (сценарий
  «Allocatable и лимит kubepods на nuc3 соответствуют резервам») [US1] [US2].
- [x] 3.3 Проверить allocatable и `kubepods.slice/memory.max`:
  `kubectl get nodes -o custom-columns=NAME:.metadata.name,MEM:.status.allocatable.memory`
  → `nuc1 11418792Ki`, `nuc2 15515076Ki`, `nuc3 3217544Ki`;
  `ssh 192.168.88.13 'cat /sys/fs/cgroup/kubepods.slice/memory.max'` →
  `3504480256`; `ssh 192.168.88.11/12/13 'sudo awk .../var/lib/kubelet/config.yaml'`
  → на всех трёх `memory: 256Mi`, `200Mi`, `350Mi`, grace `1m`, `30s`
  (сценарий «Allocatable и лимит kubepods на nuc3 соответствуют резервам»)
  [US1] [US2].
- [x] 3.4 Наблюдение 5–10 минут на `nuc3`: снять
  `awk '/^max /{print $2}' /sys/fs/cgroup/kubepods.slice/memory.events.local`,
  `awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo`,
  `kubectl get node nuc3 -o jsonpath='{.status.conditions[?(@.type=="MemoryPressure")].status}'`,
  `kubectl -n monitoring get pods --field-selector spec.nodeName=nuc3 -o wide`;
  ожидаемо: `max` не вырос, `MemAvailable ≥ 500`, `MemoryPressure=False`,
  нет `Evicted`/`Failed`, `systemctl is-active kubelet` → `active`
  (сценарий «Запас памяти на nuc3 сохраняется под нагрузкой») [US3].
- [x] 3.5 Проверить идемпотентность: повторно
  `python3 k8s/kubelet-resources/patch-kubelet-config.py` → «без изменений»
  (или «уже актуально»), затем на каждой ноде
  `sudo bash /tmp/apply-node-config.sh` → «уже актуально», `kubelet` не
  перезапущен (`systemctl show kubelet -p ActiveEnterTimestamp` не изменился)
  (трассировка: design «Порядок применения», DoD) [US1] [US2].

### P2. Приоритет мониторинговых DaemonSet

- [x] 3.6 Применить values мониторинга:
  `helm upgrade --install monitoring prometheus-community/kube-prometheus-stack
  --version 96.8.1 --namespace monitoring
  -f k8s/monitoring/kube-prometheus-stack-values.yaml`
  (в закрытом контуре — локальный
  `/opt/offline/charts/kube-prometheus-stack-96.8.1.tgz`); проверить:
  `kubectl -n monitoring get ds monitoring-prometheus-node-exporter -o
  jsonpath='{.spec.template.spec.priorityClassName}'` → `high-priority`,
  `kubectl -n monitoring get pods -l app.kubernetes.io/name=prometheus-node-exporter
  -o jsonpath='{range .items[*]}{.spec.priorityClassName}{"\n"}{end}'` → 3×
  `high-priority`, `kubectl -n monitoring get ds monitoring-prometheus-node-exporter
  -o jsonpath='{.status.numberReady}/{.status.desiredNumberScheduled}'` →
  `3/3` (сценарий «Поды мониторинга имеют priorityClassName high-priority»)
  [US4].
- [x] 3.7 Применить `k8s/monitoring/otel-collectors.yaml`:
  `kubectl apply -f k8s/monitoring/otel-collectors.yaml`; проверить:
  `kubectl -n monitoring get opentelemetrycollector otel-agent -o
  jsonpath='{.spec.priorityClassName}'` → `high-priority`,
  `kubectl -n monitoring get pods -l app.kubernetes.io/name=otel-agent-collector
  -o jsonpath='{range .items[*]}{.spec.priorityClassName}{"\n"}{end}'` →
  3× `high-priority`, DS `3/3` `Ready`
  (сценарий «Поды мониторинга имеют priorityClassName high-priority») [US4].

### P3. Алерты инцидента

- [x] 3.8 Применить `k8s/monitoring/node-memory-alerts.yaml`:
  `kubectl apply -f k8s/monitoring/node-memory-alerts.yaml`; проверить:
  `kubectl -n monitoring get prometheusrule node-memory-alerts -o
  jsonpath='{.metadata.labels.release}'` → `monitoring`,
  `kubectl -n monitoring get vmrules node-memory-alerts -o
  jsonpath='{.status}'` → `operational` (сценарий «PrometheusRule
  сконвертирован в VMRule») [US5].
- [x] 3.9 Проверить состав и здоровье правил в VMAlert:
  `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080` и
  `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] |
  select(.name=="node-memory.rules") | .rules[] | [.name,.health] | @tsv'`
  → `NodeMemoryAvailableLow ok`, `NodePodFailed ok`,
  `MonitoringDaemonSetDegraded ok`; `curl ... select(.name=="KubeNodePressure")`
  → `2m`/`warning` или в PrometheusRule `KubeNodePressure 2m warning`,
  `KubeNodeEviction 1m warning` (сценарии
  «Правило KubeNodePressure...», «Правило NodeMemoryAvailableLow...»,
  «Правила вытеснений и Failed-подов...», «Правило MonitoringDaemonSetDegraded...»)
  [US5].
- [x] 3.10 Проверить выражения на историческом срезе инцидента
  `2026-12-21T11:10:00Z` (16:10 +05): через port-forward
  `svc/vmselect-metrics 8481:8481` выполнить запросы PromQL
  `NodeMemoryAvailableLow`, `NodePodFailed`, `KubeNodeEviction` на момент
  инцидента; ожидаемо: для `NodePodFailed` есть `nuc3` с подами
  `node-exporter`/`otel-agent-collector`/`topolvm-controller-*`, для
  `KubeNodeEviction` есть серия `nuc3` с
  `eviction_signal="allocatableMemory.available"`, для `NodeMemoryAvailableLow`
  запрос валиден (`status: success`); фиксируется в README мониторинга
  (трассировка: design D4) [US5].
- [x] 3.11 Проверить отсутствие активных новых алертов при штатной работе:
  `curl -s --resolve alertmanager.homelab.lan:443:192.168.88.212
  https://alertmanager.homelab.lan/api/v2/alerts?active=true | jq -r
  '.[].labels.alertname' | sort -u` → среди имён нет `NodeMemoryAvailableLow`,
  `NodePodFailed`, `MonitoringDaemonSetDegraded`, `KubeNodePressure`,
  `KubeNodeEviction`; при этом `KubeNodeStatus`... (трассировка: design D4,
  DoD) [US5].

## 4. Доводка

- [x] 4.1 Обновить `k8s/monitoring/README.md`: строки файлов
  (`node-memory-alerts.yaml`), состав правил `node-memory.rules`, настройка
  `customRules`/`priorityClassName`, команды установки/проверки с фактическим
  выводом и историческим срезом инцидента; проверить:
  `rg -n "node-memory-alerts|NodeMemoryAvailableLow|NodePodFailed|MonitoringDaemonSetDegraded|priorityClassName"
  k8s/monitoring/README.md` → все записи присутствуют (трассировка: DoD) [US4] [US5].
- [x] 4.2 Обновить `docs/plan.md` (строка «Kubelet (резервы и вытеснение)»:
  новые значения `256Mi`/`200Mi`/`350Mi`, allocatable `nuc1`
  `11418792Ki`, `nuc2` `15515076Ki`, `nuc3` `3217544Ki`,
  `memory.max` `3504480256`; строка «Наблюдаемость»: алерты
  `node-memory.rules` и `priorityClassName: high-priority` у мониторинговых
  DaemonSet); проверить `rg -n "11418792|15515076|3217544|3504480256|node-memory-alerts"
  docs/plan.md` → значения и ссылка на файл есть (трассировка: DoD) [US1]–[US5].
- [x] 4.3 Обновить `docs/versions.md`: добавить запись журнала от 21.12.2026
  о пересмотре резервов/порогов kubelet, защите мониторинговых DaemonSet и
  правилах алертов (новых пинов нет); проверить:
  `rg -n "3217544|node-memory-alerts|256Mi" docs/versions.md` → запись есть
  (трассировка: DoD) [US1]–[US5].
- [x] 4.4 Проверить откат на одной ноде без влияния на кластер: на `nuc1`
  выполнить `sudo bash /tmp/apply-node-config.sh --rollback
  /var/backups/kubelet-resources-<ts>` → allocatable `10792104Ki`, `kubelet
  active`, `nuc1 Ready`, etcd 3/3; затем повторно применить
  `sudo bash /tmp/apply-node-config.sh` → allocatable `11418792Ki`, значения
  вернулись (трассировка: design «Откат», DoD) [US1] [US2].
- [x] 4.5 Проверить чистоту спеки: `openspec validate
  nuc3-memory-rebalance-and-alerts --strict` → valid; `openspec validate --all
  --strict` → все passed; зафиксировать фактические выводы проверок в
  `tasks.md`/README (трассировка: DoD) [US1]–[US5].
- [x] 4.6 Проверить регрессии: `kubectl get nodes` → 3× `Ready`;
  `kubectl -n monitoring get pods -o wide | rg "node-exporter|otel-agent"` →
  3+3 `Running`; `kubectl -n monitoring get vmrules node-memory-alerts -o
  jsonpath='{.status}'` → `operational`; `kubectl get priorityclass
  high-priority -o jsonpath='{.value}'` → `2000000`; `kubectl -n kube-system
  exec etcd-nuc1 -- etcdctl ... endpoint health --cluster` → 3 healthy
  (трассировка: DoD, риски) [US1]–[US5].

## Фактические результаты проверок (21.12.2026)

- **Baseline (1.1–1.2)**: etcd snapshot `/var/backups/etcd-before-nuc3-rebalance.db`
  (78 MB, `Snapshot saved`); `/tmp/kubelet-config-before-rebalance.yaml`,
  `/tmp/monitoring-values-before.yaml`, `/tmp/nodes-memory-before.txt`
  (`nuc1 10792104Ki`, `nuc2 14888388Ki`, `nuc3 3844232Ki`); 3× `Ready`,
  etcd 3 `started`, `node-exporter` 3/3 и `otel-agent-collector` 3/3 `Running`;
  `nuc3` `MemAvailable 565 MiB`, `kubelet active`.
- **Скрипты/values (2.1–2.6)**: `py_compile`/`bash -n` — код 0; `helm template`
  кэш/репо `prometheus-community/kube-prometheus-stack 96.8.1` →
  `priorityClassName: high-priority` у node-exporter, `KubeNodePressure for: 2m`
  + `severity: warning`, `KubeNodeEviction for: 1m`; `kubectl apply
  --dry-run=server` для `otel-collectors.yaml` и `node-memory-alerts.yaml` —
  `configured/created (server dry run)`.
- **ConfigMap и ноды (3.1–3.3)**: бэкап ConfigMap
  `/tmp/kubelet-config-20261221-172005.yaml`; `data.kubelet` и
  `/var/lib/kubelet/config.yaml` на всех нодах: `systemReserved/kubeReserved
  memory: 256Mi`, `evictionHard memory.available: 200Mi`, `evictionSoft
  memory.available: 350Mi`/`gracePeriod: 1m`, `evictionPressureTransitionPeriod:
  30s`. Бэкапы нод: `nuc1 /var/backups/kubelet-resources-20261221-152010`,
  `nuc2 ...-152030`, `nuc3 ...-152044`. Allocatable: `nuc1 11418792Ki`,
  `nuc2 15515076Ki`, `nuc3 3217544Ki`; `nuc3 kubepods.slice/memory.max =
  3504480256`; между нодами etcd 3/3 healthy; `kubectl get nodes` 3× `Ready`.
- **Наблюдение nuc3 (3.4)**: 12:21–12:28Z (15:21–15:28 MSK) `MemoryPressure=False`,
  `memory.events.local max=2800` без роста, `MemAvailable 609–862 MiB`,
  `kubepods.slice/memory.current` 2.7–3.1 GiB, `kubelet active`, среди подов
  `nuc3` нет `Evicted`/`Failed`. Иерархический `memory.events max` вырос
  `5551 → 5893` из-за лимита дочернего пода `otel-agent` (`limits.memory:
  128Mi`), поэтому критерий в спеке уточнён до `memory.events.local`.
- **Идемпотентность (3.5)**: `patch-kubelet-config.py` →
  `kubelet-config: уже обновлён (без изменений)`; на всех нодах
  `apply-node-config.sh` → `уже актуально: ... совпадает с kubelet-config`,
  `ActiveEnterTimestamp` не изменился (`nuc1 15:24:20 MSK`,
  `nuc2 15:20:30 MSK`, `nuc3 15:20:44 MSK`); `kubectl apply` правил и
  `otel-collectors.yaml` → `unchanged`.
- **Приоритеты (3.6–3.7)**: `helm -n monitoring status monitoring` — REVISION 17
  `deployed`; `ds monitoring-prometheus-node-exporter` и `otel-agent-collector`
  — `3/3 Ready`, `priorityClassName=high-priority`; все 6 подов (3+3) `Running`
  с `priorityClassName=high-priority`; `PriorityClass high-priority` = `2000000`.
- **Алерты (3.8–3.11)**: `PrometheusRule node-memory-alerts` label
  `release=monitoring`, `vmrules node-memory-alerts` — `operational`;
  VMAlert `/api/v1/rules`: `NodeMemoryAvailableLow ok`, `NodePodFailed ok`,
  `MonitoringDaemonSetDegraded ok`, `KubeNodePressure duration=120 severity=warning
  health=ok`, `KubeNodeEviction duration=60 severity=warning health=ok`.
  Исторический срез `time=1797851400` (21.12.2026T11:10:00Z): `NodePodFailed`
  → `nuc3` с подами `monitoring-prometheus-node-exporter-*`,
  `otel-agent-collector-*`, `topolvm-controller-*`; `KubeNodeEviction` → `nuc3`
  `eviction_signal=allocatableMemory.available`; `NodeMemoryAvailableLow` —
  `status: success`. Активные алерты Alertmanager: только `Watchdog`.
- **Доводка/откат (4.1–4.6)**: README kubelet/monitoring, `docs/plan.md`,
  `docs/versions.md` обновлены; откат/повторное применение на `nuc1`:
  `--rollback /var/backups/kubelet-resources-20261221-152346` → allocatable
  `10792104Ki`, `kubelet active`; повторный `apply-node-config.sh` → бэкап
  `...-152420`, allocatable `11418792Ki`, etcd 3/3 healthy; финальные
  регрессии: 3× `Ready`, `MemoryPressure=False`, etcd 3/3 `started`
  + endpoint health, `node-exporter`/`otel-agent` 3+3 `Running`, vmrules
  `operational`; `openspec validate nuc3-memory-rebalance-and-alerts --strict` →
  valid, `openspec validate --all --strict` → `14 passed, 0 failed`.

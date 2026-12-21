# observability/node-health-alerts Specification

## Purpose

Алерты о здоровье нод и мониторинговых DaemonSet: давление памяти
(`MemoryPressure`/низкий `MemAvailable`), вытеснения и Failed-поды на ноде,
деградация `prometheus-node-exporter`/`otel-agent-collector`. Правила
загружаются VMAlert через `PrometheusRule` → `VMRule` и доставляются
Alertmanager → Telegram существующим receiver `alerts`; изменение —
`nuc3-memory-rebalance-and-alerts` (инцидент 21.12.2026 на `nuc3`).

## Requirements

### Requirement: Давление памяти на ноде поднимает warning раньше массового вытеснения

Штатное правило `KubeNodePressure` SHALL после настройки `customRules` срабатывать
при `MemoryPressure=true` через `2m` с `severity: warning` (вместо `10m`/`info`).

#### Scenario: Правило KubeNodePressure имеет for 2m и severity warning

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule monitoring-kube-prometheus-kubernetes-system-kubelet -o jsonpath='{range .spec.groups[].rules[?(@.alert=="KubeNodePressure")]}{.alert} {.for} {.labels.severity}{"\n"}{end}'`
- **THEN** вывод — `KubeNodePressure 2m warning`, а `vmrule` с этим именем имеет
  статус `operational`

### Requirement: Низкий запас MemAvailable определяется по абсолютному порогу

Правило `NodeMemoryAvailableLow` SHALL срабатывать при
`node_memory_MemAvailable_bytes < 500MiB` дольше `5m` с `severity: warning` и
меткой `node`, полученной сопоставлением `node-exporter` с `kube_node_info`.

#### Scenario: Правило NodeMemoryAvailableLow загружено VMAlert

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule node-memory-alerts -o jsonpath='{.spec.groups[?(@.name=="node-memory.rules")].rules[?(@.alert=="NodeMemoryAvailableLow")].expr}'`
  и `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080`
- **THEN** вывод содержит `node_memory_MemAvailable_bytes`, `500 * 1024 * 1024`
  и `group_left(node) kube_node_info`, а
  `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] | select(.name=="node-memory.rules") | .rules[] | select(.name=="NodeMemoryAvailableLow") | .health'`
  печатает `ok`

### Requirement: Вытеснения и Failed-поды на ноде видны в алертах

Правило `KubeNodeEviction` SHALL иметь `severity: warning` и `for: 1m`, а
правило `NodePodFailed` SHALL срабатывать на `kube_pod_status_phase{phase="Failed"} == 1`
с меткой `node` дольше `2m` и `severity: warning`.

#### Scenario: Правила вытеснений и Failed-подов загружены

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule node-memory-alerts -o jsonpath='{.spec.groups[0].rules[?(@.alert=="NodePodFailed")].expr}'`
  и
  `kubectl -n monitoring get prometheusrule monitoring-kube-prometheus-kubernetes-system-kubelet -o jsonpath='{range .spec.groups[].rules[?(@.alert=="KubeNodeEviction")]}{.alert} {.for} {.labels.severity}{"\n"}{end}'`
- **THEN** первый вывод содержит `kube_pod_status_phase`, `phase="Failed"` и
  `group_left(node) kube_pod_info`, второй — `KubeNodeEviction 1m warning`, а
  запрос к `vmselect` с выражением `NodePodFailed` на историческом срезе
  `2026-12-21T11:10:00Z` возвращает `nuc3`

### Requirement: Деградация мониторинговых DaemonSet видна раньше 15 минут

Правило `MonitoringDaemonSetDegraded` SHALL срабатывать при
`number_ready < desired_number_scheduled` для `prometheus-node-exporter` или
`otel-agent-collector` дольше `5m` с `severity: warning`.

#### Scenario: Правило MonitoringDaemonSetDegraded загружено VMAlert

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule node-memory-alerts -o jsonpath='{.spec.groups[0].rules[?(@.alert=="MonitoringDaemonSetDegraded")].expr}'`
  и `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080`
- **THEN** выражение содержит `kube_daemonset_status_number_ready`,
  `monitoring-prometheus-node-exporter|otel-agent-collector` и
  `kube_daemonset_status_desired_number_scheduled`, а VMAlert отдаёт для него
  `health: ok`

### Requirement: Правила node-memory-alerts доставляются контуром алертов

`PrometheusRule` `monitoring/node-memory-alerts` SHALL иметь метку
`release: monitoring`, чтобы оператор VictoriaMetrics конвертировал его в
`VMRule` и VMAlert оценивал правила с доставкой через существующий receiver
`alerts`.

#### Scenario: PrometheusRule сконвертирован в VMRule

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule node-memory-alerts -o jsonpath='{.metadata.labels.release}'`
  и `kubectl -n monitoring get vmrules node-memory-alerts -o jsonpath='{.status}'`
- **THEN** первая команда печатает `monitoring`, вторая — `operational`

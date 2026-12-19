# Spec Delta

## ADDED Requirements

### Requirement: Мониторинг и правила kube-proxy отключены при Cilium kube-proxy replacement

В кластере без `kube-proxy` (Cilium с `kubeProxyReplacement=true`)
kube-prometheus-stack SHALL NOT создавать ServiceMonitor, дашборд и правила
алертов kube-proxy; Prometheus MUST NOT загружать правило `KubeProxyDown`, а
Alertmanager MUST NOT получать и доставлять этот алерт.

#### Scenario: Правило KubeProxyDown не загружено в Prometheus

- **WHEN** выполняют `curl -s localhost:9090/api/v1/rules?type=alert | jq -r '.data.groups[].rules[].name' | rg -x 'KubeProxyDown|KubeProxyInstanceUnreachable'`
- **THEN** совпадений нет (пустой вывод, код `rg` `1`), остальные группы правил
  kube-prometheus-stack на месте (`node-exporter`, `kubernetes-system`,
  `alertmanager.rules` и др.)

#### Scenario: Ресурсы мониторинга kube-proxy удалены из кластера

- **WHEN** выполняют `kubectl -n monitoring get prometheusrule monitoring-kube-prometheus-kubernetes-system-kube-proxy` и `kubectl -n monitoring get servicemonitor monitoring-kube-prometheus-kube-proxy`
- **THEN** обе команды возвращают `NotFound`; `kubectl -n monitoring get cm monitoring-kube-prometheus-proxy` также `NotFound`

#### Scenario: Алерт KubeProxyDown не появляется в Alertmanager и Telegram

- **WHEN** после обновления конфигурации проверяют `curl -s localhost:9093/api/v2/alerts | jq -r '.[].labels.alertname' | sort -u` и чат Telegram
- **THEN** `KubeProxyDown` отсутствует в активных алертах Alertmanager и новых
  сообщений с `KubeProxyDown` в Telegram нет

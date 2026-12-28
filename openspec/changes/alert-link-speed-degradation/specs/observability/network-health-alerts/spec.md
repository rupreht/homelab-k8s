## ADDED Requirements

### Requirement: Деградация скорости проводного линка до 100 Мбит/с и ниже поднимает алерт

Правило `NetworkLinkSpeedLow` в группе `network-interface.rules`
`PrometheusRule` `monitoring/network-monitoring.rules` SHALL быть загружено
VMAlert и срабатывать при согласованной скорости проводного интерфейса
`device=~"eno1|enp.*|eth.*"` ≤ 100 Мбит/с
(`node_network_speed_bytes <= 12500000` и `> 0`) дольше `5m`, с
`severity: warning`, `component: network`; имя ноды подтягивается из
`node_uname_info`.

#### Scenario: Правило NetworkLinkSpeedLow загружено в VMAlert

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule network-monitoring.rules -o jsonpath='{range .spec.groups[?(@.name=="network-interface.rules")].rules[?(@.alert=="NetworkLinkSpeedLow")]}{.expr} {.for} {.labels.severity}{"\n"}{end}'`
  и `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080`,
  затем `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] | select(.name=="network-interface.rules") | .rules[] | select(.name=="NetworkLinkSpeedLow") | [.name,.health] | @tsv'`
- **THEN** вывод первого запроса содержит `node_network_speed_bytes`,
  `12500000`, `5m` и `warning`, а второй печатает `NetworkLinkSpeedLow	ok`

#### Scenario: В штатной сети (1 Гбит/с) правило не горит

- **WHEN** выполняют (порт-форвард `svc/vmselect-metrics 8481:8481`)
  `curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=(node_network_speed_bytes{job="node-exporter",device=~"eno1|enp.*|eth.*"} <= 12500000 and node_network_speed_bytes{job="node-exporter",device=~"eno1|enp.*|eth.*"} > 0) * on(instance) group_left(nodename) node_uname_info'`
  и запрос с `ALERTS{alertname="NetworkLinkSpeedLow",alertstate="firing"}`
- **THEN** оба результата пустые (все проводные линки согласованы на
  1 Гбит/с), а запрос с порогом `<= 125000000` возвращает `3` серии `eno1`
  (`nuc1`/`nuc2`/`nuc3`) — метрика и селектор валидны

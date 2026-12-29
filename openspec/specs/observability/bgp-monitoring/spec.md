# observability/bgp-monitoring Specification

## Purpose

Алерты и дашборд по BGP Control Plane Cilium: состояние BGP-сессий с пиром
(MikroTik, ASN 64512), количество анонсированных маршрутов LB-IP и скорость
реконсиляции. Метрики — `cilium_bgp_control_plane_*` с `cilium-agent :9962`
(ServiceMonitor `kube-system/cilium-agent`, `release: monitoring`), доставка —
VMAlert → Alertmanager (внешние уведомления отключены).

## Requirements

### Requirement: Падение BGP-сессии поднимает critical-алерт

Правило `CiliumBGPSessionDown` SHALL срабатывать при
`cilium_bgp_control_plane_session_state == 0` дольше `2m` с `severity: critical`
и метками ноды (`node`), пира (`neighbor`) и `neighbor_asn` в аннотациях
(`1 = Up`, `0 = Down` — по HELP метрики).

#### Scenario: Правило CiliumBGPSessionDown загружено VMAlert

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule bgp-monitoring.rules -o jsonpath='{range .spec.groups[?(@.name=="bgp.rules")].rules[?(@.alert=="CiliumBGPSessionDown")]}{.expr} {.for} {.labels.severity}{"\n"}{end}'`
  и `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080`
- **THEN** вывод содержит `cilium_bgp_control_plane_session_state == 0`,
  `2m` и `critical`, а
  `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] | select(.name=="bgp.rules") | .rules[] | select(.name=="CiliumBGPSessionDown") | .health'`
  печатает `ok`

#### Scenario: Сессии BGP видны в VictoriaMetrics по всем нодам

- **WHEN** выполняют
  `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481` и
  `curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=cilium_bgp_control_plane_session_state'`
- **THEN** результат содержит 3 серии (`node` = `nuc1`, `nuc2`, `nuc3`,
  `neighbor=192.168.88.1:179`, `neighbor_asn=64512`, `local_asn=64513`) со
  значением `1`

### Requirement: Отсутствие анонсов при поднятой сессии поднимает алерт

Правило `CiliumBGPNoAdvertisedRoutes` SHALL срабатывать, когда
`cilium_bgp_control_plane_advertised_routes == 0` при
`cilium_bgp_control_plane_session_state == 1` для той же ноды и пира, дольше
`10m`, с `severity: warning`.

#### Scenario: Правило CiliumBGPNoAdvertisedRoutes загружено

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule bgp-monitoring.rules -o jsonpath='{range .spec.groups[?(@.name=="bgp.rules")].rules[?(@.alert=="CiliumBGPNoAdvertisedRoutes")]}{.expr}{"\n"}{end}'`
- **THEN** вывод содержит `cilium_bgp_control_plane_advertised_routes == 0` и
  `cilium_bgp_control_plane_session_state == 1`, а в VMAlert правило имеет
  `health: ok`

### Requirement: Медленная реконсиляция и пропажа метрик BGP видны в алертах

Правила `CiliumBGPReconcileSlow` (p99
`cilium_bgp_control_plane_reconcile_run_duration_seconds` по окну `1h` > 1 с,
`15m`, warning) и `CiliumBGPMetricsAbsent`
(`absent(cilium_bgp_control_plane_session_state)`, `30m`, warning) SHALL быть
загружены VMAlert.

#### Scenario: Правила реконсиляции и доступности метрик загружены

- **WHEN** выполняют
  `kubectl -n monitoring get prometheusrule bgp-monitoring.rules -o jsonpath='{range .spec.groups[?(@.name=="bgp.rules")].rules[*]}{.alert}{"\n"}{end}'`
- **THEN** вывод содержит `CiliumBGPReconcileSlow` и `CiliumBGPMetricsAbsent`,
  а `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] |
  select(.name=="bgp.rules") | .rules[].health'` печатает только `ok`

### Requirement: Дашборд «BGP (Cilium)» импортируется в Grafana

Дашборд `k8s/monitoring/bgp-dashboard.json` (uid `nuc8-bgp`) с панелями
«состояние BGP-сессий по нодам», «сводка Up/Down», «анонсированные и полученные
маршруты», «длительность реконсиляции (p50/p99)» SHALL импортироваться в
Grafana скриптом `k8s/monitoring/import-dashboard.sh`, который обходит все
`*-dashboard.json` каталога идемпотентно (`POST /api/dashboards/db`,
`overwrite: true`).

#### Scenario: Дашборд BGP импортируется вместе с остальными

- **WHEN** выполняют `k8s/monitoring/import-dashboard.sh`
- **THEN** скрипт печатает `OK: дашборд импортирован — uid: nuc8-bgp` (и
  строки для `nuc8-network-health`), повторный запуск завершается тем же
  успехом

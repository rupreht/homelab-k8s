# Design: мониторинг BGP (Cilium BGP Control Plane)

## Целевая среда

Кластер homelab (3× NUC8, Cilium 1.20.5, VictoriaMetrics + VMAlert + Alertmanager
→ Telegram). BGP Control Plane включён (`k8s/cilium/bgp-*.yaml`):

- `CiliumBGPClusterConfig` `cilium-bgp`: инстанс `instance-64513`, local ASN
  **64513**, пир `mikrotik` (`peerASN: 64512`, `peerAddress: 192.168.88.1`,
  `CiliumBGPPeerConfig` `cilium-peer`, ipv4/unicast, hold 90s, keepalive 30s,
  graceful restart 120s);
- `CiliumBGPAdvertisement` `bgp-advertisements`: анонсируются `LoadBalancerIP`
  сервисов с меткой `bgp: advertise` (LB-пул `192.168.88.200–240`).

Метрики BGP уже скрейпятся с `cilium-agent :9962` (change
`network-and-power-monitoring`: `prometheus.enabled` + ServiceMonitor
`kube-system/cilium-agent`, `release: monitoring`, интервал 30s).

## Метрики (сверено с живым кластером 27.12.2026)

| Метрика | Метки | Значение сейчас | Смысл |
| --- | --- | --- | --- |
| `cilium_bgp_control_plane_session_state` | `node`, `neighbor`, `neighbor_asn`, `local_asn`, `instance_name` | 3 серии, все `1` | HELP: `Up = 1 or Down = 0` |
| `cilium_bgp_control_plane_advertised_routes` | + `afi`, `safi` | по `5` на ноду (`ipv4/unicast`) | сколько маршрутов анонсируется пиру |
| `cilium_bgp_control_plane_received_routes` | + `afi`, `safi` | `0` (`nuc1`), `5` (`nuc2`/`nuc3`) | получено от пира |
| `cilium_bgp_control_plane_reconcile_run_duration_seconds_{bucket,count,sum}` | `node`, `le` | ~26–31 реконсиляций/час на ноду, p99 ≈ 5 мс | длительность реконсиляции BGP-менеджера |

Метка `node` появляется на всех сериях (VMAgent relabel по поду
DaemonSet'а), поэтому правила не требуют `group_left(node_uname_info)`.

Наблюдение: `received_routes` на `nuc1` = 0 при 5 на `nuc2`/`nuc3` — MikroTik
анонсирует в Cilium маршруты (вероятно, только на часть сессий/пиров); на
анонсы LB-IP не влияет, поэтому в алерты не входит (Out of Scope).

## Правила алертов (`k8s/monitoring/bgp-alerts.yaml`)

`PrometheusRule` `monitoring/bgp-monitoring.rules` (`release: monitoring`),
группа `bgp.rules`:

| Алерт | Выражение | for | severity |
| --- | --- | --- | --- |
| `CiliumBGPSessionDown` | `cilium_bgp_control_plane_session_state == 0` | 2m | critical |
| `CiliumBGPNoAdvertisedRoutes` | `(cilium_bgp_control_plane_advertised_routes == 0) and on(node, neighbor) (cilium_bgp_control_plane_session_state == 1)` | 10m | warning |
| `CiliumBGPReconcileSlow` | `histogram_quantile(0.99, sum by (le, node) (rate(cilium_bgp_control_plane_reconcile_run_duration_seconds_bucket[1h]))) > 1` | 15m | warning |
| `CiliumBGPMetricsAbsent` | `absent(cilium_bgp_control_plane_session_state)` | 30m | warning |

Почему так:
- `session_state` — бинарный индикатор Up/Down (HELP самой метрики), поэтому
  порог `== 0`, а не «нет серии»; пропажу серий ловит отдельный
  `CiliumBGPMetricsAbsent` (сломанный скрейп `:9962`).
- `CiliumBGPNoAdvertisedRoutes` сравнивает только при поднятой сессии (иначе
  при Down анонсы законно 0) и матчится по `(node, neighbor)` — пир один, но
  правило корректно при добавлении второго.
- Реконсиляция идёт ~раз в 2 минуты, поэтому окно `1h` (на `[5m]`/`[15m]`
  гистограмма пуста); p99 ≈ 5 мс, порог 1 с — запас на порядки.
- `critical` только у Down-сессии (теряются все LB-IP на ноде), остальные —
  `warning`.

## Дашборд «BGP (Cilium)» (`k8s/monitoring/bgp-dashboard.json`)

uid `nuc8-bgp`, datasource-переменная `${DS_PROMETHEUS}`, как у остальных
дашбордов. Панели:

| Панель | Запрос |
| --- | --- |
| Состояние BGP-сессий по нодам (0=Down, 1=Up) | `cilium_bgp_control_plane_session_state` (legend `{{node}} → {{neighbor}} AS{{neighbor_asn}}`) |
| Сводка: сессий Up / всего | stat: `sum(cilium_bgp_control_plane_session_state)` и `count(cilium_bgp_control_plane_session_state)` |
| Анонсированные маршруты (LB-IP) | `sum by (node, afi, safi) (cilium_bgp_control_plane_advertised_routes)` |
| Полученные маршруты от пира | `sum by (node, afi, safi) (cilium_bgp_control_plane_received_routes)` |
| Длительность реконсиляции (p50/p99) | `histogram_quantile(0.50\|0.99, sum by (le, node) (rate(..._bucket[1h])))` |
| Частота реконсиляций | `sum by (node) (rate(..._count[1h])) * 3600` |

## Импорт дашбордов (`k8s/monitoring/import-dashboard.sh`)

Скрипт становится общим для каталога: без аргументов импортирует все
`*-dashboard.json` из `k8s/monitoring/` (`network-dashboard.json`,
`bgp-dashboard.json`), можно передать конкретные файлы. Для каждого файла —
валидация JSON и `POST /api/dashboards/db` с `overwrite: true` (идемпотентно),
вывод `OK: дашборд импортирован — uid: <uid> , version: <N>`; ошибка любого
файла → ненулевой код выхода. `k8s/hw-monitoring/import-dashboard.sh` не
трогаем (дашборд лежит в другом каталоге).

## Порядок применения и откат

1. `kubectl apply -f k8s/monitoring/bgp-alerts.yaml`.
2. `k8s/monitoring/import-dashboard.sh` (импортирует network + bgp дашборды).

Откат: `kubectl delete -f k8s/monitoring/bgp-alerts.yaml`; удалить дашборд
`nuc8-bgp` через API Grafana
(`DELETE /api/dashboards/uid/nuc8-bgp`). Метрики `cilium_bgp_*` остаются в
VictoriaMetrics (нужны для `network-health-alerts`, retention 15d).

## Риски

- `CiliumBGPSessionDown` срабатывает на 2m: при рестарте `cilium-agent` (rolling
  update DaemonSet'а) сессия поднимается за секунды (graceful restart 120s),
  ложных срабатываний не ожидается.
- `received_routes` на `nuc1` = 0 — не алертим (см. выше), но видно на
  дашборде.

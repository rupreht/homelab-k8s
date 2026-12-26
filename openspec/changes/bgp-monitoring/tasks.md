# Tasks: мониторинг BGP (Cilium BGP Control Plane)

## Фаза 1 — Правила алертов

- [x] 1.1. Создать `k8s/monitoring/bgp-alerts.yaml` (`PrometheusRule`
  `bgp-monitoring.rules`, `release: monitoring`, группа `bgp.rules`):
  `CiliumBGPSessionDown` (`session_state == 0`, 2m, critical),
  `CiliumBGPNoAdvertisedRoutes` (`advertised_routes == 0 and on(node, neighbor)
  session_state == 1`, 10m, warning), `CiliumBGPReconcileSlow` (p99 за 1h > 1s,
  15m, warning), `CiliumBGPMetricsAbsent` (30m, warning).
  Проверка: `kubectl apply -f k8s/monitoring/bgp-alerts.yaml` →
  `kubectl -n monitoring get vmrule bgp-monitoring.rules` → `operational`.

## Фаза 2 — Дашборд и импорт

- [x] 2.1. Создать `k8s/monitoring/bgp-dashboard.json` (uid `nuc8-bgp`):
  состояние сессий по нодам, сводка Up/всего, advertised/received routes,
  длительность и частота реконсиляции.
  Проверка: `python3 -c "import json; json.load(open('k8s/monitoring/bgp-dashboard.json'))"`.
- [x] 2.2. Обобщить `k8s/monitoring/import-dashboard.sh`: без аргументов
  импортирует все `*-dashboard.json` каталога (или переданные файлы),
  идемпотентно (`overwrite: true`).
  Проверка: `k8s/monitoring/import-dashboard.sh` → строки `OK: ... uid:
  nuc8-bgp` и `uid: nuc8-network-health`; повторный запуск — снова `OK`.

## Фаза 3 — Проверка в кластере

- [x] 3.1. Проверить правила в VMAlert:
  `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080` и
  `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] |
  select(.name=="bgp.rules") | .rules[] | [.name,.health,.state] | @tsv'` →
  4 правила, все `health=ok`, в штате `inactive`.
- [x] 3.2. Проверить метрики: `cilium_bgp_control_plane_session_state` — 3 серии
  `= 1` (`nuc1`/`nuc2`/`nuc3`, `neighbor=192.168.88.1:179`);
  `cilium_bgp_control_plane_advertised_routes` — 5 на ноду.
- [x] 3.3. Проверить дашборд в Grafana (импорт прошёл, uid `nuc8-bgp`).

## Фаза 4 — Документация и DoD

- [x] 4.1. Обновить `k8s/monitoring/README.md` (файлы, проверка, диагностика,
  откат), `docs/plan.md` (строка «Наблюдаемость»), `docs/versions.md`.
- [x] 4.2. Закрыть чек-лист, `openspec validate bgp-monitoring`, закоммитить в
  ветку `feat/bgp-monitoring`, PR → merge → `openspec archive bgp-monitoring`.

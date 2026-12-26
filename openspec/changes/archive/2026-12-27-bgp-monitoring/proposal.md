# Proposal: мониторинг BGP (Cilium BGP Control Plane) — дашборд и алерты

## Why

Cilium BGP Control Plane (ASN 64513 → MikroTik 64512, `192.168.88.1`) анонсирует
LB-IP сервисов (`192.168.88.200–240`, метка `bgp: advertise`). Метрики
`cilium_bgp_control_plane_*` уже скрейпятся с `cilium-agent :9962` (change
`network-and-power-monitoring`), но:

- в Grafana нет дашборда BGP (штатный `cilium-dashboard.json` из чарта
  Cilium 1.20.5 не включён и BGP-панелей не содержит);
- нет алертов на падение BGP-сессии, отсутствие анонсов и медленную
  реконсиляцию — сейчас о деградации BGP можно узнать только вручную
  (`cilium bgp peers`, RouterOS).

Потеря BGP-сессии или анонсов = внешние LB-IP (Grafana, Alertmanager, Hubble
UI, Keycloak и др.) перестают быть достижимы из LAN.

## What Changes

- Новый `PrometheusRule` `bgp-monitoring.rules` (`k8s/monitoring/bgp-alerts.yaml`):
  `CiliumBGPSessionDown` (critical), `CiliumBGPNoAdvertisedRoutes`,
  `CiliumBGPReconcileSlow`, `CiliumBGPMetricsAbsent` (warning).
- Grafana-дашборд «BGP (Cilium)» (`k8s/monitoring/bgp-dashboard.json`, uid
  `nuc8-bgp`): состояние сессий по нодам/пирам, advertised/received routes,
  длительность реконсиляции, сводка Up/Down.
- `k8s/monitoring/import-dashboard.sh` становится общим для всех дашбордов
  каталога (`*-dashboard.json`), импортирует их идемпотентно.

Не меняет: скрейп `cilium-agent :9962` (уже включён), конфигурацию BGP
(`k8s/cilium/bgp-*.yaml`), маршруты Alertmanager, доступы.

## Capabilities

### New Capabilities
- `observability/bgp-monitoring`: алерты и дашборд по BGP Control Plane Cilium
  (сессии с пиром, анонсы маршрутов, реконсиляция).

### Modified Capabilities
<!-- нет: существующие capability не меняют требований -->

## Impact

- Затрагиваемые пути: `k8s/monitoring/` (новые `bgp-alerts.yaml`,
  `bgp-dashboard.json`; правки `import-dashboard.sh`, `README.md`),
  `docs/plan.md`, `docs/versions.md`.
- Внешние эффекты: нет. Новых портов, DNS-записей, LB-IP нет; правила идут в
  существующий контур VMAlert → Alertmanager → Telegram (`alerts`).
- Кластер: только `PrometheusRule` и импорт дашборда в Grafana (БД), ноды и
  сеть не затрагиваются.

## Out of Scope

- Мониторинг BGP на стороне MikroTik RouterOS (сессии/маршруты на роутере,
  SNMP/API-экспортёр) — отдельная задача.
- Алерты на `received_routes` (MikroTik → Cilium: сейчас 0 на `nuc1`, 5 на
  `nuc2`/`nuc3`; для анонсов LB-IP не критично) и на число анонсированных
  маршрутов сверх «ноль».
- Включение штатного `cilium-dashboard` из чарта Cilium и алерты на
  `cilium_drop_count_total` (уже в `network-monitoring.rules`).
- Изменение конфигурации BGP (`bgp-cluster-config`, `bgp-peer-config`,
  `bgp-advertisement`).

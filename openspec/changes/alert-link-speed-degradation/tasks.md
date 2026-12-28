# Tasks

## 1. Планирование

- [x] 1.1 Создать артефакты change (`proposal.md`, `design.md`,
  `specs/observability/network-health-alerts/spec.md`, `tasks.md`); проверка:
  `openspec validate alert-link-speed-degradation --strict` → valid.
  **Выполнено**: `Change 'alert-link-speed-degradation' is valid`.

## 2. Правило NetworkLinkSpeedLow

- [x] 2.1 В `k8s/monitoring/network-alerts.yaml` в группе
  `network-interface.rules` добавить правило `NetworkLinkSpeedLow`
  (`expr` по `node_network_speed_bytes{job="node-exporter",device=~"eno1|enp.*|eth.*"}`
  `< 125000000` и `> 0`, `for: 5m`, `severity: warning`,
  `component: network`, имя ноды из `node_uname_info`), обновить
  комментарий-шапку файла. Проверка: `rg -n -A6 'alert: NetworkLinkSpeedLow'
  k8s/monitoring/network-alerts.yaml` → есть `node_network_speed_bytes`,
  `125000000`, `5m`, `warning`.
  **Выполнено**: правило добавлено в `network-interface.rules` (после
  `NetworkInterfaceTransmitDrops`), в комментарии-шапке упомянута
  `node_network_speed_bytes`; `kubectl apply --dry-run=client -f` → configured.
- [x] 2.2 Проверить PromQL на VMSelect (порт-форвард
  `svc/vmselect-metrics 8481:8481`): выражение правила возвращает пустой
  вектор (все `eno1` = 125000000 Б/с), а тот же запрос с порогом
  `<= 125000000` — 3 серии `eno1` (`nuc1`/`nuc2`/`nuc3`). Факт зафиксировать.
  **Выполнено**: запрос `< 125000000` → 0 серий; `<= 125000000` → 3 серии
  (`nuc1`/`nuc2`/`nuc3`, `eno1`, `125000000` Б/с); `ALERTS{alertname="NetworkLinkSpeedLow",alertstate="firing"}` → пусто.
  (Порог расширен по запросу оператора с `<= 12500000` до `< 125000000` —
  алертить всё, что ниже гигабита; после правки повторно применено и проверено.)
- [x] 2.3 Применить: `kubectl apply -f k8s/monitoring/network-alerts.yaml`;
  проверить `kubectl -n monitoring get prometheusrule network-monitoring.rules`
  и `kubectl -n monitoring get vmrule network-monitoring.rules`, правило
  `NetworkLinkSpeedLow` в VMAlert `health: ok` и не в `firing` (порт-форвард
  `svc/vmalert-ruler 8080:8080`). Зафиксировать вывод.
  **Выполнено**: `prometheusrule/network-monitoring.rules configured`,
  `vmrule network-monitoring.rules` — `operational`; в VMAlert
  `network-interface.rules NetworkLinkSpeedLow ok inactive` (группа — 8 правил).
- [x] 2.4 Проверить идемпотентность (повторный `kubectl apply -f` без
  изменений) и откат по `design.md` (`git revert` + apply).
  **Выполнено**: повторный `kubectl apply` → `unchanged`,
  `kubectl diff -f k8s/monitoring/network-alerts.yaml` пуст; откат описан в
  `design.md`.

## 3. Документация и DoD

- [x] 3.1 Обновить `k8s/monitoring/README.md` (описание правила в строке
  `network-alerts.yaml` и раздел проверки), `docs/plan.md` (перечень правил
  `network-interface.rules` и число `warning`), `docs/versions.md` (журнал
  проверок). Проверка: `rg -n 'NetworkLinkSpeedLow' k8s/monitoring/README.md
  docs/plan.md docs/versions.md` → есть во всех трёх файлах.
  **Выполнено**: README — строка `network-alerts.yaml`, шаг 5b проверки и
  ожидаемый результат (19 правил); `docs/plan.md` — `NetworkLinkSpeedLow`,
  `19 warning`; `docs/versions.md` — запись журнала `alert-link-speed-degradation`.
- [x] 3.2 Закрыть чек-лист, `openspec validate alert-link-speed-degradation
  --strict` → valid, закоммитить в ветку
  `feat/alert-link-speed-degradation`, запушить и открыть PR в `main`.
  **Выполнено**: коммит `6542cc8`, PR
  [#72](https://github.com/rupreht/homelab-k8s/pull/72).

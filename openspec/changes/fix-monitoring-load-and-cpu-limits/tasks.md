# Tasks

## 1. Планирование

- [x] 1.1 Создать артефакты change (`proposal.md`, `design.md`,
  `specs/observability/centralized-telemetry/spec.md`, `tasks.md`); проверка:
  `openspec validate fix-monitoring-load-and-cpu-limits --strict` → valid.
  **Выполнено**: `Change 'fix-monitoring-load-and-cpu-limits' is valid`.
- [x] 1.2 После проверки эксперимента с интервалами 60s (22:52 UTC) вернуть
  интервалы на штатные 30s по решению оператора, сохранив CPU-лимиты;
  обновить артефакты change (итоговая область — только CPU-лимиты).
  **Выполнено**: интервалы возвращены на 30s (manifest + live), change и
  документация приведены к итоговому состоянию.

## 2. Основа: CPU-лимиты при интервалах 30s [US1, US2]

- [x] 2.1 В `k8s/monitoring/victoriametrics.yaml` поднять CPU-лимиты:
  `vmselect` `requests.cpu 100m → 200m`, `limits.cpu 500m → 2000m`;
  `VMAlert ruler` `requests.cpu 50m → 100m`, `limits.cpu 500m → 1000m`.
  Интервалы оставить `scrapeInterval: 30s`, `evaluationInterval: 30s`,
  `dedup.minScrapeInterval: 30s` (vmstorage/vmselect). Проверка:
  `rg -n 'cpu: (200m|100m|2000m|1000m)|scrapeInterval: 30s|evaluationInterval: 30s|dedup.minScrapeInterval: 30s' k8s/monitoring/victoriametrics.yaml`
  → у `vmselect` `200m`/`2000m`, у `vmalert` `100m`/`1000m`, интервалы `30s`.
  **Выполнено**: значения и комментарии в файле; интервалы соответствуют
  `main` (30s), CPU-лимиты подняты.
- [x] 2.2 В `k8s/monitoring/kube-prometheus-stack-values.yaml` поднять
  `limits.cpu` sidecar'а `textfile-collector` `100m → 1000m` (requests `10m`
  без изменений), интервал Grafana datasource оставить `30s`. Проверка:
  `rg -n 'defaultDatasourceScrapeInterval: 30s|limits:|cpu: 1000m' k8s/monitoring/kube-prometheus-stack-values.yaml`
  → `30s` у datasource и `limits.cpu: 1000m` у `textfile-collector`.
  **Выполнено**: sidecar `limits.cpu: 1000m`, Grafana
  `defaultDatasourceScrapeInterval: 30s`.

## 3. Сценарии (P1) [US1, US2]

- [x] 3.1 Применить изменения и проверить поды/лимиты:
  `kubectl apply -f k8s/monitoring/victoriametrics.yaml`,
  `helm upgrade --install monitoring prometheus-community/kube-prometheus-stack --version 96.8.1 -n monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml`
  (и `kubectl -n monitoring rollout restart daemonset/monitoring-prometheus-node-exporter`
  если sidecar не подхватил конфиг). Проверка: все поды `monitoring`
  `Running`; `vmselect` `200m/2`, `vmalert` `100m/1`, `textfile-collector`
  `limits.cpu=1`; `scrapeInterval=30s`, `evaluationInterval=30s`,
  `dedup=30s 30s`.
  **Выполнено** (27.12.2026 23:16 UTC): configmap/victoriametrics применены,
  helm revision `31` `deployed`, node-exporter перекатан; все поды
  `Running`; лимиты и интервалы `30s` подтверждены.
- [x] 3.2 Проверить отсутствие `429` и рост конкурентности `vmselect`:
  `kubectl -n monitoring logs -l app.kubernetes.io/name=vmalert --since=15m | rg -c 'unexpected response code 429'`
  → `0`/пусто; порт-форвард `svc/vmselect-metrics 8481:8481` →
  `vm_concurrent_select_capacity 4`, `process_cpu_cores_available 2`.
  **Выполнено**: за 15 минут после переката ошибок `429` нет, slow query за
  10 минут — 0; `vm_concurrent_select_capacity 4`,
  `process_cpu_cores_available 2`.
- [x] 3.3 Проверить throttling `textfile-collector` (PromQL из спеки, 5m) →
  `< 25` для всех трёх подов; `ALERTS{alertname="CPUThrottlingHigh",
  namespace="monitoring",container="textfile-collector",alertstate="firing"}`
  пуст; в ConfigMap `INTERVAL="${INTERVAL:-30}"`.
  **Выполнено**: throttling (5m) — `nuc1` `9.1%` (стартовый всплеск),
  `nuc2`/`nuc3` `0%`; `ALERTS{...firing}` пуст, старые info-алерты погасли;
  в ConfigMap `INTERVAL="${INTERVAL:-30}"`.

## 4. Доводка

- [x] 4.1 Обновить `k8s/monitoring/README.md`: таблица «Полезные параметры»
  (CPU-лимиты vmselect/vmalert/textfile-collector, интервалы 30s),
  схема (dedup 30s), «Диагностика» (+строки `429` и throttling
  `textfile-collector`), без изменения штатных таймингов алертов.
  Проверка: `rg -n '30s|2000m|1000m|429|textfile-collector' k8s/monitoring/README.md`
  → есть все перечисленные значения/пункты.
  **Выполнено**: README приведён к итоговому состоянию (интервалы 30s,
  CPU-лимиты и диагностика).
- [x] 4.2 Обновить `docs/plan.md` (строка наблюдаемости: CPU-лимиты и
  интервалы 30s, change `fix-monitoring-load-and-cpu-limits`) и
  `docs/versions.md` (запись от 27.12.2026: эксперимент 60s откатан,
  итог — CPU-лимиты при 30s, замеры и проверки). Проверка:
  `rg -n 'fix-monitoring-load-and-cpu-limits|2000m|1000m|30s' docs/plan.md docs/versions.md`
  → есть упоминания.
  **Выполнено**: в `docs/plan.md` интервалы возвращены на 30s, CPU-лимиты и
  change сохранены; в `docs/versions.md` запись обновлена под итоговое
  состояние (ревизия 31, замеры capacity/throttling/429).
- [x] 4.3 Проверить идемпотентность (`kubectl diff -f k8s/monitoring/victoriametrics.yaml`
  пуст; повторный `helm upgrade` без переката подов) и откат по `design.md`.
  **Выполнено**: `kubectl diff` пуст; повторный `helm upgrade` (revision `32`)
  не перекатил поды; откат описан в `design.md`
  (`git revert` + apply/helm upgrade).
- [x] 4.4 Обновить ветку `fix/monitoring-load-and-cpu-limits`, запушить и
  обновить PR #71 (заголовок/описание под итоговое состояние).
  Проверка: `git log --oneline -2` и `gh pr view --json number,title,url`.
  **Выполнено**: коммит с возвратом интервалов на 30s запушен в ветку PR
  [#71](https://github.com/rupreht/homelab-k8s/pull/71), описание PR
  обновлено.

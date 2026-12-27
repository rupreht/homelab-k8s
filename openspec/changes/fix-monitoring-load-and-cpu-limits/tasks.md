# Tasks

## 1. Планирование

- [x] 1.1 Создать артефакты change (`proposal.md`, `design.md`,
  `specs/observability/centralized-telemetry/spec.md`, `tasks.md`); проверка:
  `openspec validate fix-monitoring-load-and-cpu-limits --strict` → valid.
  **Выполнено**: `Change 'fix-monitoring-load-and-cpu-limits' is valid`.

## 2. Основа: интервалы 60s и CPU-лимиты [US1, US2, US3]

- [x] 2.1 В `k8s/monitoring/victoriametrics.yaml` снизить частоту опросов:
  `VMAgent scraper.spec.scrapeInterval: 30s → 60s`,
  `VMAlert ruler.spec.evaluationInterval: 30s → 60s`,
  `VMCluster metrics.spec.vmstorage.extraArgs.dedup.minScrapeInterval: 30s → 60s`,
  `VMCluster metrics.spec.vmselect.extraArgs.dedup.minScrapeInterval: 30s → 60s`;
  обновить комментарии (окно дедупликации = scrapeInterval). Проверка:
  `rg -n 'scrapeInterval: 60s|evaluationInterval: 60s|dedup.minScrapeInterval: 60s' k8s/monitoring/victoriametrics.yaml`
  → 1 + 1 + 2 совпадения (плюс комментарии).
  **Выполнено**: значения `60s` в 4 местах + комментарии обновлены.
- [x] 2.2 В `k8s/monitoring/kube-prometheus-stack-values.yaml` установить
  `grafana.sidecar.datasources.defaultDatasourceScrapeInterval: 60s`; в
  `k8s/monitoring/node-textfile-collector.yaml` —
  `INTERVAL="${INTERVAL:-60}"` и комментарий «раз в 60s». Проверка:
  `rg -n 'defaultDatasourceScrapeInterval: 60s' k8s/monitoring/kube-prometheus-stack-values.yaml`
  и `rg -n 'INTERVAL=.*60' k8s/monitoring/node-textfile-collector.yaml` →
  по одной строке со значениями `60s`/`60`.
  **Выполнено**: `defaultDatasourceScrapeInterval: 60s` (строка 154),
  `INTERVAL="${INTERVAL:-60}"` (строка 43) + комментарий.
- [x] 2.3 Поднять CPU-лимиты: `vmselect` `requests.cpu 100m → 200m`,
  `limits.cpu 500m → 2000m`; `VMAlert ruler` `requests.cpu 50m → 100m`,
  `limits.cpu 500m → 1000m`; sidecar `textfile-collector` `limits.cpu 100m → 1000m`
  (requests не меняются); обновить комментарии с обоснованием. Проверка:
  `rg -n -A4 'cpu: (200m|100m|1000m)' k8s/monitoring/victoriametrics.yaml k8s/monitoring/kube-prometheus-stack-values.yaml`
  → у `vmselect` `200m`/`2000m`, у `vmalert` `100m`/`1000m`, у
  `textfile-collector` `limits.cpu: 1000m` (requests `10m`).
  **Выполнено**: `vmselect 200m/2000m`, `vmalert 100m/1000m`,
  `textfile-collector requests 10m/limits 1000m`; комментарии с обоснованием.

## 3. Сценарии (P1) [US1, US2, US3]

- [x] 3.1 Применить изменения: `kubectl apply -f k8s/monitoring/node-textfile-collector.yaml`,
  `kubectl apply -f k8s/monitoring/victoriametrics.yaml`,
  `helm upgrade --install monitoring prometheus-community/kube-prometheus-stack --version 96.8.1 -n monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml`;
  проверить, что все поды `monitoring` `Running` (перекат по одному), а
  `kubectl -n monitoring get vmagent scraper -o jsonpath='{.spec.scrapeInterval}'` →
  `60s`.
  **Выполнено** (27.12.2026 22:52 UTC): ConfigMap `configured`, CR
  `vmcluster`/`vmagent`/`vmalert` `configured`, helm revision `29`
  `deployed`; перекат `vmstorage`/`vmselect`/`vmalert`/node-exporter по
  одному, все поды `Running`; `scrapeInterval` → `60s`.
- [x] 3.2 Проверить интервалы в кластере: `VMAlert evaluationInterval` → `60s`,
  `VMCluster` `dedup.minScrapeInterval: 60s` ×2,
  ConfigMap `monitoring-kube-prometheus-grafana-datasource` содержит
  `timeInterval: 60s`, в конфиге `vmagent` (secret `vmagent-scraper`)
  `global.scrape_interval: 60s` (индивидуальные ServiceMonitor'ы с явным
  `interval` сохраняют свои значения), в `node-exporter-textfile-scripts`
  `INTERVAL=60`.
  **Выполнено**: `evaluationInterval=60s`; jsonpath dedup →
  `60s`/`60s`; у `vmalert` группы `interval=1m0s`; Grafana datasource
  `timeInterval: 60s`; vmagent `global.scrape_interval: 60s`; ConfigMap
  `INTERVAL="${INTERVAL:-60}"`.
- [x] 3.3 Проверить отсутствие `429` от `vmselect`: через 15 минут
  `kubectl -n monitoring logs -l app.kubernetes.io/name=vmalert --since=15m | rg -c 'unexpected response code 429'`
  → `0` (или пусто), `kubectl -n monitoring logs -l app.kubernetes.io/name=vmselect --since=15m | rg -c 'maxConcurrentRequests'`
  → `0`.
  **Выполнено** (спустя ~7 мин после переката): оба `rg -c` пусты (0
  совпадений); `vmselect` метрики: `process_cpu_cores_available=2`,
  `vm_concurrent_select_capacity=4` (было 1 и 2).
- [x] 3.4 Проверить throttling `textfile-collector` через порт-форвард
  `svc/vmselect-metrics 8481:8481` (PromQL из спеки) → `< 25` для всех трёх
  подов; `ALERTS{alertname="CPUThrottlingHigh",namespace="monitoring",container="textfile-collector",alertstate="firing"}`
  пуст; лимит CPU в подах `textfile-collector` = `1`.
  **Выполнено**: throttling (5m) `jq4wr/lsjll/mkh5f` = `0/0/0%`;
  `ALERTS{...textfile-collector...alertstate="firing"}` → `firing: 0`;
  лимит CPU `textfile-collector` = `1` на всех трёх нодах; старые
  info-алерты по удалённым подам погасли.

## 4. Доводка

- [x] 4.1 Обновить `k8s/monitoring/README.md`: таблица «Полезные параметры»
  (scrape/evaluation/dedup 60s, Grafana 60s, CPU-лимиты vmselect/vmalert/
  textfile-collector), схема (dedup 60s), ожидаемые задержки в проверках
  алертов, строки «Диагностика» про 429 и throttling textfile-коллектора.
  Проверка: `rg -n '60s|2000m|1000m|429|textfile-collector' k8s/monitoring/README.md`
  → есть все перечисленные значения/пункты.
  **Выполнено**: обновлены файловые таблицы, схема, тайминги проверок
  (`~3–4 мин` / `~2–3 мин`), «Полезные параметры» (+строка Textfile-коллектор),
  «Диагностика» (+строки `textfile-collector` и `429`).
- [x] 4.2 Обновить `docs/plan.md` (строка наблюдаемости: интервалы 60s,
  CPU-лимиты, change `fix-monitoring-load-and-cpu-limits`) и `docs/versions.md`
  (запись от 27.12.2026 с замерами до/после и проверками). Проверка:
  `rg -n 'fix-monitoring-load-and-cpu-limits|scrapeInterval: 60s|evaluationInterval: 60s' docs/plan.md docs/versions.md`
  → есть упоминания.
  **Выполнено**: в `docs/plan.md` строка наблюдаемости дополнена
  `scrape/evaluation 60s`, `dedup 60s`, CPU-лимитами и change; в
  `docs/versions.md` добавлена запись «2026-12-27 — Частота опросов
  мониторинга 60s и запас CPU» с замерами и проверками.
- [x] 4.3 Проверить идемпотентность (`kubectl diff -f k8s/monitoring/victoriametrics.yaml`
  и `kubectl diff -f k8s/monitoring/node-textfile-collector.yaml` пусты;
  повторный `helm upgrade` без изменений) и откат по `design.md`.
  **Выполнено**: оба `kubectl diff` → rc 0, вывода нет; повторный
  `helm upgrade` → revision `30` `deployed`, creationTimestamp подов
  `node-exporter`/`vmselect`/`vmalert` не изменились (переката нет); откат
  описан в `design.md` (`git revert` + apply/helm upgrade).
- [x] 4.4 Закоммитить в ветке `fix/monitoring-load-and-cpu-limits`, запушить,
  открыть PR в `main`. Проверка: `git log --oneline -1` и
  `gh pr view --json number,title,url`. **Выполнено**: коммит `0a4c581`
  «fix(monitoring): снизить частоту опросов до 60s и добавить запас CPU»,
  ветка запушена, PR
  [#71](https://github.com/rupreht/homelab-k8s/pull/71).

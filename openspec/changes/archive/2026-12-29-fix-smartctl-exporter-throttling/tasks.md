# Tasks

## 1. Планирование

- [x] 1.1 Создать артефакты change (`proposal.md`, `design.md`,
  `specs/observability/hardware-health-alerts/spec.md`, `tasks.md`); проверка:
  `openspec validate fix-smartctl-exporter-throttling --strict` → valid.
  **Выполнено**: `Change 'fix-smartctl-exporter-throttling' is valid`.

## 2. Лимит CPU экспортёра: снять throttling на всех нодах [US1]

- [x] 2.1 В `k8s/hw-monitoring/smartctl-exporter.yaml` поднять
  `resources.limits.cpu: 200m → 1000m` (requests `50m`, memory без
  изменений), обновить комментарий о причине. Проверка:
  `rg -n -B2 -A6 'cpu: 50m' k8s/hw-monitoring/smartctl-exporter.yaml` →
  `requests.cpu: 50m`, `limits.cpu: 1000m`. **Выполнено**: в файле
  `requests.cpu: 50m`, `limits.cpu: 1000m` + комментарий с обоснованием.
- [x] 2.2 Применить: `kubectl apply -f k8s/hw-monitoring/smartctl-exporter.yaml`;
  проверка:
  `kubectl -n monitoring get daemonset smartctl-exporter -o jsonpath='{.spec.template.spec.containers[0].resources.requests.cpu} {.spec.template.spec.containers[0].resources.limits.cpu}'`
  → `50m 1`, поды `1/1 Running` по одному на ноду (`nuc1`/`nuc2`/`nuc3`).
  **Выполнено** (25.12.2026 19:30 UTC): `daemonset.apps/smartctl-exporter
  configured`, вывод `50m 1`, перекат `maxUnavailable: 1` прошёл
  (`6mb45`/`nuc1`, `ssbv8`/`nuc2`, `pv4wv`/`nuc3` — все `1/1 Running`).
- [x] 2.3 Проверить throttling через 10–15 минут (порт-форвард
  `svc/vmselect-metrics 8481:8481`):
  `curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=100 * sum(rate(container_cpu_cfs_throttled_periods_total{namespace="monitoring",container="smartctl-exporter"}[5m])) by (pod) / sum(rate(container_cpu_cfs_periods_total{namespace="monitoring",container="smartctl-exporter"}[5m])) by (pod)'`
  → значения < 25 для всех трёх подов (было 61.0/64.3/73.8%);
  `ALERTS{alertname="CPUThrottlingHigh",namespace="monitoring",container="smartctl-exporter",alertstate="firing"}`
  пуст (алерты погасли). Факт зафиксировать в задаче и README.
  **Выполнено** (25.12.2026 19:42 UTC): 0% по всем трём подам (в т.ч.
  `max_over_time` 1m-замера за 5m — 0%), `ALERTS{...alertstate="firing"}` пуст,
  в Alertmanager остались только `Watchdog` и `InfoInhibitor`,
  `up{job="smartctl-exporter"}=1` ×3, метрики S.M.A.R.T. отдаются
  (`sda` nuc1/nuc2, `nvme0` nuc3, `smart_status=1`).

## 3. Доводка

- [x] 3.1 Обновить `k8s/hw-monitoring/README.md`: строка ресурсов в
  «Полезные параметры», подраздел проверки throttling (PromQL + ожидаемый
  вывод) в «Проверка», запись про throttling в «Диагностике». Проверка:
  `rg -n 'throttl|1000m' k8s/hw-monitoring/README.md` → есть все три места.
  **Выполнено**: добавлены подраздел «Отсутствие CPU-throttling экспортёра»,
  строка «Ресурсы экспортёра» и пункт в «Диагностике»; в таблице «Файлы»
  указаны `requests 50m`/`limits 1000m`.
- [x] 3.2 Обновить `docs/plan.md` (строка аппаратного мониторинга: ресурсы
  `smartctl-exporter`) и `docs/versions.md` (журнал проверок: замер
  throttling до/после). Проверка: `rg -n 'smartctl-exporter' docs/plan.md
  docs/versions.md` → упоминание лимита `1000m` и результата замера.
  **Выполнено**: в `docs/plan.md` строка аппаратного мониторинга дополнена
  `CPU requests 50m/limits 1000m`; в `docs/versions.md` — запись «2026-12-25 —
  CPU-лимит `smartctl-exporter` (`fix-smartctl-exporter-throttling`)» с
  таблицей замеров до/после.
- [x] 3.3 Проверить идемпотентность (повторный
  `kubectl apply -f k8s/hw-monitoring/smartctl-exporter.yaml` → `unchanged`)
  и откат по `design.md` (описан `git revert` + apply). **Выполнено**:
  повторный apply не меняет `metadata.generation` DaemonSet (остаётся `4`) и
  не перезапускает поды, `kubectl diff -f ...` пуст; откат описан в
  `design.md` (`git revert` + apply → `limits.cpu: 200m`).
- [x] 3.4 Закоммитить изменения в ветке `fix/smartctl-exporter-throttling`
  (сообщение: что и зачем), запушить и открыть PR в `main`; проверка:
  `git log --oneline -1` и `gh pr view --json number,title,url`.
  **Выполнено**: коммит `89df426` «fix(hw-monitoring): снять CPU-throttling
  smartctl-exporter на всех нодах», ветка запушена, PR
  [#58](https://github.com/rupreht/homelab-k8s/pull/58).

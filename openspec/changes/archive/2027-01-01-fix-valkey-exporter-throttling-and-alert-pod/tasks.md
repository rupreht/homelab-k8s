# Tasks

## 1. Планирование

- [x] 1.1 Создать артефакты change (`proposal.md`, `design.md`,
  `specs/observability/alerting-resilience/spec.md`, `tasks.md`); проверка:
  `openspec validate fix-valkey-exporter-throttling-and-alert-pod --strict` →
  valid. **Выполнено**: `Change 'fix-valkey-exporter-throttling-and-alert-pod'
  is valid`.

## 2. Экспортёр Valkey: снять CPU-throttling [US1]

- [x] 2.1 В `k8s/raspisatr/valkey.yaml` поднять `spec.exporterResources`:
  `requests.cpu: 20m → 50m`, `limits.cpu: 100m → 1000m` (memory без изменений),
  обновить комментарий о причине. Проверка: `rg -n -A8 "exporterResources"
  k8s/raspisatr/valkey.yaml` → `50m`/`1000m`. **Выполнено**: в файле
  `requests.cpu: 50m`, `limits.cpu: 1000m` (промежуточный замер на 300m дал
  ~50% активных периодов throttled — всплеск скрейпа ~70ms CPU, поэтому
  лимит поднят до 1 CPU).
- [x] 2.2 Применить: `kubectl apply -f k8s/raspisatr/valkey.yaml`; проверка:
  `kubectl -n dev-raspisatr get pod valkey-0 -o jsonpath='{range .spec.containers[*]}{.name}={.resources.limits.cpu}{"\n"}{end}'`
  → `valkey=500m`, `metrics=1` (после пересоздания пода). **Выполнено**:
  `valkey.hyperspike.io/valkey configured`, под пересоздан
  (`startTime 2026-12-24T15:37:18Z`), вывод `valkey=500m`, `metrics=1`.
- [x] 2.3 Проверить throttling через 10–15 минут (порт-форвард
  `svc/vmselect-metrics 8481:8481`):
  `curl -s 'localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=100 * sum(rate(container_cpu_cfs_throttled_periods_total{namespace="dev-raspisatr",pod="valkey-0",container="metrics"}[5m])) / sum(rate(container_cpu_cfs_periods_total{namespace="dev-raspisatr",pod="valkey-0",container="metrics"}[5m]))'`
  → значение < 25; `ALERTS{alertname="CPUThrottlingHigh",namespace="dev-raspisatr",pod="valkey-0",alertstate="firing"}`
  пуст (алерт потух). Факт зафиксировать в README/задаче. **Выполнено**
  (24.12.2026, 15:42 UTC): 5m-значение ≈ 13.5% (было 90.85%), 1m ≈ 10–25%;
  `ALERTS{...alertstate="firing"}` — пустой список, алерт погас; проверка в
  README `k8s/raspisatr/README.md`.

## 3. Telegram: под и контейнер в уведомлении [US2]

- [x] 3.1 В `k8s/monitoring/kube-prometheus-stack-values.yaml` (`telegram.tmpl`)
  добавить `pod` и `container` в строки FIRING и RESOLVED:
  `[namespace/pod/container]` (отсутствующие части опускаются); обновить
  комментарий. Проверка: `rg -n 'Labels "(pod|container)"'
  k8s/monitoring/kube-prometheus-stack-values.yaml` → 2 строки (pod и
  container в каждой). **Выполнено**: 2 строки × 2 метки (FIRING и RESOLVED).
- [x] 3.2 Проверить рендер шаблона без отправки в чат: JSON-данные алерта
  подать в `amtool template render --template.glob='/etc/alertmanager/config/*.tmpl'
  --template.text='{{ template "telegram.bounded.message" . }}'
  --template.data=/dev/stdin` в поде Alertmanager → строка
  `• CPUThrottlingHigh [dev-raspisatr/valkey-0/metrics] (info): ...`; для данных
  без `pod`/`container` → `• KubeCPUQuotaOvercommit (warning): ...`.
  **Выполнено** (повторно после добавления container, 24.12.2026): рендер
  выдал `• CPUThrottlingHigh [dev-raspisatr/valkey-0/metrics] (info): Processes
  experience elevated CPU throttling.` и `• KubeCPUQuotaOvercommit (warning):
  Cluster has overcommitted CPU resource requests.`
- [x] 3.3 Применить values: `helm upgrade --install monitoring
  prometheus-community/kube-prometheus-stack --version 96.8.1 --namespace
  monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml` (в закрытом
  контуре — `/opt/offline/charts/kube-prometheus-stack-96.8.1.tgz`); проверка:
  `kubectl -n monitoring get secret alertmanager-monitoring-kube-prometheus-alertmanager
  -o jsonpath='{.data.telegram\.tmpl}' | base64 -d | rg -c 'Labels "(pod|container)"'`
  → > 0, обе реплики Alertmanager `Running`, `helm -n monitoring history
  monitoring --max 1` → `deployed`. **Выполнено** (24.12.2026): релизы
  revision 24 и 25 `deployed`, в секрете `telegram.tmpl` 2 строки с
  `pod` и `container` (FIRING/RESOLVED), сгенерированный секрет содержит новый
  шаблон, обе реплики `2/2 Running`; `amtool template render` в поде
  подтвердил новый формат (kubelet обновил смонтированный файл).

## 3a. Хранилище метрик vmstorage: снять CPU-throttling [US3]

- [x] 3a.1 В `k8s/monitoring/victoriametrics.yaml` (`spec.vmstorage.resources`)
  поднять CPU: `requests.cpu: 100m → 200m`, `limits.cpu: 500m → 1500m`
  (memory без изменений). Проверка: `rg -n -A8 "vmstorage:" -A40
  k8s/monitoring/victoriametrics.yaml | rg 'cpu: (200m|1500m)'`.
  **Выполнено**: в `resources` vmstorage `cpu: 200m` / `cpu: 1500m` и
  комментарий о причине.
- [x] 3a.2 Применить: `kubectl apply -f k8s/monitoring/victoriametrics.yaml`;
  проверка: `kubectl -n monitoring get vmcluster metrics -o
  jsonpath='{.spec.vmstorage.resources}'` и поды `vmstorage-metrics-0/1`
  `Running` с `limits.cpu=1500m`. **Выполнено**: VMCluster/ServiceMonitor'ы
  `configured`, оператор пересоздал поды по одному (OnDelete:
  `vmstorage-metrics-0` 16:18:49Z на nuc2, `-1` 16:19:09Z на nuc1), оба
  `Running`/`Ready` с `limits.cpu=1500m`, `requests.cpu=200m`.
- [x] 3a.3 Через 10–15 минут проверить throttling (PromQL как в spec) —
  значения < 25 для каждого пода, `ALERTS{alertname="CPUThrottlingHigh",
  namespace="monitoring",container="vmstorage",alertstate="firing"}` пуст;
  факт зафиксировать в задаче/README. **Выполнено** (24.12.2026, 16:24 UTC):
  throttling `vmstorage-metrics-0` = 0, `vmstorage-metrics-1` = 0 (было 3.3%
  и 23.5–27.2%), `ALERTS` пуст; в Alertmanager остались только `Watchdog` и
  подавленный `InfoInhibitor` (осталась одна квота 16/17.75 = 0.90 < 1.5);
  README `k8s/monitoring/README.md` дополнен.

## 4. Документация и доводка

- [x] 4.1 Обновить `k8s/monitoring/README.md` (формат Telegram-сообщения с
  `[namespace/pod/container]`, проверка рендера `amtool`, CPU-лимит vmstorage
  и проверка throttling) и `k8s/raspisatr/README.md` (ресурсы экспортёра
  Valkey и проверка throttling). **Выполнено**: разделы «Проверка», таблица
  компонентов/файлов и диагностика обновлены.
- [x] 4.2 Проверить `docs/plan.md` (изменений топологии/адресов нет — отметка
  не требуется) и `docs/versions.md` (версии/образы не менялись); зафиксировать
  фактические результаты проверок в задачах. **Выполнено**: топология, адреса
  и пины не менялись; факты — в 2.3, 3.3 и 3a.3.
- [x] 4.3 `openspec validate --all --strict` чистый; коммит в ветке
  `fix/valkey-exporter-throttling-and-alert-pod`. **Выполнено**: `openspec
  validate --all --strict` — passed, 0 failed; коммит в ветке.
- [x] 4.4 Архивировать change (`openspec archive
  fix-valkey-exporter-throttling-and-alert-pod`) после подтверждения
  оператора/мержа PR — обновляет канон `openspec/specs/observability/alerting-resilience/spec.md`.
  **Выполнено**: PR
  [#50](https://github.com/rupreht/homelab-k8s/pull/50) влит в `main`
  (merge commit `908fbd5`, 2026-12-24T16:35:18Z); `openspec archive
  fix-valkey-exporter-throttling-and-alert-pod --yes` перенёс change в
  `openspec/changes/archive/2027-01-01-fix-valkey-exporter-throttling-and-alert-pod`,
  в канон `openspec/specs/observability/alerting-resilience/spec.md` добавлено
  требование «CPU-лимит vmstorage исключает постоянный throttling»;
  `openspec validate --all --strict` — `Totals: 23 passed, 0 failed (23 items)`.
  Требование change про Telegram-шаблон в канон не переносилось — оно исключено
  change'ом `remove-alertmanager-telegram` (шаблон удалён), в канон перенесено
  только требование по `vmstorage`. Откат из design.md (`git revert` +
  `kubectl apply`) отдельной проверкой не проверялся (причина: изменение
  конфигурационное и обратимое, PR уже влит в `main`).

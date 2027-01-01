# Design

## Context

См. `proposal.md`. Факты на 24.12.2026 (живой кластер, VMSelect):

- `CPUThrottlingHigh` (`severity=info`, подавлен `InfoInhibitor`):
  `container="metrics"` в `valkey-0` — 90.85% периодов CFS throttled (замер
  `100 * sum(rate(container_cpu_cfs_throttled_periods_total[5m])) / sum(rate(container_cpu_cfs_periods_total[5m]))`
  → `metrics` ≈ 89–91%, `valkey` ≈ 5%);
- потребление `metrics`: `rate(container_cpu_usage_seconds_total[5m])` ≈ 8m,
  максимум за 2 часа ≈ 9.3m; в `k8s/raspisatr/valkey.yaml` у экспортёра
  `requests.cpu: 20m`, `limits.cpu: 100m`;
- квота `dev-raspisatr`: `limits.cpu` 4200m/16, `requests.cpu` 820m/16 — запас
  есть;
- `CPUThrottlingHigh` по `vmstorage` (`vmstorage-metrics-1`, monitoring):
  ~27.2% периодов CFS throttled (5m, замер 24.12.2026), среднее потребление
  ~190m (пик за 2ч ~272m), `vmstorage-metrics-0` ~3%; в
  `k8s/monitoring/victoriametrics.yaml` у `vmstorage` `requests.cpu: 100m`,
  `limits.cpu: 500m`;
- шаблон Telegram (`k8s/monitoring/kube-prometheus-stack-values.yaml`,
  `telegram.tmpl`) выводит `alertname [namespace] (severity): summary`;
  метки `pod` в строке нет. Штатные правила кладут имя пода в `description`,
  но Telegram шлёт `summary`; метки `cluster` в метриках нет → в `description`
  пустое «on cluster .».

## Goals / Non-Goals

**Goals:**
- Убрать постоянный CPU-throttling экспортёра Valkey в `dev-raspisatr` и
  хранилища метрик `vmstorage` в `monitoring`.
- Показывать в Telegram-уведомлениях имя пода и контейнера.

**Non-Goals:**
- Квоты/overcommit и метка `cluster` (см. «Вне области» proposal).
- Изменение кода `valkey-sidecar` и образа (пины не меняются).

## Decisions

### 1. Ресурсы экспортёра Valkey: requests 50m, limits 1000m

`k8s/raspisatr/valkey.yaml`, `spec.exporterResources`:
`requests.cpu: 20m → 50m`, `limits.cpu: 100m → 1000m` (memory без изменений:
32Mi/64Mi). Обоснование (замеры 24.12.2026): при лимите 100m троттлилось
~90% активных периодов CFS; после подъёма до 300m (30ms/100ms) — всё ещё ~50%
(≈9 активных периодов/мин при среднем потреблении ~2m: скрейп снимает
всплеск ~70ms CPU в короткое окно). Квота 100ms на 100ms период (1000m) не
режет одиночный поток экспортёра; в квоте тенанта `limits.cpu` 4.2/16 — запас
есть, `requests` скромные (50m). Альтернатива «убрать лимит» отклонена:
`restricted`/квоты требуют явных requests/limits.

Применение: `kubectl apply -f k8s/raspisatr/valkey.yaml` (оператор hyperspike
обновит StatefulSet → под `valkey-0` пересоздаётся; PVC `Retain`, данные
сохраняются; для dev-стенда допустимо). Альтернатива — sync ArgoCD-приложения
`raspisatr` после мержа PR.

### 2. Ресурсы vmstorage: requests 200m, limits 1500m

`k8s/monitoring/victoriametrics.yaml`, `spec.vmstorage.resources`:
`requests.cpu: 100m → 200m`, `limits.cpu: 500m → 1500m` (memory без изменений:
256Mi/768Mi). Обоснование: при 500m (50ms/100ms) многопоточные слияния и
скрейпы vmstorage дают 23–27% throttled при среднем ~190m и пике ~272m;
1500m (150ms/100ms) перекрывает многопоточные всплески, при этом place на
nuc1/nuc2 (7.25 CPU, низкая загрузка, квот в monitoring нет) достаточно;
профиль нагрузки — storage-компонент, деградация которого бьёт по метрикам и
алертам (принцип resilience важнее экономии лимита).

Применение: `kubectl apply -f k8s/monitoring/victoriametrics.yaml` (оператор
обновляет StatefulSet vmstorage, поды перекатываются по одному). Откат —
`git revert` + `kubectl apply -f k8s/monitoring/victoriametrics.yaml`.

### 3. Telegram-шаблон: под и контейнер в скобках после namespace

`telegram.tmpl` (обе строки — FIRING и RESOLVED):
`[namespace/pod/container]`, отсутствующие метки опускаются (`[namespace/pod]`,
`[namespace]`, `[pod/container]`, `[pod]`, `[container]`, без скобок, если нет
ни одной). Реализация — вложенные `with index $a.Labels "pod"` и
`index $a.Labels "container"` внутри блока namespace с fallback для алертов без
namespace. Формат сохраняет прежний вид для алертов без пода/контейнера
(например, `KubeCPUQuotaOvercommit`) и не увеличивает длину сообщения
существенно (лимит Telegram 4096 проверяется bounded-шаблоном: до 5+5 строк).

Проверка рендера без отправки в чат:
`amtool template render` в поде Alertmanager с `--template.glob` и JSON-данными
алерта (см. tasks) — ожидаем строку с `[dev-raspisatr/valkey-0/metrics]`.

Применение: `helm upgrade --install monitoring prometheus-community/kube-prometheus-stack --version 96.8.1 --namespace monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml`
(чарт из `/opt/offline/charts/kube-prometheus-stack-96.8.1.tgz` в закрытом
контуре); Alertmanager подхватывает Secret `alertmanager-monitoring-kube-prometheus-alertmanager`
через config-reloader, реплики не перезапускаются.

### 4. Проверка

- Ресурсы: `kubectl -n dev-raspisatr get pod valkey-0 -o jsonpath='{range .spec.containers[*]}{.name}={.resources.limits.cpu}{"\n"}{end}'`
  → `metrics=1`.
- Throttling через 10–15 минут после пересоздания пода: PromQL из Context
  для `container="metrics"` < 25% (порог правила) и `ALERTS{alertname="CPUThrottlingHigh",pod="valkey-0"}` пуст.
- Шаблон: `amtool template render` → `• CPUThrottlingHigh [dev-raspisatr/valkey-0] (info): ...`;
  после `helm upgrade` секрет конфигурации AM содержит `Labels "pod"`.

### 5. Риски и откат

- Пересоздание `valkey-0` в dev — кратковременный разрыв сессий/лимитов входа
  (данные на PVC сохраняются; TopoLVM без репликации — риск существующий).
- Откат: `git revert` + `kubectl apply -f k8s/raspisatr/valkey.yaml` и
  `helm upgrade --install monitoring ... -f k8s/monitoring/kube-prometheus-stack-values.yaml`
  из `main`; под `valkey-0` пересоздастся с прежними 100m, сообщения Telegram
  вернутся к прежнему формату. Остатков в кластере нет (PVC/Secret не
  меняются).

## Проверка принципов проекта

- Закрытый контур: новых образов/чартов нет, используется тот же
  kube-prometheus-stack 96.8.1 и существующий `valkey-sidecar` дайджест.
- Идемпотентность: `kubectl apply` и `helm upgrade --install` безопасны при
  повторе.
- Пины: не меняются.
- Секреты в git: не добавляются.
- Ёмкость: +200m limit у экспортёра в квоте 16 CPU тенанта и на nuc1/nuc2 —
  без влияния на nuc3.

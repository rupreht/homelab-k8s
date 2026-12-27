# Design

## Context

См. `proposal.md`. Факты на 27.12.2026 22:50 UTC (живой кластер):

- `k8s/monitoring/victoriametrics.yaml`: `VMAgent` `scraper` —
  `scrapeInterval: 30s`, 2 реплики; `VMAlert` `ruler` — `evaluationInterval:
  30s`, 2 реплики; `VMCluster` `metrics` — `dedup.minScrapeInterval: 30s` в
  `vmstorage` и `vmselect`; `vmselect` resources `requests.cpu: 100m`,
  `limits.cpu: 500m`, `limits.memory: 512Mi`; `vmalert` `requests.cpu: 50m`,
  `limits.cpu: 500m`; `vmstorage` уже `requests 200m`/`limits 1500m`.
- `k8s/monitoring/kube-prometheus-stack-values.yaml`: Grafana datasource
  `defaultDatasourceScrapeInterval: 30s`; node-exporter sidecar
  `textfile-collector` `requests.cpu: 10m`, `limits.cpu: 100m`,
  `limits.memory: 32Mi`.
- `k8s/monitoring/node-textfile-collector.yaml`: `collect.sh` —
  `INTERVAL="${INTERVAL:-30}"`, цикл `collect(); sleep "$INTERVAL"`.
- Живой `vmselect` (v1.158.0): в логах `unexpected response code 429` от
  `vmselect` для запросов `vmalert-ruler` в 09:00, 14:44, 21:18, 22:05
  27.12.2026 (`-search.maxConcurrentRequests=2`); slow query 5–16 с
  (`-search.logSlowQueryDuration=5s`). Формула VM: `GOMAXPROCS =
  floor(cgroup CPU quota)`, `-search.maxConcurrentRequests` по умолчанию
  `2 * cgroup.AvailableCPUs()` (= `2 * GOMAXPROCS`); при `limits.cpu: 500m`
  получается `GOMAXPROCS=1`, лимит `2`.
- Живой `CPUThrottlingHigh` по `textfile-collector` на всех нодах (с 26.12
  20:18 UTC): 66.1% (`nuc2`), 75% (`nuc1`), 85.6% (`nuc3`); абсолютное
  потребление мало́, но скрипт однопоточный и раз в 30 с даёт всплеск.
- Прецеденты лимитов: `fix-smartctl-exporter-throttling` (200m → 1000m),
  `fix-valkey-exporter-throttling-and-alert-pod` (100m → 1000m у экспортёра
  Valkey, 500m → 1500m у `vmstorage`).

## Goals / Non-Goals

**Goals:**
- Убрать HTTP 429 от `vmselect` при оценке правил `vmalert` и снизить нагрузку
  на чтение/запись метрик в 2 раза по частоте.
- Снять постоянный CPU-throttling сайдкара `textfile-collector` на всех нодах.
- Зафиксировать значения и проверки в README компонента и спеке.

**Non-Goals:**
- Менять интервал heartbeat `Watchdog` и внешний релей доставки уведомлений.
- Добавлять CPU-лимиты компонентам, у которых их нет и которые не троттлятся.
- Менять число реплик, образы, чарты, PVC, сеть и доступы.

## Decisions

### 1. Частота опросов: 30s → 60s для всех периодических опросов мониторинга

Меняются:
- `VMAgent` `scraper.spec.scrapeInterval: 30s → 60s`;
- `VMAlert` `ruler.spec.evaluationInterval: 30s → 60s`;
- `VMCluster` `metrics.spec.vmstorage.extraArgs.dedup.minScrapeInterval: 30s →
  60s` и `vmselect.extraArgs.dedup.minScrapeInterval: 30s → 60s` (окно
  дедупликации должно совпадать с интервалом скрейпа, иначе дубли 2 реплик
  VMAgent не схлопываются);
- `kube-prometheus-stack-values.yaml`: Grafana datasource
  `defaultDatasourceScrapeInterval: 30s → 60s`;
- `node-textfile-collector.yaml`: `INTERVAL="${INTERVAL:-60}"` (скрипт
  обновляет `node_extra.prom` раз в 60 с, совпадает со скрейпом
  node-exporter).

Глобальный `scrapeInterval` VMAgent меняется на 60s; ServiceMonitor'ы с
явно заданным `interval` (argocd/raspisatr-api/cilium/hubble/otel/smartctl —
30s, kubelet cAdvisor — 10s) сохраняют свои значения (вне области).

Обоснование: частота запросов `vmalert` к `vmselect` и объём скрейпа/записи
в `vmstorage` уменьшаются вдвое; число реплик сохраняется (требование
`observability/alerting-resilience`), поэтому снижаем частоту. Задержка
обнаружения алертов растёт не более чем на ~30 с (оценка 60 с + `for` +
`group_wait 30s`), для порогов `for: 1m..15m` это допустимо.

Альтернативы:
- «Отключить одну реплику VMAgent/VMAlert» — нарушает отказоустойчивость
  (потеря ноды), отклонено.
- «Оставить 30s, поднять только CPU» — вдвое больший поток запросов/серий
  сохраняется, нагрузка на `vmselect`/`vmstorage` не снижается; отклонено.

### 2. `vmselect`: CPU 100m/500m → 200m/2000m (2 CPU)

`k8s/monitoring/victoriametrics.yaml`, `spec.vmselect.resources`:
`requests.cpu: 100m → 200m`, `limits.cpu: 500m → 2000m`; memory без
изменений (`requests 128Mi` / `limits 512Mi`).

Обоснование: при квоте 500m `cgroup.AvailableCPUs()` (floor от quota) = 1,
`GOMAXPROCS=1`, дефолтный `-search.maxConcurrentRequests = 2` — отсюда 429.
При 2000m квота = 2 CPU, `GOMAXPROCS=2`, дефолтный лимит становится 4
(вдвое больше на реплику), плюс частота оценки правил снижена вдвое —
суммарный запас ~4×. Среднее потребление CPU `vmselect` ~70m, пики на
тяжёлых запросах; 2 CPU на `nuc1`/`nuc2` (8 CPU) допустимы. Явный
`-search.maxConcurrentRequests` не задаём: дефолт растёт автоматически с
CPU-квотой, а завышение сверх 4 при памяти 512Mi повышает риск OOM.

Альтернативы:
- «1500m» — `floor(1.5)=1`, `GOMAXPROCS`/`maxConcurrentRequests` остаются
  прежними (2), 429 могут сохраниться; отклонено.
- «Явный `-search.maxConcurrentRequests: 8` при 1500m» — больше памяти на
  конкурентные запросы при лимите 512Mi; отклонено.
- «Увеличить память vmselect» — не требуется данным change; наблюдение после
  применения покажет, нужен ли отдельный change.

### 3. `vmalert`: CPU 50m/500m → 100m/1000m

`k8s/monitoring/victoriametrics.yaml`, `spec.resources` у `VMAlert ruler`:
`requests.cpu: 50m → 100m`, `limits.cpu: 500m → 1000m`; memory без изменений.

Обоснование: при `evaluationInterval: 60s` обе реплики одновременно
оценивают все группы правил; всплеск CPU на реплику становится заметнее.
Лимит 1000m даёт запас на всплеск, requests 100m отражает среднее.

### 4. `textfile-collector`: CPU 100m → 1000m и цикл 60 с

`k8s/monitoring/kube-prometheus-stack-values.yaml`,
`prometheus-node-exporter.sidecars[textfile-collector].resources`:
`limits.cpu: 100m → 1000m`; requests `10m`/`16Mi` и memory `32Mi` без
изменений. Плюс `INTERVAL` 30 → 60 с в
`k8s/monitoring/node-textfile-collector.yaml`.

Обоснование: busybox `sh`+`awk` однопоточный, при квоте 100m (10 мс/100 мс)
всплеск скрипта растягивается и почти все активные периоды CFS попадают в
throttled (66–86%); при 1000m (100 мс/100 мс) всплеск укладывается в квоту,
как у `smartctl-exporter` и экспортёра Valkey. Уменьшение частоты до 60 с
дополнительно снижает среднюю нагрузку и совпадает с новым скрейпом.

### 5. Применение и откат

Порядок применения:
1. `kubectl apply -f k8s/monitoring/node-textfile-collector.yaml` (новый
   ConfigMap; запущенный sidecar подхватит его после переката из шага 3).
2. `kubectl apply -f k8s/monitoring/victoriametrics.yaml` — оператор
   перекатит `vmselect`/`vmalert` (StatefulSet `OnDelete`/rolling
   `maxUnavailable: 1`, по одному поду), `vmagent` перечитает конфиг
   (scrapeInterval в конфиге, без обязательного переката).
3. `helm upgrade --install monitoring
   prometheus-community/kube-prometheus-stack --version 96.8.1 -n monitoring
   -f k8s/monitoring/kube-prometheus-stack-values.yaml` — datasource Grafana
   и ресурсы sidecar `textfile-collector` (перекат DaemonSet node-exporter,
   подхватывает новый `collect.sh`).
4. Проверки из `tasks.md` и спеки.

Откат: `git revert` коммита change + повторить шаги 1–3 с предыдущими
значениями манифестов/values (вернуть 30s и лимиты 500m/100m). Остаётся:
история метрик с разрешением 30 с в `vmstorage` (до retention 15d), новые
поды мониторинга; PVC/Secret/DNS не создаются и не меняются.

### 6. Целевая среда, пины и поставка (закрытый контур)

Кластер homelab (3× NUC, kubeadm v1.36.8, namespace `monitoring`). Новых
образов, чартов и версий нет: меняются только поля CR/values/ConfigMap;
пины VictoriaMetrics v1.158.0, kube-prometheus-stack 96.8.1, busybox 1.38.0
сохраняются (источник — `docs/versions.md`). Закрытый контур не затрагивается.

### 7. Сетевые требования

Не меняются: сервисы, порты (`8480`/`8481`/`8429`/`8080`/`9093`), DNS-имена,
LB-IP `192.168.88.212`, Gateway/HTTPRoute, секреты доставки алертов.

## Риски

- **Кворум etcd 2/3**: меняются только поды `monitoring` на `nuc1`/`nuc2`;
  control-plane и etcd не затрагиваются, одновременно две ноды не выводятся.
- **TopoLVM без репликации**: PVC не меняются; `vmstorage` не перекатывается
  (только `vmselect`/`vmalert`/node-exporter/vmagent-конфиг). Риск отсутствует.
- **Ёмкость nuc3** (4 CPU / ~3.9 GiB): лимиты поднимаются у `vmselect` и
  `vmalert`, которые закреплены на `nuc1`/`nuc2` (`nodeAffinity`), а
  `textfile-collector` — sidecar к node-exporter на каждой ноде: лимит 1000m —
  потолок кратковременного однопоточного всплеска раз в 60 с (среднее
  потребление единицы m), requests не меняются (10m). Существенного роста
  потребления на `nuc3` нет.
- **Потеря детализации метрик**: разрешение 60 с вместо 30 с; для алертов с
  `for` ≥ 1m и дашбордов приемлемо, при необходимости точечно вернуть 30 с
  для отдельных scrape-целей нельзя без общего изменения (отдельный change).
- **Рост задержки алертов** на ~30 с: `for`-пороги и `group_wait` не меняются;
  критичные алерты (`for: 0m/1m`) обнаружатся в пределах ~2–3 мин.

## Проверка принципов проекта

| Гейт (.clinerules/SDD.md) | Статус | Пояснение |
| --- | --- | --- |
| Закрытый контур | ✅ | новых образов/чартов нет; пины не меняются |
| Идемпотентность | ✅ | `kubectl apply` и `helm upgrade --install` безопасны при повторе |
| Пины версий | ✅ | версии не меняются (источник — `docs/versions.md`) |
| Секретов в git нет | ✅ | секреты не добавляются |
| Критерий успеха — команда | ✅ | проверки в `tasks.md`: `429` = 0, throttling < 25, `ALERTS` пуст |
| Порядок/откат | ✅ | раздел «Применение и откат» выше |
| Кворум etcd / TopoLVM / ёмкость | ✅ | риски описаны, control-plane/PVC не затрагиваются |

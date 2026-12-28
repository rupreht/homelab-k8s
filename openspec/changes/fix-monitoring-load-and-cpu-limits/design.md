# Design

## Context

См. `proposal.md`. Факты на 27.12.2026 23:20 UTC (живой кластер):

- `k8s/monitoring/victoriametrics.yaml` (итог change): `VMCluster` `metrics`
  — `vmselect` resources `requests.cpu: 200m`, `limits.cpu: 2000m`;
  `VMAlert` `ruler` — `requests.cpu: 100m`, `limits.cpu: 1000m`;
  интервалы `VMAgent.scrapeInterval: 30s`, `VMAlert.evaluationInterval: 30s`,
  `dedup.minScrapeInterval: 30s` у `vmstorage`/`vmselect` — как в `main`;
- `k8s/monitoring/kube-prometheus-stack-values.yaml`: sidecar
  `textfile-collector` `limits.cpu: 1000m` (`requests 10m`), Grafana
  `defaultDatasourceScrapeInterval: 30s` — как в `main`;
- живой `vmselect` (v1.158.0) до change: `limits.cpu: 500m` →
  `cgroup.AvailableCPUs()` (floor от quota) = 1 → `GOMAXPROCS=1` →
  дефолтный `-search.maxConcurrentRequests = 2 * AvailableCPUs() = 2`.
  В логах `429` от `vmselect` для `vmalert`: 26.12 ~2548, 27.12 09:00 ~190,
  14:44 ~1040 на реплику, 21:18, 22:05; slow query 5–16 с.
- живой `CPUThrottlingHigh` по `textfile-collector` (цикл 30 с): 66.1%
  (`nuc2`), 75% (`nuc1`), 85.6% (`nuc3`).
- Эксперимент: 27.12.2026 22:52 UTC применили 60 с интервалы и CPU-лимиты;
  по решению оператора 27.12.2026 23:16 UTC интервалы возвращены на 30 с,
  CPU-лимиты сохранены. После возврата: `vmselect` — `requests 200m`/
  `limits 2000m`, `process_cpu_cores_available=2`,
  `vm_concurrent_select_capacity=4`; `vmalert` — `100m/1000m`
  (группы `interval=30s`); `textfile-collector` — `limits.cpu: 1`;
  ошибок `429`/`maxConcurrentRequests` в логах после переката нет;
  throttling `textfile-collector` по новым подам — 0%.
- Прецеденты лимитов: `fix-smartctl-exporter-throttling` (200m → 1000m),
  `fix-valkey-exporter-throttling-and-alert-pod` (100m → 1000m у экспортёра
  Valkey, 500m → 1500m у `vmstorage`).

## Goals / Non-Goals

**Goals:**
- Убрать HTTP 429 от `vmselect` при оценке правил `vmalert` с сохранением
  штатных интервалов 30 с за счёт CPU-квоты и конкурентности `vmselect`.
- Снять постоянный CPU-throttling сайдкара `textfile-collector` на всех нодах.
- Зафиксировать значения и проверки в README компонента и спеке.

**Non-Goals:**
- Менять интервалы сбора/оценки/дедупликации/Grafana/скрипта (остаются 30 с).
- Менять heartbeat `Watchdog` и внешний релей доставки уведомлений.
- Добавлять CPU-лимиты компонентам, у которых их нет и которые не троттлятся.
- Менять число реплик, образы, чарты, PVC, сеть и доступы.

## Decisions

### 1. Интервалы остаются 30 секунд

`VMAgent.scrapeInterval`, `VMAlert.evaluationInterval`,
`dedup.minScrapeInterval` (`vmstorage`/`vmselect`), Grafana
`defaultDatasourceScrapeInterval` и `INTERVAL` скрипта
`node-textfile-collector` — `30s` (состояние `main`). Снижение до 60 с было
опробовано 27.12.2026 и откатано по решению оператора: сохраняем детализацию
метрик и скорость обнаружения алертов, а нагрузку компенсируем CPU-лимитами
(решения 2–4).

Альтернатива «оставить 60 с» — отклонена оператором после проверки; при
необходимости вернуться к ней можно отдельным change.

### 2. `vmselect`: CPU 100m/500m → 200m/2000m (2 CPU)

`k8s/monitoring/victoriametrics.yaml`, `spec.vmselect.resources`:
`requests.cpu: 100m → 200m`, `limits.cpu: 500m → 2000m`; memory без
изменений (`requests 128Mi` / `limits 512Mi`).

Обоснование: при квоте 500m `cgroup.AvailableCPUs()` = 1, `GOMAXPROCS=1`,
дефолтный `-search.maxConcurrentRequests = 2` — отсюда 429 на всплесках
правил. При 2000m квота = 2 CPU, `GOMAXPROCS=2`, дефолтный лимит становится
4 — вдвое больше одновременно обрабатываемых запросов на каждую реплику
`vmselect`. Среднее потребление CPU `vmselect` ~70m, пики на тяжёлых
запросах; 2 CPU на `nuc1`/`nuc2` (8 CPU) допустимы. Явный
`-search.maxConcurrentRequests` не задаём: дефолт растёт автоматически с
CPU-квотой, а завышение сверх 4 при памяти 512Mi повышает риск OOM.

Альтернативы:
- «1500m» — `floor(1.5)=1`, `GOMAXPROCS`/`maxConcurrentRequests` остаются
  прежними (2), 429 могут сохраниться; отклонено.
- «Явный `-search.maxConcurrentRequests: 8` при 1500m» — больше памяти на
  конкурентные запросы при лимите 512Mi; отклонено (наблюдаем с 4).
- «Снизить частоту оценки до 60 с» — отклонено оператором (см. решение 1).
- «Увеличить память vmselect» — не требуется данным change; наблюдение
  покажет, нужен ли отдельный change.

### 3. `vmalert`: CPU 50m/500m → 100m/1000m

`k8s/monitoring/victoriametrics.yaml`, `spec.resources` у `VMAlert ruler`:
`requests.cpu: 50m → 100m`, `limits.cpu: 500m → 1000m`; memory без изменений
(`requests 128Mi`/`limits 256Mi`).

Обоснование: при `evaluationInterval: 30s` обе реплики одновременно
оценивают все группы правил; всплеск CPU на реплику заметнее. Лимит 1000m
даёт запас на всплеск, requests 100m отражает среднее.

### 4. `textfile-collector`: CPU 100m → 1000m (цикл 30 с сохраняется)

`k8s/monitoring/kube-prometheus-stack-values.yaml`,
`prometheus-node-exporter.sidecars[textfile-collector].resources`:
`limits.cpu: 100m → 1000m`; requests `10m`/`16Mi`, memory `32Mi` без
изменений. `INTERVAL` остаётся 30 с.

Обоснование: busybox `sh`+`awk` однопоточный, при квоте 100m (10 мс/100 мс)
всплеск скрипта раз в 30 с растягивается и почти все активные периоды CFS
попадают в throttled (66–86%); при 1000m (100 мс/100 мс) всплеск
укладывается в квоту, как у `smartctl-exporter` и экспортёра Valkey.

### 5. Применение и откат

Порядок применения итогового состояния:
1. `kubectl apply -f k8s/monitoring/victoriametrics.yaml` — оператор
   перекатит `vmselect`/`vmalert` (StatefulSet `OnDelete`/rolling
   `maxUnavailable: 1`, по одному поду).
2. `helm upgrade --install monitoring
   prometheus-community/kube-prometheus-stack --version 96.8.1 -n monitoring
   -f k8s/monitoring/kube-prometheus-stack-values.yaml` — ресурсы sidecar
   `textfile-collector` (перекат DaemonSet node-exporter).
3. Проверки из `tasks.md` и спеки.

Откат: `git revert` коммита change + повторить шаги 1–2 с предыдущими
значениями (вернуть `vmselect` 100m/500m, `vmalert` 50m/500m,
`textfile-collector` 100m). Остаётся: новые поды мониторинга; PVC/Secret/DNS
не создаются и не меняются.

### 6. Целевая среда, пины и поставка (закрытый контур)

Кластер homelab (3× NUC, kubeadm v1.36.8, namespace `monitoring`). Новых
образов, чартов и версий нет: меняются только поля `resources` CR/values;
пины VictoriaMetrics v1.158.0, kube-prometheus-stack 96.8.1, busybox 1.38.0
сохраняются (источник — `docs/versions.md`). Закрытый контур не затрагивается.

### 7. Сетевые требования

Не меняются: сервисы, порты (`8480`/`8481`/`8429`/`8080`/`9093`), DNS-имена,
LB-IP `192.168.88.212`, Gateway/HTTPRoute, секреты доставки алертов.

## Риски

- **Кворум etcd 2/3**: меняются только поды `monitoring` на `nuc1`/`nuc2`;
  control-plane и etcd не затрагиваются, одновременно две ноды не выводятся.
- **TopoLVM без репликации**: PVC не меняются; `vmstorage` не перекатывается
  (меняются только `resources` `vmselect`/`vmalert` и sidecar node-exporter).
  Риск отсутствует.
- **Ёмкость nuc3** (4 CPU / ~3.9 GiB): лимиты поднимаются у `vmselect` и
  `vmalert`, которые закреплены на `nuc1`/`nuc2` (`nodeAffinity`), а
  `textfile-collector` — sidecar к node-exporter на каждой ноде: лимит 1000m —
  потолок кратковременного однопоточного всплеска раз в 30 с (среднее
  потребление единицы m), requests не меняются (10m). Существенного роста
  потребления на `nuc3` нет.
- **`429` могут вернуться**: при 30 с интервалах и 4 конкурентных запросах на
  `vmselect` возможны всплески, если несколько тяжёлых правил совпадут по
  времени. Наблюдение: `kubectl -n monitoring logs -l
  app.kubernetes.io/name=vmalert --since=15m | rg -c 'unexpected response code
  429'`; при возврате — отдельное решение (явный `-search.maxConcurrentRequests`
  или память `vmselect`).
- **Перекат подов**: `vmselect`/`vmalert`/node-exporter перекатываются по
  одному; на время переката одной реплики запросы идут на вторую, метрики
  `textfile-collector` ноды недоступны ~10–20 с (алерт `WifiMetricsAbsent` —
  `for: 15m`, не срабатывает).

## Проверка принципов проекта

| Гейт (.clinerules/SDD.md) | Статус | Пояснение |
| --- | --- | --- |
| Закрытый контур | ✅ | новых образов/чартов нет; пины не меняются |
| Идемпотентность | ✅ | `kubectl apply` и `helm upgrade --install` безопасны при повторе |
| Пины версий | ✅ | версии не меняются (источник — `docs/versions.md`) |
| Секретов в git нет | ✅ | секреты не добавляются |
| Критерий успеха — команда | ✅ | проверки в `tasks.md`: `429` = 0, `vm_concurrent_select_capacity=4`, throttling < 25 |
| Порядок/откат | ✅ | раздел «Применение и откат» выше |
| Кворум etcd / TopoLVM / ёмкость | ✅ | риски описаны, control-plane/PVC не затрагиваются |

# Tasks

## 1. Диагностика и фиксация

- [x] 1.1 Зафиксировать рассинхрон реплик: сравнить `/api/v2/alerts` и
  `alertmanager_alerts{state="active"}` на
  `alertmanager-monitoring-kube-prometheus-alertmanager-0` и `-1` через
  `kubectl -n monitoring port-forward pod/<pod> 9093:9093`; ожидаемо: pod-0 —
  N active, pod-1 — 0 (трассировка: proposal Why).
  **Выполнено**: pod-0 — 12 активных алертов (`alertmanager_alerts_received_total
  {status="firing"}` = 58444), pod-1 — 0 (received = 0); gossip-кластер при
  этом `ready`, 2 peer'а, silences и nflog синхронизированы.
- [x] 1.2 Зафиксировать причину: `kubectl -n monitoring get vmalert ruler -o
  jsonpath='{.spec.notifiers[*].url}'` → один ClusterIP URL
  `http://monitoring-kube-prometheus-alertmanager.monitoring.svc:9093`;
  `kubectl -n monitoring get pod -l app.kubernetes.io/name=vmalert -o
  jsonpath='{.items[*].spec.containers[0].args}'` → один
  `-notifier.url=...`; в gossip-статусе обеих реплик 2 peer'а, cluster
  ready/settled (трассировка: design D1).
  **Выполнено**: `spec.notifiers` — один ClusterIP URL; поды vmalert с одним
  `-notifier.url=...`; кластер Alertmanager — `ready`, 2 peer'а.

## 2. Конфигурация VMAlert

- [x] 2.1 В `k8s/monitoring/victoriametrics.yaml` заменить `VMAlert
  ruler.spec.notifiers` на два per-pod URL (см. design D1) с комментарием,
  почему не ClusterIP; проверить `bash -n`/yaml-валидность (например,
  `kubectl apply --dry-run=server -f k8s/monitoring/victoriametrics.yaml`)
  (трассировка: D1).
  **Выполнено**: `notifiers` — `http://alertmanager-monitoring-kube-prometheus-alertmanager-{0,1}.alertmanager-operated:9093`
  (короткие имена `<под>.<svc>`, резолвятся из ns `monitoring`, как у
  operator'а); `--dry-run=server` → `vmalert ... configured`; дополнительно
  добавлено `rollingUpdate.maxUnavailable: 1` (design D3 — иначе дедлок выката
  при hard anti-affinity + `maxSurge: 25%`/`maxUnavailable: 25%`→0).
- [x] 2.2 Применить манифест: `kubectl apply -f
  k8s/monitoring/victoriametrics.yaml`; дождаться перевыката подов vmalert;
  проверить: `kubectl -n monitoring get pod -l app.kubernetes.io/name=vmalert -o
  jsonpath='{.items[*].spec.containers[0].args}' | tr ' ' '\n' | rg -- '-notifier.url='`
  → 2 URL на под, оба per-pod, ClusterIP отсутствует; `VMAlert` status
  `Synced`/`Reconciled` (трассировка: D1).
  **Выполнено**: первый `apply` завис на Pending из-за дедлока anti-affinity +
  RollingUpdate; после добавления `rollingUpdate.maxUnavailable: 1` поды
  перевыкатились (`deployment "vmalert-ruler" successfully rolled out` ×2
  Running 2/2 на nuc1/nuc2); args:
  `-notifier.url=http://...-0.alertmanager-operated:9093,http://...-1.alertmanager-operated:9093`.
- [x] 2.3 Проверить устранение рассинхрона: через port-forward обеих реплик
  `/api/v2/alerts` и `alertmanager_alerts{state="active"}` совпадают (одинаковый
  набор alertname/namespace), `alertmanager_alerts_received_total` растёт у
  обеих реплик (трассировка: спека «Реплики Alertmanager видят одинаковый набор
  алертов», «VMAlert перечисляет все реплики Alertmanager в notifier'ах»).
  **Выполнено**: `/api/v2/alerts` на обеих репликах — одинаковый набор из 14
  алертов (`diff` пуст); `alertmanager_alerts_received_total` растёт у обеих
  (pod-1: 0 → 122+); `alertmanager_notifications_total{integration="telegram"}`
  растёт только у pod-0 (nflog gossip).
- [x] 2.4 Проверить доставку и однократность: применить тестовое правило
  `ObservabilitySmokeTestAlert` (`expr: vector(1)`), убедиться, что алерт есть в
  `/api/v2/alerts` обеих реплик; в Telegram пришло одно сообщение; суммарный
  прирост `alertmanager_notifications_total{integration="telegram"}` по репликам
  = 1, `failed_total` отсутствует; удалить тестовое правило (трассировка: спека
  «Тестовый алерт виден на обеих репликах и доставлен однократно»).
  **Выполнено**: алерт `ObservabilitySmokeTestAlert` — `active` на обеих
  репликах; счётчик telegram: pod-0 61 → 62, pod-1 0 (суммарный прирост 1);
  `failed_total` всех reason'ов 0; правило удалено, алерт авто-резолвится
  (`endsAt` = старт + `resolve_timeout` 5m).

## 3. Документация и доводка

- [x] 3.1 Обновить `k8s/monitoring/README.md`: в «Схеме» и таблице «Файлы»
  отразить, что VMAlert отправляет алерты в обе реплики Alertmanager по per-pod
  DNS-именам (не ClusterIP) и почему; добавить команду проверки синхронности
  реплик в «Проверку» (трассировка: DoD).
  **Выполнено**: «Схема» (строка notifiers), «Проверка» (блок «Синхронность
  реплик Alertmanager»), «Полезные параметры» (`VMAlert ruler` — `notifiers`,
  `rollingUpdate.maxUnavailable: 1`), «Диагностика» (строка про рассинхрон
  `/api/v2/alerts` у реплик).
- [x] 3.2 Обновить `docs/versions.md`: запись о проверке (дата, команды, факт
  «до/после», новых пинов нет) (трассировка: DoD).
  **Выполнено**: раздел «2026-12-20 — Синхронность алертов между репликами
  Alertmanager (`alertmanager-ha-alerts-sync`)», шапка обновлена.
- [x] 3.3 Идемпотентность: повторный `kubectl apply -f
  k8s/monitoring/victoriametrics.yaml` → `unchanged` (трассировка: DoD).
  **Выполнено**: повторный `kubectl apply` → ни одного `configured/created`.
- [x] 3.4 `openspec validate alertmanager-ha-alerts-sync --strict` → valid;
  архивация change — после ревью PR.
  **Выполнено**: `openspec validate alertmanager-ha-alerts-sync --strict` →
  «Change 'alertmanager-ha-alerts-sync' is valid»; реализация смержена в `main`
  (PR #21, `d3eff0e`); change заархивирован 21.12.2026
  (`openspec/changes/archive/2026-12-21-alertmanager-ha-alerts-sync/`).

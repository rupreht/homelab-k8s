# Tasks

## 1. Планирование

- [x] 1.1 Создать артефакты change (`proposal.md`, `design.md`,
  `specs/observability/centralized-telemetry/spec.md`, `tasks.md`); проверка:
  `openspec validate fix-grafana-rollout-strategy --strict` → valid.
  **Выполнено**: `Change 'fix-grafana-rollout-strategy' is valid`.

## 2. Стратегия Recreate в Grafana CR [US1]

- [x] 2.1 В `k8s/monitoring/grafana.yaml` в `spec.deployment.spec` добавить
  `strategy.type: Recreate` и комментарий о причине (single-writer SQLite и
  bleve-индекс на PVC `grafana-pvc`). Проверка:
  `rg -n -A3 'strategy:' k8s/monitoring/grafana.yaml` → `type: Recreate`.
  **Выполнено**: в CR добавлено `strategy: {type: Recreate}` + комментарий в
  шапке файла.
- [x] 2.2 Применить CR: `kubectl apply -f k8s/monitoring/grafana.yaml`;
  проверка: `kubectl -n monitoring get grafana grafana -o jsonpath='{.spec.deployment.spec.strategy.type}'`
  → `Recreate`. **Выполнено**: `grafana.grafana.integreatly.org/grafana
  configured`, вывод `Recreate`. Замечание: Argo CD Application `grafana` при
  синке из `main` без изменения откатывает поле `strategy` (оператор затем
  проставляет дефолт `RollingUpdate`) — поэтому правка должна попасть в `main`
  через PR и синк (`argocd app sync grafana`), иначе живой CR дрейфует.
- [x] 2.3 Убедиться, что оператор перенёс стратегию в Deployment:
  `kubectl -n monitoring get deploy grafana-deployment -o jsonpath='{.spec.strategy.type}'`
  → `Recreate` (если rollout завис — удалить под нового RS и повторить
  проверку). **Выполнено**: вывод `Recreate`; оператор обновляет Deployment
  с этой стратегией (поле `deployment.spec` переносится из CR; при отсутствии
  в CR оператор сам проставляет дефолт `RollingUpdate` в CR, при явном
  `Recreate` — сохраняет).

## 3. Завершение зависшего выката [US1]

- [x] 3.1 Дождаться завершения rollout:
  `kubectl -n monitoring rollout status deploy/grafana-deployment --timeout=120s`
  → `deployment "grafana-deployment" successfully rolled out`. **Выполнено**:
  зависший под `grafana-deployment-b47f599b8-…` (CrashLoopBackOff,
  `index is locked by another process`) удалён, после применения `Recreate`
  старый RS масштабирован в 0, поднят один под; `rollout status` →
  `successfully rolled out`.
- [x] 3.2 Проверить один под и готовность:
  `kubectl -n monitoring get pods -l app=grafana -o wide` → одна строка
  `Running`, `1/1`, без `CrashLoopBackOff`;
  `kubectl -n monitoring get deploy grafana-deployment -o jsonpath='{.status.replicas}{" "}{.status.readyReplicas}{" "}{.status.unavailableReplicas}'`
  → `1 1` и пусто/`0`. **Выполнено**: один под
  `grafana-deployment-79c5479dcc-4z26q` `1/1 Running`, `status.replicas=1`,
  `readyReplicas=1`, `updatedReplicas=1`, других подов `app=grafana` нет.
- [x] 3.3 Проверить Grafana: `kubectl -n monitoring get grafana grafana -o jsonpath='{.status.conditions[?(@.type=="GrafanaReady")].status}'`
  → `True`; health по LAN:
  `curl -sk --resolve grafana.homelab.lan:443:192.168.88.212 https://grafana.homelab.lan/api/health`
  → `200`, `"database": "ok"`. Факт зафиксировать в задаче. **Выполнено**:
  оператор v5.26 не выставляет `status.conditions` (`GrafanaReady`) — статус
  стадий `status.stage=complete`, `status.stageStatus=success`; health по LAN
  → `{"database": "ok", "version": "13.4.0", ...}`, `/login` → `200`.

## 4. Доводка

- [x] 4.1 Обновить `k8s/monitoring/README.md` (строка `grafana.yaml`: стратегия
  `Recreate` и причина) и `docs/plan.md` (раздел Grafana под оператором);
  проверка: `rg -n 'Recreate' k8s/monitoring/README.md docs/plan.md` → есть
  совпадения в обоих файлах. **Выполнено**: оба файла упоминают `Recreate` и
  причину (single-writer SQLite/bleve на PVC).
- [x] 4.2 Проверить идемпотентность повторным
  `kubectl apply -f k8s/monitoring/grafana.yaml` → `unchanged`/`configured`
  без перезапуска пода (`kubectl -n monitoring get pods -l app=grafana` — тот
  же под, AGE не сброшен). **Выполнено**: повторный apply —
  `grafana.grafana.integreatly.org/grafana unchanged` (после синка из main с
  тем же CR), под `grafana-deployment-79c5479dcc-4z26q` тот же, AGE растёт.
- [x] 4.3 Обновить спеку и заархивировать change:
  `openspec validate fix-grafana-rollout-strategy --strict` и
  `openspec validate --all --strict` → valid; `openspec archive fix-grafana-rollout-strategy`
  → спека `observability/centralized-telemetry` обновлена, change в `archive/`.

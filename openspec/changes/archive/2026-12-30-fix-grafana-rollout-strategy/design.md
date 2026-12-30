# Design

## Context

См. `proposal.md`. Факты на 30.12.2026 (живой кластер):

- `Grafana` CR `monitoring/grafana` (`k8s/monitoring/grafana.yaml`) задаёт
  образ `docker.io/grafana/grafana:13.4.0-distroless` по дайджесту, PVC
  `grafana-pvc` (1Gi, `topolvm-thin-retain`, `ReadWriteOnce`, том
  `grafana-data` → `/var/lib/grafana`), `nodeSelector` `nuc2`,
  `securityContext` 472:472; `spec.deployment.spec.strategy` не задан;
- оператор Grafana Operator v5.26.0 создаёт `grafana-deployment` со стратегией
  по умолчанию `RollingUpdate` (`maxSurge: 25%`, `maxUnavailable: 25%`);
- в Deployment `replicas: 1`, но `status.replicas: 2`: старый RS
  `grafana-deployment-79c5479dcc` (1 готовый под) и новый RS
  `grafana-deployment-b47f599b8` (1 под в `CrashLoopBackOff`,
  `ProgressDeadlineExceeded`); разница шаблонов — только env-переменная
  `GF_INSTALL_PLUGINS` → `GF_PLUGINS_PREINSTALL_SYNC` (ревизия 4, поведение
  оператора v5.26 для Grafana 13);
- лог нового пода: `level=error msg="index is locked by another process"
  indexDir=/var/lib/grafana/unified-search/bleve/default/dashboards.dashboard.grafana.app/...`;
- CRD `grafanas.grafana.integreatly.org/v1beta1` содержит
  `spec.deployment.spec.strategy` (`type`, `rollingUpdate.maxSurge`,
  `rollingUpdate.maxUnavailable`) — правка валидна без изменения CRD.

## Goals / Non-Goals

**Goals:**
- При любом обновлении шаблона пода Grafana старый под останавливается до
  старта нового: один писатель на PVC.
- Завершить текущий зависший rollout на живом кластере.

**Non-Goals:**
- Внешняя БД для Grafana и HA (несколько реплик) — см. «Вне области» proposal.
- Изменение доставки дашбордов и datasource'ов (уже декларативна через CR).

## Decisions

### 1. `strategy.type: Recreate` в `Grafana` CR

В `k8s/monitoring/grafana.yaml`, секция `spec.deployment.spec`:

```yaml
  deployment:
    spec:
      strategy:
        type: Recreate
```

`deployment.spec` в CR — обычный `apps/v1` `DeploymentSpec`, оператор
переносит `strategy` в создаваемый Deployment (стратегический merge). Альтернативы:

- `RollingUpdate` с `maxSurge: 0`, `maxUnavailable: 1` — эквивалентно
  `Recreate` по числу одновременных подов, но менее явно выражает причину;
- `replicas: 2` + внешний Postgres — HA, выходит за рамки исправления и требует
  нового CNPG-кластера (вне области);
- ручной патч Deployment — перетирается оператором, не воспроизводимо.

`Recreate` даёт короткую (десятки секунд) недоступность UI при обновлении
шаблона пода; для homelab с одним пользователем-оператором это приемлемо,
алерты и метрики идут через vmalert/Alertmanager/VMCluster и от Grafana не
зависят. Сессии и настройки лежат в SQLite на сохраняемом PVC, после рестарта
вход не теряется.

### 2. Устранение текущего зависшего выката

После применения CR оператор обновит `grafana-deployment.spec.strategy` на
`Recreate`; контроллер Deployment при реконсиляции с политикой `Recreate`
сначала масштабирует старые ReplicaSet в 0 (освобождает блокировку индекса),
затем оставляет один под нового RS. Если контроллер не переигрывает уже
начатый rollout, удалить зависший под
`kubectl -n monitoring delete pod -l pod-template-hash=<hash нового RS>` и
дождаться `kubectl -n monitoring rollout status deploy/grafana-deployment`.
Данные Grafana (`/var/lib/grafana`) на PVC между подами сохраняются.

## Целевая среда

Кластер homelab: 3× Intel NUC (Debian 13.8, kubeadm v1.36.8), namespace
`monitoring`, нода `nuc2` (PVC `grafana-pvc`), Grafana Operator 5.26.0,
Grafana 13.4.0-distroless (пин в `docs/versions.md`, дайджест в
`images/common/images.list`).

## Пины и поставка (закрытый контур)

Новых версий, образов и чартов нет: меняется только поле `strategy` в
существующем `Grafana` CR. Закрытый контур не затрагивается.

## Сетевые требования

Не меняются: LAN `https://grafana.homelab.lan` и публичный
`https://grafana.homelab.rupreht.ru` через Cilium Gateway →
`grafana-service:3000` (маршруты `monitoring-gateway.yaml`,
`grafana-external-route.yaml`). Во время пересоздания пода Service без готовых
endpoints — короткий 503, затем 200.

## Порядок применения и откат

Применение (идемпотентно):

1. `kubectl apply -f k8s/monitoring/grafana.yaml` (или sync Argo CD-приложения
   `grafana` после мержа PR — `argocd app sync grafana`, без `--prune`).
2. Дождаться `kubectl -n monitoring rollout status deploy/grafana-deployment --timeout=120s`.
3. Проверить: один под `Running`, `strategy.type=Recreate`, `GrafanaReady=True`,
   `https://grafana.homelab.lan/api/health` → `200`/`database: ok`.

Откат: убрать `spec.deployment.spec.strategy` из `k8s/monitoring/grafana.yaml`
и применить CR (вернётся дефолтная `RollingUpdate`); либо
`kubectl -n monitoring rollout undo deploy/grafana-deployment` (оператор
вернёт стратегию из CR при следующей реконсиляции). Остаётся: PVC
`grafana-pvc` и данные Grafana, Deployment в состоянии одного пода.

## Риски

- **Короткий простой UI** при каждом обновлении шаблона пода (десятки секунд):
  приемлемо, Grafana не участвует в пути алертов и приёма метрик; monitoring
  доступен, vmalert/Alertmanager работают без неё.
- **TopoLVM без репликации**: PVC `grafana-pvc` живёт на `nuc2`; потеря ноды =
  потеря пользователей/prefs Grafana (дашборды и datasource'ы воспроизводятся
  из CR). Стратегия `Recreate` этот риск не меняет и не ухудшает.
- **Кворум etcd (2/3)**: пересоздание одного пода Grafana на `nuc2` не
  затрагивает control-plane; другие ноды не трогаем.
- **Ёмкость `nuc3`**: не затрагивается (Grafana на `nuc2`, лимиты не меняются).

## Проверка принципов проекта

| Гейт | Статус |
|---|---|
| Spec-First: change с proposal/design/specs/tasks до правки манифеста | соблюдено |
| Воспроизводимость и пины | версии не меняются; `strategy` — поле CR, не версия |
| Идемпотентность и обратимость | `kubectl apply` идемпотентен; откат — снятие поля `strategy` |
| Проверяемость (Evidence over claims) | сценарии спеки — команды `kubectl` с ожидаемым выводом |
| Документация на русском, без секретов | README и `docs/plan.md` обновляются, секретов нет |
| Закрытый контур | новых образов/чартов нет |

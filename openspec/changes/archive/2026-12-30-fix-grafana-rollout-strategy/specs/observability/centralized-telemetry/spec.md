## ADDED Requirements

### Requirement: Обновление Grafana без второго пода на той же SQLite

Deployment `monitoring/grafana-deployment` SHALL обновляться по стратегии
`Recreate` (задаётся в `Grafana` CR `monitoring/grafana`,
`spec.deployment.spec.strategy.type`), чтобы одновременно на PVC `grafana-pvc`
работал не более чем один под Grafana: локальные SQLite и поисковый индекс
`/var/lib/grafana` допускают только одного писателя.

#### Scenario: Стратегия Deployment — Recreate

- **WHEN** выполняют
  `kubectl -n monitoring get deploy grafana-deployment -o jsonpath='{.spec.strategy.type}'`
  и
  `kubectl -n monitoring get grafana grafana -o jsonpath='{.spec.deployment.spec.strategy.type}'`
- **THEN** оба вывода — `Recreate`

#### Scenario: После выката работает ровно один под Grafana

- **WHEN** выполняют
  `kubectl -n monitoring rollout status deploy/grafana-deployment --timeout=120s`,
  `kubectl -n monitoring get deploy grafana-deployment -o jsonpath='{.status.replicas}{" "}{.status.readyReplicas}{" "}{.status.unavailableReplicas}'`
  и `kubectl -n monitoring get pods -l app=grafana -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.phase}{" "}{range .status.containerStatuses[*]}{.ready}{" "}{.restartCount}{end}{"\n"}{end}'`
- **THEN** `rollout status` сообщает `successfully rolled out`, вывод второго
  запроса — `1 1` (последнее поле пустое или `0`), а в третьем ровно одна
  строка с фазой `Running`, `true` и без `CrashLoopBackOff`

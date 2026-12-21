# Spec Delta

## MODIFIED Requirements

### Requirement: Хранилище метрик переживает потерю одной ноды

VMCluster SHALL иметь два экземпляра `vmstorage` на `nuc1` и `nuc2` (без
размещения на `nuc3`) с `replicationFactor: 2`, а также не менее двух реплик
`vminsert` и `vmselect` на разных нодах, чтобы потеря любой одной ноды не
приводила к потере данных и остановке приёма или чтения метрик.

#### Scenario: Компоненты VMCluster распределены по нодам

- **WHEN** выполняют `kubectl -n monitoring get pods -l app.kubernetes.io/name=vmstorage -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`, `kubectl -n monitoring get pods -l app.kubernetes.io/name=vminsert -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase` и `kubectl -n monitoring get pods -l app.kubernetes.io/name=vmselect -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
- **THEN** два пода `vmstorage` в статусе `Running` на `nuc1` и `nuc2`, по два пода `vminsert` и `vmselect` в статусе `Running` на разных нодах

#### Scenario: Репликация метрик настроена

- **WHEN** выполняют `kubectl -n monitoring get vmcluster metrics -o jsonpath='{.spec.replicationFactor}'`
- **THEN** вывод `2`, а в аргументах `vminsert`/`vmstorage`/`vmselect` присутствует `-replicationFactor=2` (`kubectl -n monitoring get pod -l app.kubernetes.io/name=vmstorage -o jsonpath='{.items[0].spec.containers[0].args}' | rg -o -- '-replicationFactor=2'`)

#### Scenario: Метрики доступны при недоступности одной ноды

- **WHEN** одна нода выведена из строя (остальные в строю), выполняют `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481` и `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.status'`
- **THEN** ответ `success`, а `.data.result` непустой

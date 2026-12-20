# Spec Delta

## ADDED Requirements

### Requirement: Все реплики Alertmanager получают все алерты

VMAlert SHALL доставлять каждый алерт в каждую реплику Alertmanager (список
notifier'ов перечисляет все реплики по стабильным DNS-именам подов, а не
ClusterIP Service), чтобы набор активных алертов в `/api/v2/alerts` на всех
репликах совпадал.

#### Scenario: Реплики Alertmanager видят одинаковый набор алертов

- **WHEN** выполняют `kubectl -n monitoring port-forward
  pod/alertmanager-monitoring-kube-prometheus-alertmanager-0 9093:9093` и то же
  для pod `...-1` (на разных локальных портах), затем запрашивают
  `curl -s localhost:<port>/api/v2/alerts | jq -r '.[] | [.labels.alertname, (.labels.namespace // "")] | @tsv' | sort`
  на каждой реплике
- **THEN** оба вывода совпадают, а `alertmanager_alerts{state="active"}` на
  каждой реплике больше `0` при наличии firing-алертов

#### Scenario: VMAlert перечисляет все реплики Alertmanager в notifier'ах

- **WHEN** выполняют
  `kubectl -n monitoring get pod -l app.kubernetes.io/name=vmalert -o jsonpath='{.items[*].spec.containers[0].args}' | tr ' ' '\n' | rg -c -- '-notifier.url=.*alertmanager-monitoring-kube-prometheus-alertmanager-[01]\\.alertmanager-operated:9093'`
  и `kubectl -n monitoring get vmalert ruler -o jsonpath='{.spec.notifiers[*].url}'`
- **THEN** в аргументах подов vmalert присутствуют оба per-pod URL (2 на
  каждый под) и нет `-notifier.url=http://monitoring-kube-prometheus-alertmanager.monitoring.svc:9093`
  (ClusterIP), а `spec.notifiers` содержит два URL реплик

#### Scenario: Тестовый алерт виден на обеих репликах и доставлен однократно

- **WHEN** применяют тестовое правило из README (алерт с `expr: vector(1)`),
  ждут появления алерта в `/api/v2/alerts` обеих реплик Alertmanager и смотрят
  чат дежурного в Telegram
- **THEN** алерт присутствует в `/api/v2/alerts` и на pod-0, и на pod-1, в чат
  приходит ровно одно сообщение, а суммарный прирост
  `alertmanager_notifications_total{integration="telegram"}` по репликам равен
  `1` (`alertmanager_notifications_failed_total{integration="telegram"}` не
  растёт)

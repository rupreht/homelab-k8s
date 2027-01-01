# Spec Delta

## ADDED Requirements

### Requirement: Сетевой доступ к OTLP-приёмнику с любого пода

`otel-gateway` в namespace `monitoring` SHALL принимать OTLP gRPC `4317` от
любого пода любого namespace кластера; доступ SHALL быть описан
`CiliumNetworkPolicy` `monitoring/otel-gateway-ingress`, которая также сохраняет
скрейп метрик Collector'а `8888` из `monitoring` (`VMAgent`) и с ноды
(`port-forward`), а прочие ingress-порты gateway закрывает.

#### Scenario: Политика выбирает поды otel-gateway

- **WHEN** выполняют
  `kubectl -n monitoring get cnp otel-gateway-ingress -o jsonpath='{.spec.endpointSelector.matchLabels.app\.kubernetes\.io/instance}'`
- **THEN** вывод — `monitoring.otel-gateway`, а
  `kubectl -n monitoring get cnp otel-gateway-ingress -o jsonpath='{.spec.ingress[0].toPorts[0].ports[0].port}'`
  — `4317`

#### Scenario: Произвольный под подключается к OTLP gRPC

- **WHEN** из временного пода в namespace `default` (не `monitoring`) проверяют
  TCP-доступ к `otel-gateway.monitoring.svc.cluster.local:4317` (например,
  `busybox:1.38.0` с `nc -w 2 ... 4317`)
- **THEN** соединение устанавливается; OTLP-запрос через gRPC `:4317` с ноды
  (`kubectl -n monitoring port-forward svc/otel-gateway 4317:4317` +
  `grpcurl`) возвращает `{\"partialSuccess\": {}}`

#### Scenario: Метрики Collector'а по-прежнему скрейпятся

- **WHEN** выполняют
  `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481` и запрос
  `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up{job=\"otel-gateway\"}'`
- **THEN** значение `up` — `1`, а из пода вне `monitoring` порт `8888`
  недоступен (timeout/refused)

#### Scenario: Логи подов продолжают поступать в Loki

- **WHEN** после применения политики выполняют
  `curl -sG 'http://localhost:3100/loki/api/v1/query' --data-urlencode 'query=sum(count_over_time({namespace=\"monitoring\"}[5m]))'`
  (порт-форвард `svc/loki 3100:3100`)
- **THEN** `status: success` и ненулевое значение (агент `otel-agent` → gRPC
  `:4317` → Loki), в логах `otel-gateway-collector` нет ошибок доставки
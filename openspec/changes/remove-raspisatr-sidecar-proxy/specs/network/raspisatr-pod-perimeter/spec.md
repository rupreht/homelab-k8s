## ADDED Requirements

### Requirement: Юниты raspisatr слушают pod-IP без sidecar-прокси

Deployment'ы `api`, `dialog-service` и `webui` в `dev-raspisatr` SHALL
содержать ровно один контейнер (юнит) без контейнера `proxy`; юниты SHALL
слушать pod-IP на портах Service'ов (`api` internal `8085`,
`dialog-service` `8086`, `webui` `8091`), а `targetPort` Service'ов SHALL
совпадать с этими портами.

#### Scenario: В подах нет контейнера proxy

- **WHEN** выполняют
  `kubectl -n dev-raspisatr get deploy api dialog-service webui -o jsonpath='{range .items[*]}{.metadata.name}{"="}{range .spec.template.spec.containers[*]}{.name}{","}{end}{"\n"}{end}'`
- **THEN** для каждого Deployment выведен ровно один контейнер (`api=api,`,
  `dialog-service=dialog-service,`, `webui=webui,`), контейнера `proxy` нет

#### Scenario: Слушатели юнитов заданы на pod-IP

- **WHEN** выполняют
  `kubectl -n dev-raspisatr get cm raspisatr-api-env raspisatr-dialog-env raspisatr-webui-env -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.data.TRANSPORT_ADDR}{.data.DIALOG_HTTP_ADDR}{.data.WEBUI_ADDR}{"\n"}{end}'`
- **THEN** вывод содержит `raspisatr-api-env :8085`,
  `raspisatr-dialog-env :8086`, `raspisatr-webui-env :8091`, а
  `kubectl -n dev-raspisatr get cm raspisatr-proxy` возвращает `NotFound`

#### Scenario: Service'ы указывают на порты юнитов

- **WHEN** выполняют
  `kubectl -n dev-raspisatr get svc api dialog-service webui -o jsonpath='{range .items[*]}{.metadata.name}{"="}{range .spec.ports[*]}{.port}{"->"}{.targetPort}{","}{end}{"\n"}{end}'`
- **THEN** вывод — `api=8080->8080,8085->8085,`,
  `dialog-service=8086->8086,`, `webui=8091->8091,` (портов
  `18085`/`18086`/`18091` нет)

### Requirement: Пробы идут на порт юнита через /healthz и /livez

Пробы `api`, `dialog-service`, `webui` и `ops` в `dev-raspisatr` SHALL быть
`httpGet` на порт юнита: readiness — `/healthz`, liveness — `/livez`;
`timeoutSeconds` у проб SHALL быть не меньше `12`, чтобы `/healthz` `api` и
`ops` (пинг PostgreSQL до 10 с) не давал ложных провалов.

#### Scenario: Пробы httpGet на порту юнита

- **WHEN** выполняют
  `kubectl -n dev-raspisatr get deploy api dialog-service webui ops -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.template.spec.containers[0].readinessProbe.httpGet.path}{":"}{.spec.template.spec.containers[0].readinessProbe.httpGet.port}{" "}{.spec.template.spec.containers[0].livenessProbe.httpGet.path}{":"}{.spec.template.spec.containers[0].livenessProbe.httpGet.port}{"\n"}{end}'`
- **THEN** вывод — `api /healthz:8080 /livez:8080`,
  `dialog-service /healthz:8086 /livez:8086`, `webui /healthz:8091
  /livez:8091`, `ops /healthz:8090 /livez:8090`

#### Scenario: Поды готовы после переката

- **WHEN** выполняют
  `kubectl -n dev-raspisatr get pods -l app.kubernetes.io/part-of=homelab -o custom-columns=NAME:.metadata.name,READY:.status.containerStatuses[*].ready`
- **THEN** у подов `api-*` (2 реплики, `nuc1`/`nuc2`), `dialog-service-*`
  (2 реплики, `nuc1`/`nuc2`), `webui-*` и `ops-*` в колонке `READY` одно
  значение `true`

### Requirement: Периметр подов raspisatr — CiliumNetworkPolicy

В `dev-raspisatr` SHALL действовать CiliumNetworkPolicy: `api:8085`
доступен только подам namespace (`webui`, `ops`, `dialog-service`,
`bot-max`, `billing-driver-yookassa`), `dialog-service:8086` — только подам
`api`, публичные порты `api:8080` и `webui:8091` — только identity
`reserved:ingress` (Cilium Gateway), `/metrics` `api:8080` — namespace
`monitoring`, пробы kubelet — `host`; остальные источники получают отказ.

#### Scenario: Внутренний контур доступен своим подам

- **WHEN** из пода `webui` выполняют
  `curl -s -o /dev/null -w '%{http_code}\n' http://api:8085/healthz`
- **THEN** вывод — `200`, а `kubectl -n dev-raspisatr get
  ciliumnetworkpolicy raspisatr-api-internal raspisatr-dialog
  raspisatr-webui raspisatr-ops` показывает `VALID=True` для всех четырёх

#### Scenario: Чужой namespace не достаёт внутренние порты

- **WHEN** из пода в namespace `monitoring` выполняют
  `curl -s -m 3 -o /dev/null -w '%{http_code}\n' http://api.dev-raspisatr.svc.cluster.local:8085/healthz`
  и `curl -s -m 3 -o /dev/null -w '%{http_code}\n' http://dialog-service.dev-raspisatr.svc.cluster.local:8086/healthz`
- **THEN** обе команды завершаются с кодом `000` (timeout/отказ), а не
  `200`/`401`/`403`

#### Scenario: Публичный вход и скрейп метрик работают

- **WHEN** выполняют
  `curl -sS -o /dev/null -w '%{http_code}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login`
  и запрос в VMSelect `up{namespace="dev-raspisatr",service="api"}`
- **THEN** первая команда печатает `200`, а запрос метрик возвращает
  значение `1` для обоих подов `api-*`

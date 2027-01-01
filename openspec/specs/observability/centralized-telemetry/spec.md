# observability/centralized-telemetry Specification

## Purpose

Единый контур наблюдаемости лаборатории: сбор и хранение метрик, логов и
трейсов кластера и приложений, дашборды и алерты, доступ к ним из LAN без
публикации в интернет.

## Requirements

### Requirement: Централизованный сбор логов подов

Логи контейнеров всех namespace SHALL собираться агентом OpenTelemetry
Collector на каждой ноде и храниться в Loki с сохранением метаданных
namespace, pod, container и node; логи доступны для поиска в Grafana не менее
7 дней.

#### Scenario: Логи пода видны в Loki

- **WHEN** в namespace `monitoring` перезапускается под VictoriaMetrics (`kubectl -n monitoring delete pod vmstorage-metrics-0`) и выполняют запрос к Loki `curl -sG 'http://localhost:3100/loki/api/v1/query_range' --data-urlencode 'query={namespace="monitoring",container="vmstorage"}' --data-urlencode 'limit=5'`
- **THEN** ответ `status: success` содержит записи с метками `namespace`, `pod`, `container` и `node` за последние минуты

#### Scenario: Сбор логов не требует изменений приложения

- **WHEN** в кластере запускается обычный под, пишущий строки в stdout
- **THEN** его строки появляются в Loki с меткой его namespace в течение 60 с без
  настройки приложения

### Requirement: Централизованный приём трейсов

Сервисы SHALL иметь возможность отправлять OTLP-трейсы на внутренний эндпоинт
OpenTelemetry Collector (`otel-gateway.monitoring.svc:4317`, OTLP gRPC);
трейсы сохраняются в Tempo не менее 7 дней и доступны для просмотра в Grafana.

#### Scenario: Тестовый трейс найден в Tempo
- **WHEN** тестовый job из README отправляет трейс через OTLP gRPC-эндпоинт
  Collector'а (`otel-gateway.monitoring.svc:4317`) и известен его `trace_id`
- **THEN** `curl -s -o /dev/null -w '%{http_code}' localhost:3200/api/traces/<trace_id>` возвращает `200`, а API Tempo отдаёт спаны этого трейса

#### Scenario: OTLP-эндпоинт доступен только внутри кластера
- **WHEN** проверяют тип Service приёмника OTLP в namespace `monitoring` (`kubectl -n monitoring get svc otel-gateway`)
- **THEN** тип `ClusterIP`, порт `4317` опубликован только внутри кластера, а
  порта `4318` (OTLP HTTP) в Service нет

### Requirement: Grafana с datasources и доступом из LAN

Grafana SHALL быть доступна из LAN по адресу `https://grafana.homelab.lan` на
LB-IP `192.168.88.212` с сертификатом `homelab-ca` и требовать аутентификацию;
datasources Prometheus, Loki и Tempo SHALL быть декларативными и здоровыми, а в
WAN Grafana не публикуется.

#### Scenario: Вход в Grafana из LAN
- **WHEN** из LAN выполняют `curl -sk -o /dev/null -w '%{http_code}' --resolve grafana.homelab.lan:443:192.168.88.212 https://grafana.homelab.lan/login`
- **THEN** возвращается `200`, а `getent hosts grafana.homelab.lan` на ноде
  указывает на `192.168.88.212`; сертификат подписан `homelab-ca`

#### Scenario: Datasources настроены и здоровы
- **WHEN** с учётными данными администратора из Secret выполняют `curl -sk -u admin:<пароль> https://grafana.homelab.lan/api/datasources`
- **THEN** в ответе есть datasources типов `prometheus`, `loki`, `tempo`, и
  проверка `.../api/datasources/uid/<uid>/health` возвращает `status: OK`

#### Scenario: Grafana недоступна из WAN
- **WHEN** проверяют правила MikroTik (`/ip/firewall/nat/print`) и обращаются к
  `192.168.88.212:443` с внешнего адреса
- **THEN** dst-nat на `.212` отсутствует, соединение из WAN не устанавливается

### Requirement: Алерты и их маршрутизация в Alertmanager

VMAlert SHALL загружать правила алертов из `PrometheusRule` (конвертируются
оператором в `VMRule`), оценивать их по данным VictoriaMetrics и отправлять
сработавшие алерты в Alertmanager; Alertmanager SHALL принимать алерты,
отдавать их в UI/API (`https://alertmanager.homelab.lan`) и доставлять
уведомления в Telegram через под-выход `tg-egress` (receiver `alerts`,
`Watchdog` → `null`); стандартные правила kube-prometheus-stack для нод и
control-plane активны.

#### Scenario: Правила алертов загружены

- **WHEN** выполняют `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080` и `curl -s localhost:8080/api/v1/rules | jq -r '.status'`, а также `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[].name' | sort -u`
- **THEN** ответ `success`, а в списке групп есть `kubernetes-system`, `node-exporter`/`node.rules` или иные группы kube-prometheus-stack

#### Scenario: Тестовый алерт доходит до Alertmanager

- **WHEN** применяют тестовое правило из README, гарантированно переводящее алерт в `firing`, и запрашивают `curl -s localhost:9093/api/v2/alerts`
- **THEN** в списке есть алерт с ожидаемым `alertname` и меткой `namespace`, после проверки тестовое правило удаляют

### Requirement: Учётные данные Grafana не хранятся в git

Пароль администратора Grafana и любые ключи SHALL храниться только в Secret
кластера, создаваемом вручную; в репозитории допускаются только placeholders и
инструкция по созданию секрета.

#### Scenario: Секрет создаётся по инструкции, в git его нет
- **WHEN** оператор выполняет команду из README и проверяют `kubectl -n monitoring get secret grafana-admin-credentials -o jsonpath='{.data.GF_SECURITY_ADMIN_PASSWORD}' | base64 -d | wc -c` и `rg -n 'GF_SECURITY_ADMIN_PASSWORD' k8s/monitoring/grafana.yaml k8s/monitoring/kube-prometheus-stack-values.yaml`
- **THEN** Secret `monitoring/grafana-admin-credentials` существует и содержит
  ключи `GF_SECURITY_ADMIN_USER`/`GF_SECURITY_ADMIN_PASSWORD` (длина значения
  больше нуля), а в репозитории реального пароля нет (только placeholder/команда)

### Requirement: Поставка в закрытом контуре и пины версий

Все компоненты наблюдаемости SHALL иметь пины версий (Helm-чарт + `--version`,
образ + digest) без `latest` и путь поставки без интернета: чарты в офлайн-наборе
(`images/onprem/build.sh`, `images/cloud/scripts/05-assets.sh`), образы в
`images/common/images.list`, пины в `docs/versions.md`.

#### Scenario: Плавающих тегов нет

- **WHEN** выполняют `rg -n ':(latest)\b|image:.*:latest' k8s/monitoring images/common/images.list`
- **THEN** совпадений нет, а `docs/versions.md` содержит строки всех чартов и образов компонента (включая VictoriaMetrics Operator, образы VictoriaMetrics и Grafana Operator) с источником пина

#### Scenario: Чарты доступны офлайн

- **WHEN** проверяют список чартов в `images/onprem/build.sh` и `images/cloud/scripts/05-assets.sh`
- **THEN** в них присутствуют tgz-файлы kube-prometheus-stack, opentelemetry-operator, loki, tempo, victoria-metrics-operator и grafana-operator с закреплёнными версиями

### Requirement: Централизованный сбор метрик в VictoriaMetrics

Метрики кластера и приложений SHALL храниться в VictoriaMetrics (`VMCluster`) в
namespace `monitoring` с ограниченным retention (не менее 15 дней): метрики
Kubernetes и компонентов собираются `VMAgent` по `ServiceMonitor`/`PodMonitor`
(конвертируются в `VMServiceScrape`/`VMPodScrape`), а метрики приложений
принимаются по OTLP через OpenTelemetry Collector и записываются в `vminsert`
через `remote_write`.

#### Scenario: Метрики кластера собраны

- **WHEN** выполняют `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481`, затем `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.status'` и `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.data.result[].metric.job' | sort -u`, а также `kubectl -n monitoring get pods -l app.kubernetes.io/name=vmstorage -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
- **THEN** ответ `status: success`, в списке задач есть `node-exporter`, `kube-state-metrics` и `otel-gateway`, а два пода `vmstorage` в статусе `Running` на `nuc1` и `nuc2` (без `nuc3`)

#### Scenario: OTLP-метрика приложения доходит до VictoriaMetrics

- **WHEN** приложение или тестовый job из README отправляет метрику по OTLP
  gRPC на эндпоинт Collector'а `otel-gateway.monitoring.svc:4317` и выполняют
  `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=<имя_метрики>'`
- **THEN** запрос возвращает непустой результат `status: success` в течение 60 с

#### Scenario: Метрики переживают перезапуск пода

- **WHEN** удаляют под хранилища (`kubectl -n monitoring delete pod vmstorage-metrics-0`) и дожидаются готовности нового (`kubectl -n monitoring wait --for=condition=Ready pod/vmstorage-metrics-0 --timeout=120s`)
- **THEN** ранее записанная метрика по-прежнему доступна через `vmselect`, а PVC `vmstorage` остаётся в статусе `Bound`

#### Scenario: Prometheus выведен из эксплуатации

- **WHEN** выполняют `kubectl -n monitoring get pods -l app.kubernetes.io/name=prometheus --no-headers | wc -l` и `kubectl get crd prometheusrules.monitoring.coreos.com`
- **THEN** подов Prometheus `0`, а CRD `prometheusrules.monitoring.coreos.com` и `servicemonitors.monitoring.coreos.com` сохранены

### Requirement: Единый OTLP-эндпоинт приёма — только gRPC

OpenTelemetry Collector `otel-gateway` в namespace `monitoring` SHALL принимать
OTLP (метрики, логи, трейсы) только по gRPC на порту `4317`; протокол OTLP
HTTP (`4318`) MUST NOT быть включён в `receivers.otlp.protocols` и MUST NOT
публиковаться в Service `otel-gateway`.

#### Scenario: Приёмник OTLP настроен только на gRPC

- **WHEN** выполняют
  `kubectl -n monitoring get opentelemetrycollector otel-gateway -o jsonpath='{.spec.config.receivers.otlp.protocols}'`
- **THEN** в выводе есть только `grpc` (`0.0.0.0:4317`), ключа `http` нет

#### Scenario: Service публикует только gRPC и метрики

- **WHEN** выполняют `kubectl -n monitoring get svc otel-gateway -o jsonpath='{range .spec.ports[*]}{.name}:{.port} {end}'`
- **THEN** вывод — `otlp-grpc:4317 metrics:8888` (порта `4318` нет), тип
  Service — `ClusterIP`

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
  `grpcurl`) возвращает `{"partialSuccess": {}}`

#### Scenario: Метрики Collector'а по-прежнему скрейпятся

- **WHEN** выполняют
  `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481` и запрос
  `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up{job="otel-gateway"}'`
- **THEN** значение `up` — `1`, а из пода вне `monitoring` порт `8888`
  недоступен (timeout/refused)

#### Scenario: Логи подов продолжают поступать в Loki

- **WHEN** после применения политики выполняют
  `curl -sG 'http://localhost:3100/loki/api/v1/query' --data-urlencode 'query=sum(count_over_time({namespace="monitoring"}[5m]))'`
  (порт-форвард `svc/loki 3100:3100`)
- **THEN** `status: success` и ненулевое значение (агент `otel-agent` → gRPC
  `:4317` → Loki), в логах `otel-gateway-collector` нет ошибок доставки

### Requirement: Tempo 3.x из стабильного чарта grafana-community

Релиз `tempo` в namespace `monitoring` SHALL быть установлен из стабильного
чарта `grafana-community/tempo` 3.2.2 (app 3.1.2) с образом
`grafana/tempo:3.1.2` по дайджесту, локальным PVC 10Gi на `nuc2` и retention
168h (в `backend_worker` и `backend_scheduler`); удалённые в Tempo 3.0
параметры (`memBallastSizeMbs`, `compactor`, `ingester`) MUST NOT
использоваться.

#### Scenario: Релиз Tempo обновлён до Tempo 3.1.2

- **WHEN** выполняют `helm -n monitoring list | rg tempo` и `kubectl -n monitoring get sts tempo -o jsonpath='{.spec.template.spec.containers[0].image}'`
- **THEN** в выводе `helm list` чарт `tempo-3.2.2` со статусом `deployed` и app версией `3.1.2`, а образ контейнера — `docker.io/grafana/tempo:3.1.2`

#### Scenario: Tempo готов и читает штатные эндпоинты

- **WHEN** выполняют `kubectl -n monitoring get pod tempo-0 -o jsonpath='{.status.phase}'`, затем `kubectl -n monitoring port-forward svc/tempo 3200:3200` и `curl -s localhost:3200/ready`
- **THEN** под в статусе `Running` (`1/1`), `/ready` возвращает `ready`, а Service `tempo` — `ClusterIP` с портами `3200` и `4317`

#### Scenario: Tempo размещён на nuc2

- **WHEN** выполняют `kubectl -n monitoring get pod tempo-0 -o jsonpath='{.spec.nodeName}{"\n"}'` и `kubectl -n monitoring get pvc storage-tempo-0 -o jsonpath='{.status.phase}'`
- **THEN** вывод содержит `nuc2`, а PVC `storage-tempo-0` — `Bound`

#### Scenario: Retention 168h применяется и воркером, и планировщиком

- **WHEN** выполняют `kubectl -n monitoring get cm tempo -o jsonpath='{.data.tempo\.yaml}' | rg -n 'block_retention'` и `helm -n monitoring get values tempo | rg -n 'memBallastSizeMbs'`
- **THEN** в конфигурации две строки `block_retention: 168h` (в `backend_worker` и `backend_scheduler`), а `memBallastSizeMbs` в values релиза отсутствует

#### Scenario: История трейсов сохраняется после обновления

- **WHEN** до обновления фиксируют существующий `trace_id` (или проверяют блоки в `/var/tempo/traces/single-tenant`) и после обновления выполняют `kubectl -n monitoring exec tempo-0 -- ls /var/tempo/traces/single-tenant` и запрос `curl -s -o /dev/null -w '%{http_code}' localhost:3200/api/traces/<trace_id>`
- **THEN** PVC `storage-tempo-0` остаётся `Bound` и смонтирован в под, каталог блоков на месте, а API возвращает `200` (или для старых блоков — успешный поиск по TraceQL/тегам), новые трейсы через `otel-gateway` (OTLP :4317) доходят до Tempo

### Requirement: Пины и офлайн-поставка Tempo 3.1.2

Версии Tempo SHALL быть закреплены без `latest`: чарт `grafana-community/tempo`
3.2.2 в `docs/versions.md` и офлайн-наборе (`tempo-3.2.2.tgz` в `images/`),
образ `grafana/tempo:3.1.2@sha256:...` в `images/common/images.list`, команды
установки — в README и values компонента.

#### Scenario: Пины и офлайн-набор согласованы

- **WHEN** выполняют `rg -n 'grafana-community/tempo|tempo-3\.2\.2\.tgz|grafana/tempo:3\.1\.2@sha256:' docs/versions.md k8s/monitoring images/onprem/build.sh images/cloud/build.sh images/cloud/scripts/05-assets.sh images/common/images.list`
- **THEN** во всех перечисленных файлах встречается версия 3.2.2/3.1.2, имя чарта `tempo-3.2.2.tgz` и образ с дайджестом; строки `grafana/tempo` 1.24.4 / `tempo:2.9.0` отсутствуют, `:(latest)` не используется

#### Scenario: Чарт доступен в закрытом контуре по новому пути

- **WHEN** проверяют `curl -sSI -L https://github.com/grafana-community/helm-charts/releases/download/tempo-3.2.2/tempo-3.2.2.tgz | rg 'HTTP/'` и наличие `tempo-3.2.2.tgz` в списках `images/onprem/build.sh` и `images/cloud/scripts/05-assets.sh`
- **THEN** URL отдаёт `200`, а оба скрипта сборки скачивают и кладут в `/opt/offline/charts/` файл `tempo-3.2.2.tgz`

### Requirement: Ссылка Source алертов ведёт в Grafana

Поле `generatorURL` (ссылка «Source» в UI) каждого алерта, отправляемого VMAlert
в Alertmanager, SHALL быть абсолютным URL страницы Grafana Explore
(`https://grafana.homelab.lan/explore`) с датасорсом `prometheus` и выражением
алерта; внутренний адрес VMAlert (`:8080/vmalert/alert`) MUST NOT
использоваться.

#### Scenario: generatorURL алертов указывает на Grafana Explore

- **WHEN** выполняют
  `curl -sk https://alertmanager.homelab.lan/api/v2/alerts | jq -r '.[].generatorURL' | sort -u`
- **THEN** каждое значение начинается с `https://grafana.homelab.lan/explore?`
  и содержит `datasource` со значением `prometheus`, а совпадений с
  `vmalert-ruler` или `:8080/vmalert/alert` нет

#### Scenario: VMAlert настроен на внешний URL Grafana

- **WHEN** выполняют
  `kubectl -n monitoring get vmalert ruler -o jsonpath='{.spec.extraArgs}'` и
  `kubectl -n monitoring get pod -l app.kubernetes.io/name=vmalert -o jsonpath='{.items[*].spec.containers[0].args}'`
- **THEN** в `spec.extraArgs` заданы `external.url` = `https://grafana.homelab.lan`
  и `external.alert.source` (шаблон Grafana Explore), в аргументах подов есть
  `-external.url=https://grafana.homelab.lan` и `-external.alert.source=`, а оба
  пода vmalert — `Running 2/2`

#### Scenario: Grafana отвечает на путь Explore из LAN

- **WHEN** из LAN выполняют
  `curl -sk -o /dev/null -w '%{http_code}' --resolve grafana.homelab.lan:443:192.168.88.212 'https://grafana.homelab.lan/explore?orgId=1'`
- **THEN** код ответа `302` (редирект на `/login`) или `200`, но не `404` —
  маршрут Explore в Grafana существует, а сертификат подписан `homelab-ca`

### Requirement: Скрейп метрик control-plane компонентов без ошибок

`VMAgent` SHALL успешно собирать метрики `kube-scheduler`,
`kube-controller-manager` и `kube-etcd` со всех трёх control-plane нод по
`ServiceMonitor` kube-prometheus-stack (цели на `InternalIP` нод
`10.10.200.11–13`), а Alertmanager MUST NOT содержать активных алертов
`TargetDown`, `KubeSchedulerInstanceUnreachable`,
`KubeControllerManagerInstanceUnreachable`, `etcdMembersDown`,
`etcdInsufficientMembers` в namespace `kube-system` при штатной работе
кластера.

#### Scenario: Все цели control-plane имеют up=1

- **WHEN** выполняют `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481` и `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up%7Bnamespace%3D%22kube-system%22%2Cjob%3D~%22kube-scheduler%7Ckube-controller-manager%7Ckube-etcd%22%7D' | jq -r '.data.result[] | "\(.metric.job) \(.metric.instance) \(.value[1])"' | sort`
- **THEN** вывод содержит 9 строк (по 3 инстанса `10.10.200.11–13` для каждого из `kube-scheduler`, `kube-controller-manager`, `kube-etcd`), и у всех значение `1`

#### Scenario: В Alertmanager нет активных алертов kube-system

- **WHEN** выполняют `curl -sk 'https://alertmanager.homelab.lan/api/v2/alerts?active=true&silenced=false&inhibited=false&muted=false&filter=namespace%3D%22kube-system%22' | jq 'length'`
- **THEN** вывод `0`, а `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=ALERTS%7Bnamespace%3D%22kube-system%22%2Calertstate%3D%22firing%22%7D' | jq -r '.data.result | length'` возвращает `0` не позднее чем через 5 минут после применения

#### Scenario: Порты метрик слушают интерфейсы нод, аутентификация сохранена

- **WHEN** на каждой ноде выполняют `sudo ss -ltn | rg ':(10257|10259|2381)\s'`, затем с рабочей машины из LAN `curl -sk -o /dev/null -w '%{http_code}' https://192.168.88.11:10257/metrics`, `curl -sk -o /dev/null -w '%{http_code}' https://192.168.88.11:10259/metrics` и `curl -s -o /dev/null -w '%{http_code}' http://192.168.88.11:2381/metrics`
- **THEN** `ss` показывает прослушивание на `0.0.0.0`/`*` для `10257`, `10259`, `2381` на всех трёх нодах, запросы без bearer-токена к `kube-controller-manager` и `kube-scheduler` возвращают `401` или `403` (аутентификация/авторизация не отключены), а `etcd` `/metrics` возвращает `200`

#### Scenario: Настройка сохраняется в kubeadm-config

- **WHEN** выполняют `kubectl -n kube-system get cm kubeadm-config -o jsonpath='{.data.ClusterConfiguration}' | rg -A2 'bind-address|listen-metrics-urls'`
- **THEN** в выводе присутствуют `bind-address: 0.0.0.0` в секциях `scheduler` и `controllerManager` и `listen-metrics-urls: http://0.0.0.0:2381` в `etcd.local`, чтобы `kubeadm upgrade` генерировал static-манифесты с теми же параметрами

### Requirement: Hubble relay и UI запущены с mTLS

Cilium SHALL запускать Hubble (сервер в cilium-agent, `hubble-relay` в двух
репликах на разных нодах с PDB `minAvailable: 1` и `hubble-ui` в одной реплике) в
namespace `kube-system`; связь relay↔agent SHALL использовать mTLS, а поды
Hubble MUST быть `Running`.

#### Scenario: Компоненты Hubble запущены

- **WHEN** выполняют `kubectl -n kube-system get deploy hubble-relay -o jsonpath='{.spec.replicas}'`, `kubectl -n kube-system get pods -l k8s-app=hubble-relay -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`, `kubectl -n kube-system get pods -l k8s-app=hubble-ui -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase` и `kubectl -n kube-system get pdb hubble-relay -o jsonpath='{.spec.minAvailable}'`
- **THEN** replicas равен `2`, оба пода `hubble-relay` в статусе `Running` на разных нодах (`nuc1` и `nuc2`), под `hubble-ui` в статусе `Running` на `nuc1` или `nuc2`, а `minAvailable` равен `1`

#### Scenario: Hubble-сервер доступен и mTLS включён

- **WHEN** выполняют `cilium status | rg 'Hubble'` и `kubectl -n kube-system get secret hubble-server-certs hubble-relay-client-certs -o jsonpath='{range .items[*]}{.metadata.name}:{.type}:{.data.tls\.crt}{"\n"}{end}'`
- **THEN** `cilium status` показывает `Hubble: OK`, оба Secret существуют с типом `kubernetes.io/tls` и непустым `tls.crt`

### Requirement: Hubble UI доступен только из LAN

Hubble UI SHALL быть доступен из LAN по `https://hubble.homelab.lan` на LB-IP
`192.168.88.212` через Gateway `monitoring-gateway` с сертификатом `homelab-ca` и
редиректом HTTP→HTTPS; A-запись `hubble.homelab.lan` SHALL быть в LAN DNS
MikroTik, а в WAN Hubble UI MUST NOT публиковаться.

#### Scenario: Вход в Hubble UI из LAN

- **WHEN** из LAN выполняют `curl -sk -o /dev/null -w '%{http_code}' --resolve hubble.homelab.lan:443:192.168.88.212 https://hubble.homelab.lan/` и `echo | openssl s_client -connect 192.168.88.212:443 -servername hubble.homelab.lan 2>/dev/null | openssl x509 -noout -subject -issuer`
- **THEN** код ответа `200`, `subject` содержит `CN=hubble.homelab.lan`, а `issuer` — `CN=homelab-ca`

#### Scenario: HTTP редиректит на HTTPS

- **WHEN** выполняют `curl -s -o /dev/null -w '%{http_code} %{redirect_url}' --resolve hubble.homelab.lan:80:192.168.88.212 http://hubble.homelab.lan/`
- **THEN** код ответа `301`, а `redirect_url` начинается с `https://hubble.homelab.lan`

#### Scenario: Маршрут Gateway и ReferenceGrant приняты

- **WHEN** выполняют `kubectl -n monitoring get httproute hubble -o jsonpath='{range .status.parents[*].conditions[*]}{.type}={.status} {end}'` и `kubectl -n kube-system get referencegrant hubble-ui-monitoring -o jsonpath='{.spec.to[*].name}'`
- **THEN** вывод HTTPRoute содержит `Accepted=True` и `ResolvedRefs=True`, а ReferenceGrant разрешает Service `hubble-ui`

#### Scenario: DNS в LAN есть, публикации в WAN нет

- **WHEN** на ноде выполняют `getent hosts hubble.homelab.lan` и проверяют `rg -n '^\s*/ip/firewall|dst-nat add' mikrotik/dns-static-hubble.rsc`, а также `rg -l 'hubble.homelab.lan' mikrotik/`
- **THEN** `getent` возвращает `192.168.88.212`, в `mikrotik/dns-static-hubble.rsc` нет правил firewall/dst-nat (только A-запись), а имя `hubble.homelab.lan` встречается в `mikrotik/*.rsc` только в файле DNS-записи

### Requirement: Метрики Hubble собираются VMAgent

Hubble SHALL экспонировать метрики на агентах (`dns`, `drop`, `tcp`, `flow`,
`icmp`, `http`, порт `9965`) и на `hubble-relay` (порт `9966`); VMAgent SHALL
скрейпить цели `hubble-metrics` и `hubble-relay-metrics` в `kube-system` по
ServiceMonitor'ам с меткой `release=monitoring` и сохранять их в VictoriaMetrics.

#### Scenario: Все цели Hubble имеют up=1

- **WHEN** выполняют `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481` и `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up%7Bnamespace%3D%22kube-system%22%2Cservice%3D~%22hubble-metrics%7Chubble-relay-metrics%22%7D' | jq -r '.data.result[] | "\(.metric.service) \(.metric.instance) \(.value[1])"' | sort`
- **THEN** вывод содержит три строки `hubble-metrics` (по одному cilium-agent на каждой ноде) и две строки `hubble-relay-metrics`, у всех значение `1`

#### Scenario: Метрики Hubble есть в VictoriaMetrics

- **WHEN** выполняют `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=hubble_flows_processed_total' | jq -r '.status, (.data.result | length)'` и то же для `hubble_dns_queries_total` и `hubble_drop_total`
- **THEN** каждый запрос возвращает `success` и непустой `.data.result` (`length > 0`)

#### Scenario: Метрики включены на агентах и relay

- **WHEN** выполняют `kubectl -n kube-system get cm cilium-config -o jsonpath='{.data.hubble-metrics}'`, `kubectl -n kube-system get svc hubble-metrics hubble-relay-metrics --no-headers | wc -l` и `kubectl get servicemonitors -A -l release=monitoring --no-headers | rg -c 'hubble'`
- **THEN** `hubble-metrics` содержит `dns`, `drop`, `tcp`, `flow`, `icmp`, `http`, оба Service существуют (2 строки), а ServiceMonitor'ов Hubble с меткой `release=monitoring` не меньше двух

### Requirement: Алерты по метрикам Hubble

VMAlert SHALL загружать группу `hubble.rules` с алертами `HubbleMetricsAbsent`,
`HubbleMetricsTargetDown`, `HubbleDNSFailureRateHigh`, `HubbleDropRateHigh`,
`HubbleHTTP5xxRateHigh` и отправлять сработавшие алерты в Alertmanager (внешняя
доставка уведомлений отключена); при штатной работе кластера активных алертов
Hubble MUST NOT быть.

#### Scenario: Правила Hubble загружены в VMAlert

- **WHEN** выполняют `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080` и `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] | select(.name=="hubble.rules") | .rules[].name' | sort`
- **THEN** вывод содержит ровно пять строк: `HubbleDNSFailureRateHigh`, `HubbleDropRateHigh`, `HubbleHTTP5xxRateHigh`, `HubbleMetricsAbsent`, `HubbleMetricsTargetDown`

#### Scenario: Тестовый алерт по метрике Hubble доходит до Alertmanager

- **WHEN** применяют тестовое правило из README с `expr: sum(hubble_flows_processed_total) * 0 + 1`, ждут 2–3 минуты и выполняют `kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-alertmanager 9093:9093` и `curl -s localhost:9093/api/v2/alerts | jq -r '.[].labels.alertname' | sort -u`
- **THEN** в списке есть `HubblePipelineTest`, после проверки тестовое правило удалено

#### Scenario: В штатной работе алертов Hubble нет

- **WHEN** выполняют `curl -sk 'https://alertmanager.homelab.lan/api/v2/alerts?active=true' | jq -r '.[].labels.alertname' | rg '^Hubble'`
- **THEN** вывод пустой (код `rg` `1`), активных алертов Hubble нет

### Requirement: Дашборды Hubble в Grafana

ConfigMap'ы дашбордов Hubble (`hubble-dashboard`, `hubble-dns-namespace`,
`hubble-l7-http-metrics-by-workload`, `hubble-network-overview-namespace`) SHALL
оставаться в рендере чарта Cilium, а их доставку в Grafana SHALL обеспечивать
`GrafanaDashboard` CR с `configMapRef` на эти ConfigMap'ы (без ручного импорта и
без дублирования JSON в репозитории).

#### Scenario: ConfigMap'ы дашбордов созданы

- **WHEN** выполняют `kubectl -n monitoring get grafanadashboard -o name | rg -c 'hubble'` и `kubectl -n monitoring get cm -l app.kubernetes.io/name=hubble --no-headers | rg -c '^hubble-'`
- **THEN** обе команды возвращают `4`

#### Scenario: Дашборды видны в Grafana

- **WHEN** с учётными данными администратора из Secret выполняют `curl -sk -u admin:<пароль> 'https://grafana.homelab.lan/api/search?query=Hubble' | jq -r '.[].title'`
- **THEN** вывод содержит не менее четырёх дашбордов Hubble

### Requirement: Пины и офлайн-поставка образов Hubble

Образы Hubble SHALL быть закреплены по тегу и digest в `images/common/images.list`
и `docs/versions.md` (`hubble-relay:v1.20.5`, `hubble-ui:v0.13.6`,
`hubble-ui-backend:v0.13.6`), без `latest`; чарт Cilium 1.20.5 MUST оставаться в
офлайн-наборе, а поды Hubble MUST запускаться без доступа в интернет.

#### Scenario: Пины Hubble зафиксированы

- **WHEN** выполняют `rg -n 'hubble-relay:v1\.20\.5@sha256:|hubble-ui:v0\.13\.6@sha256:|hubble-ui-backend:v0\.13\.6@sha256:' images/common/images.list docs/versions.md` и `rg -n 'hubble.*:latest' images/common/images.list k8s/cilium/values.yaml`
- **THEN** первые три образа найдены в обоих файлах, совпадений с `latest` нет (код `rg` `1`)

#### Scenario: Образы Hubble доступны нодам в закрытом контуре

- **WHEN** на каждой ноде выполняют `ctr -n k8s.io images ls -q | rg 'quay.io/cilium/hubble-'` и `kubectl -n kube-system get pods -l app.kubernetes.io/part-of=cilium -o jsonpath='{range .items[*]}{.metadata.name} {.status.phase}{"\n"}{end}' | rg 'hubble-(relay|ui)'`
- **THEN** на каждой ноде присутствуют три образа `quay.io/cilium/hubble-relay:v1.20.5`, `quay.io/cilium/hubble-ui:v0.13.6`, `quay.io/cilium/hubble-ui-backend:v0.13.6`, а поды `hubble-relay`/`hubble-ui` в статусе `Running` без обращений в интернет

### Requirement: Правила и мониторинг kube-proxy отключены при Cilium kube-proxy replacement

В кластере без `kube-proxy` (Cilium с `kubeProxyReplacement=true`)
kube-prometheus-stack SHALL NOT создавать ServiceMonitor, дашборд и правила
алертов kube-proxy; Prometheus MUST NOT загружать правило `KubeProxyDown`, а
Alertmanager MUST NOT получать этот алерт.

#### Scenario: Правило KubeProxyDown не загружено в Prometheus

- **WHEN** выполняют `curl -s localhost:9090/api/v1/rules?type=alert | jq -r '.data.groups[].rules[].name' | rg -x 'KubeProxyDown|KubeProxyInstanceUnreachable'`
- **THEN** совпадений нет (пустой вывод, код `rg` `1`), остальные группы правил
  kube-prometheus-stack на месте (`node-exporter`, `kubernetes-system`,
  `alertmanager.rules` и др.)

#### Scenario: Ресурсы мониторинга kube-proxy удалены из кластера

- **WHEN** выполняют `kubectl -n monitoring get prometheusrule monitoring-kube-prometheus-kubernetes-system-kube-proxy` и `kubectl -n monitoring get servicemonitor monitoring-kube-prometheus-kube-proxy`
- **THEN** обе команды возвращают `NotFound`; `kubectl -n monitoring get cm monitoring-kube-prometheus-proxy` также `NotFound`

#### Scenario: Алерт KubeProxyDown не появляется в Alertmanager

- **WHEN** после обновления конфигурации проверяют `curl -s localhost:9093/api/v2/alerts | jq -r '.[].labels.alertname' | sort -u`
- **THEN** `KubeProxyDown` отсутствует в активных алертах Alertmanager

### Requirement: Доставка алертов в Telegram через под-выход tg-egress

Alertmanager SHALL доставлять алерты в Telegram через receiver `alerts`
(`telegram_configs` с `api_url: https://api.telegram.org` и
`http_config.proxy_url: http://tg-egress.tg-egress.svc.cluster.local:1080`,
токен и chat id — из Secret `alertmanager-telegram`); маршрут по умолчанию
SHALL вести в `alerts`, `Watchdog` — в `null`; `inhibit_rules` и интервалы
группировки SHALL сохраняться.

#### Scenario: Конфигурация Alertmanager направляет алерты в Telegram через tg-egress

- **WHEN** выполняют `kubectl -n monitoring get secret alertmanager-monitoring-kube-prometheus-alertmanager-generated -o jsonpath='{.data.alertmanager\.yaml\.gz}' | base64 -d | gunzip | rg -n 'receiver:|telegram_configs|api_url|proxy_url|bot_token_file|chat_id_file|Watchdog'` и `kubectl -n monitoring get alertmanager monitoring-kube-prometheus-alertmanager -o jsonpath='{.spec.secrets}'`
- **THEN** сгенерированный конфиг содержит `receiver: alerts`, `telegram_configs` с `api_url: https://api.telegram.org`, `http_config.proxy_url: http://tg-egress.tg-egress.svc.cluster.local:1080`, файлы Secret'а и маршрут `Watchdog` → `null`; `spec.secrets` содержит `alertmanager-telegram`, а `templateFiles` — ограниченный шаблон `telegram.bounded.message`

#### Scenario: Тестовый алерт доставлен в Telegram через под-выход tg-egress

- **WHEN** применяют тестовое правило `ObservabilitySmokeTestAlert` из README, ждут появления алерта в Alertmanager и выполняют `kubectl -n monitoring port-forward pod/<под alertmanager> 9093:9093` и `curl -s localhost:9093/metrics | rg 'alertmanager_notifications_(total|failed_total)\{integration="telegram"\}'`
- **THEN** `alertmanager_notifications_total{integration="telegram"}` увеличился, а все `alertmanager_notifications_failed_total{integration="telegram"}` равны `0`; сообщение приходит в чат дежурного Telegram

### Requirement: Секрет канала уведомлений вне git

Токен Telegram-бота и `chat-id` дежурного SHALL храниться только в Kubernetes
Secret `monitoring/alertmanager-telegram` (ключи `bot-token` и `chat-id`),
создаваемом оператором вручную; в репозитории допускаются только команда
создания и placeholder'ы, реальных значений MUST NOT быть в git.

#### Scenario: Секрет создаётся по инструкции, в git его нет

- **WHEN** оператор выполняет команду из README и проверяют `kubectl -n monitoring get secret alertmanager-telegram` и `git grep -n 'bot-token\|chat-id' -- k8s/monitoring/kube-prometheus-stack-values.yaml k8s/monitoring/README.md`
- **THEN** Secret существует и содержит ключи `bot-token` и `chat-id`, а в репозитории нет их значений (только команда создания и placeholder'ы)

### Requirement: CPU-лимиты vmselect и vmalert исключают очередь запросов при интервалах 30s

`vmselect` SHALL иметь CPU `requests 200m`/`limits 2000m` (2 CPU →
`GOMAXPROCS=2`, дефолтный `-search.maxConcurrentRequests=4`), а `vmalert` —
CPU `requests 100m`/`limits 1000m`, чтобы при штатных интервалах сбора и
оценки 30s в логах `vmalert` не было ошибок `429` от `vmselect`.

#### Scenario: Ресурсы vmselect и vmalert применены

- **WHEN** выполняют
  `kubectl -n monitoring get pod -l app.kubernetes.io/name=vmselect -o jsonpath='{range .items[*]}{.metadata.name}={.spec.containers[0].resources.requests.cpu}/{.spec.containers[0].resources.limits.cpu}{"\n"}{end}'`
  и то же для `app.kubernetes.io/name=vmalert`
- **THEN** для обоих подов `vmselect-metrics-*` выводится `=200m/2`, для
  обоих подов `vmalert-ruler-*` — `=100m/1`, все поды `Running`

#### Scenario: Конкурентность vmselect выросла

- **WHEN** выполняют порт-форвард `svc/vmselect-metrics 8481:8481` и
  запрос `curl -s localhost:8481/metrics | rg 'vm_concurrent_select_capacity|process_cpu_cores_available'`
- **THEN** вывод содержит `vm_concurrent_select_capacity 4` и
  `process_cpu_cores_available 2` (до change — 2 и 1)

#### Scenario: В логах vmalert нет 429 от vmselect

- **WHEN** через 10–15 минут после применения выполняют
  `kubectl -n monitoring logs -l app.kubernetes.io/name=vmalert --since=15m | rg -c 'unexpected response code 429'`
- **THEN** вывод `0` (или пустой, если `rg` не нашёл совпадений; код возврата
  не является ошибкой проверки)

#### Scenario: Интервалы остаются штатными 30 секундами

- **WHEN** выполняют
  `kubectl -n monitoring get vmagent scraper -o jsonpath='{.spec.scrapeInterval}'`,
  `kubectl -n monitoring get vmalert ruler -o jsonpath='{.spec.evaluationInterval}'`
  и `kubectl -n monitoring get vmcluster metrics -o jsonpath='{.spec.vmstorage.extraArgs.dedup\.minScrapeInterval} {.spec.vmselect.extraArgs.dedup\.minScrapeInterval}'`
- **THEN** выводы — `30s`, `30s` и `30s 30s`

### Requirement: CPU-лимит textfile-collector исключает постоянный throttling при цикле 30s

Сайдкар `textfile-collector` пода node-exporter SHALL иметь
`limits.cpu: 1000m` (при `requests.cpu: 10m` и цикле обновления 30 с), чтобы
однопоточный всплеск busybox-скрипта укладывался в CFS-квоту и алерт
`CPUThrottlingHigh` по контейнеру `textfile-collector` не находился в
состоянии firing.

#### Scenario: Throttling textfile-collector ниже порога алерта

- **WHEN** через 10–15 минут после `helm upgrade` выполняют (порт-форвард
  `svc/vmselect-metrics 8481:8481`)
  `curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=100 * sum by (pod) (rate(container_cpu_cfs_throttled_periods_total{namespace="monitoring",container="textfile-collector"}[5m])) / sum by (pod) (rate(container_cpu_cfs_periods_total{namespace="monitoring",container="textfile-collector"}[5m]))'`
- **THEN** для всех трёх подов node-exporter значение меньше `25`, а запрос с
  выражением
  `ALERTS{alertname="CPUThrottlingHigh",namespace="monitoring",container="textfile-collector",alertstate="firing"}`
  возвращает пустой результат

#### Scenario: Лимит CPU textfile-collector и интервал в кластере

- **WHEN** выполняют
  `kubectl -n monitoring get pod -l app.kubernetes.io/name=prometheus-node-exporter -o jsonpath='{range .items[*]}{.metadata.name}={.spec.containers[?(@.name=="textfile-collector")].resources.limits.cpu}{"\n"}{end}'`
  и
  `kubectl -n monitoring get cm node-exporter-textfile-scripts -o jsonpath='{.data.collect\.sh}' | rg -o 'INTERVAL="\$\{INTERVAL:-30\}"'`
- **THEN** вывод содержит три строки (`nuc1`/`nuc2`/`nuc3`) со значением `1`
  в лимите CPU и строку `INTERVAL="${INTERVAL:-30}"`

### Requirement: Экземпляр Grafana управляется Grafana Operator

Экземпляр Grafana SHALL быть развёрнут Grafana Operator через `Grafana` CR
`monitoring/grafana` (образ `grafana/grafana` 13.4.0-distroless по дайджесту,
PVC 1Gi `topolvm-thin-retain` на `nuc2`, Service `grafana-service:3000`), а
сабчарт `grafana` в `kube-prometheus-stack` SHALL быть выключен.

#### Scenario: Grafana CR готова
- **WHEN** выполняют `kubectl -n monitoring get grafana grafana -o jsonpath='{.status.conditions[?(@.type=="GrafanaReady")].status}'` и `kubectl -n monitoring get deploy grafana-deployment -o jsonpath='{.spec.template.spec.containers[?(@.name=="grafana")].image}'`
- **THEN** первый вывод `True`, а образ контейнера — `docker.io/grafana/grafana:13.4.0-distroless@sha256:...`

#### Scenario: Данные Grafana лежат на PVC
- **WHEN** выполняют `kubectl -n monitoring get deploy grafana-deployment -o jsonpath='{.spec.template.spec.volumes[?(@.name=="grafana-data")]}'` и `kubectl -n monitoring get pvc grafana-pvc -o jsonpath='{.spec.resources.requests.storage}{" "}{.spec.storageClassName}{" "}{.status.phase}'`
- **THEN** том `grafana-data` ссылается на `grafana-pvc` (без `emptyDir`), а PVC — `1Gi topolvm-thin-retain Bound`

#### Scenario: Сабчарт Grafana выключен, сервисы только оператора
- **WHEN** выполняют `kubectl -n monitoring get statefulset grafana 2>&1` и `kubectl -n monitoring get svc -l app.kubernetes.io/managed-by=grafana-operator --no-headers | rg -c 'grafana-service'`
- **THEN** StatefulSet `grafana` не найден (`NotFound`), а Service `grafana-service` существует

### Requirement: Datasource'ы Grafana управляются CR

Datasource'ы Grafana SHALL быть описаны `GrafanaDatasource` CR (Prometheus →
VMSelect `uid: prometheus`, Loki `uid: loki`, Tempo `uid: tempo`), а datasource
типа `alertmanager` SHALL отсутствовать (плагин не входит в Grafana 13).

#### Scenario: CR datasource'ов созданы
- **WHEN** выполняют `kubectl -n monitoring get grafanadatasource --no-headers | wc -l` и `kubectl -n monitoring get grafanadatasource -o jsonpath='{range .items[*]}{.spec.datasource.uid}{" "}{.spec.datasource.type}{"\n"}{end}' | sort`
- **THEN** CR ровно три: `loki loki`, `prometheus prometheus`, `tempo tempo`

#### Scenario: Datasource'ы в Grafana совпадают с CR
- **WHEN** с учётными данными администратора выполняют `curl -sk -u admin:<пароль> https://grafana.homelab.lan/api/datasources | jq -r '.[].uid' | sort`
- **THEN** вывод — `loki`, `prometheus`, `tempo` (datasource `alertmanager` отсутствует)

### Requirement: Дашборды Grafana управляются CR

Дашборды Grafana в namespace `monitoring` SHALL доставляться `GrafanaDashboard`
CR с `instanceSelector` по метке `Grafana` CR: штатные и Hubble — через
`configMapRef` на ConfigMap'ы Helm-чартов, кастомные (BGP, сеть, железо) — с
JSON внутри CR; импорт дашбордов HTTP-запросами под admin-паролем MUST NOT
использоваться.

#### Scenario: Штатные дашборды — CR с configMapRef
- **WHEN** выполняют `kubectl -n monitoring get grafanadashboard -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.configMapRef.name}{"\n"}{end}' | rg -c 'monitoring-kube-prometheus-'`
- **THEN** вывод не меньше `28`

#### Scenario: Кастомные дашборды видны в Grafana
- **WHEN** с учётными данными администратора выполняют `curl -sk -u admin:<пароль> 'https://grafana.homelab.lan/api/search?type=dash-db&limit=200' | jq -r '.[].uid'`
- **THEN** список содержит `nuc8-bgp`, `nuc8-network-health`, `nuc8-hardware-health`

#### Scenario: Импорт-скриптов и JSON-файлов дашбордов нет
- **WHEN** выполняют `rg -n 'api/dashboards/db' k8s/ --glob '!*.md'` и `ls k8s/monitoring/import-dashboard.sh k8s/hw-monitoring/import-dashboard.sh k8s/monitoring/bgp-dashboard.json k8s/monitoring/network-dashboard.json k8s/hw-monitoring/hw-dashboard.json 2>&1`
- **THEN** обе команды не находят совпадений и файлов (только сообщения об
  отсутствии файлов)

### Requirement: Дашборды из других namespace доставляются CR

Дашборды, чьи манифесты живут вне этого репозитория (namespace
`dev-raspisatr`, репозиторий raspisatr), SHALL доставляться в Grafana
`GrafanaDashboard` CR в собственном namespace с `allowCrossNamespaceImport:
true` и `instanceSelector` по метке `Grafana` CR `monitoring/grafana`; Grafana
Operator SHALL наблюдать namespace `dev-raspisatr` (доставка по метке
`grafana_dashboard=1` без sidecar'а не работает).

#### Scenario: Оператор наблюдает оба namespace
- **WHEN** выполняют `kubectl -n monitoring get deploy grafana-operator -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="WATCH_NAMESPACE")].value}'`
- **THEN** вывод содержит и `monitoring`, и `dev-raspisatr` (через запятую)

#### Scenario: Дашборды raspisatr видны в Grafana
- **WHEN** выполняют `kubectl -n dev-raspisatr get grafanadashboard -o name | rg -c 'raspisatr'` и
  `curl -sk -u admin:<пароль> 'https://grafana.homelab.lan/api/search?query=raspisatr' | jq -r '.[].uid'`
- **THEN** первая команда возвращает `2` (`raspisatr-overview`, `raspisatr-webui`), а список uid содержит оба дашборда

### Requirement: Пины и офлайн-поставка Grafana Operator

Grafana Operator SHALL быть закреплён без `latest`: чарт
`grafana/grafana-operator` 5.26.0 в офлайн-наборе чартов и `docs/versions.md`,
образ `ghcr.io/grafana/grafana-operator:v5.26.0@sha256:...` в
`images/common/images.list`.

#### Scenario: Чарт и образ оператора закреплены
- **WHEN** выполняют `rg -n 'grafana-operator-5\.26\.0\.tgz' images/onprem/build.sh images/cloud/scripts/05-assets.sh docs/versions.md` и `rg -n 'ghcr.io/grafana/grafana-operator:v5\.26\.0@sha256:' images/common/images.list docs/versions.md`
- **THEN** обе команды находят совпадения во всех перечисленных файлах, а `rg -n 'grafana-operator:latest' images/ k8s/` совпадений не даёт (код `rg` `1`)

#### Scenario: Оператор запущен из офлайн-образа
- **WHEN** выполняют `kubectl -n monitoring get deploy grafana-operator -o jsonpath='{.spec.template.spec.containers[0].image}'` и `kubectl -n monitoring get pods -l app.kubernetes.io/name=grafana-operator --no-headers`
- **THEN** образ — `ghcr.io/grafana/grafana-operator:v5.26.0@sha256:...`, под в
  состоянии `Running` и `Ready 1/1`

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

### Requirement: LAN-доступ к интерфейсу Alertmanager

Интерфейс Alertmanager SHALL быть доступен из LAN по адресу
`https://alertmanager.homelab.lan` на LB-IP `192.168.88.212` (общий с Grafana) с
сертификатом `homelab-ca`; HTTP :80 SHALL редиректить на HTTPS (301); в WAN
Alertmanager SHALL не публиковаться (dst-nat на MikroTik для `.212`
не настраивается).

#### Scenario: UI и API Alertmanager отвечают из LAN

- **WHEN** из LAN выполняют
  `curl -sk -o /dev/null -w '%{http_code}' --resolve alertmanager.homelab.lan:443:192.168.88.212 https://alertmanager.homelab.lan/`
  и `curl -sk -o /dev/null -w '%{http_code}' --resolve alertmanager.homelab.lan:443:192.168.88.212 https://alertmanager.homelab.lan/api/v2/status`
- **THEN** обе команды печатают `200`, а `getent hosts alertmanager.homelab.lan`
  на ноде указывает на `192.168.88.212`

#### Scenario: Сертификат выдан лабораторным CA

- **WHEN** выполняют
  `echo | openssl s_client -connect 192.168.88.212:443 -servername alertmanager.homelab.lan 2>/dev/null | openssl x509 -noout -subject -issuer`
- **THEN** `subject` содержит `CN=alertmanager.homelab.lan`, а `issuer` — `CN=homelab-ca`

#### Scenario: HTTP перенаправляется на HTTPS

- **WHEN** выполняют
  `curl -s -o /dev/null -w '%{http_code} %{redirect_url}' --resolve alertmanager.homelab.lan:80:192.168.88.212 http://alertmanager.homelab.lan/`
- **THEN** ответ начинается с `301`, а `redirect_url` — `https://alertmanager.homelab.lan:443/`

#### Scenario: Alertmanager недоступен из WAN и по чужому Host

- **WHEN** запрашивают Gateway с чужим Host
  (`curl -sk -o /dev/null -w '%{http_code}' --resolve alertmanager.homelab.lan:443:192.168.88.212 https://alertmanager.homelab.lan/ -H 'Host: чужой.example'`)
  и проверяют доступ из WAN (на MikroTik нет dst-nat на `.212`)
- **THEN** запрос с чужим Host возвращает `400` (не `200`), а соединение из WAN
  к `.212:443` не устанавливается (timeout)

### Requirement: Единый LB-IP для LAN-входов мониторинга

LAN-входы Grafana и Alertmanager SHALL обслуживаться одним Cilium Gateway
(`monitoring-gateway`) на одном LB-IP `192.168.88.212` с маршрутизацией по
hostname/SNI и раздельными TLS-сертификатами; отдельные LB-IP для них SHALL не
выделяться.

#### Scenario: Оба hostname отвечают на одном адресе

- **WHEN** выполняют
  `kubectl -n monitoring get gateway monitoring-gateway -o jsonpath='{.status.addresses[0].value}'`
  и запрашивают оба hostname через `--resolve <host>:443:192.168.88.212`
  (`grafana.homelab.lan/login`, `alertmanager.homelab.lan/`)
- **THEN** Gateway имеет адрес `192.168.88.212`, оба запроса возвращают `200`, а
  `kubectl -n monitoring get httproute` показывает `Accepted=True`
  `ResolvedRefs=True` у `grafana`, `alertmanager` и обоих редиректов

#### Scenario: Отдельный LB-IP для Alertmanager не выделен

- **WHEN** выполняют
  `kubectl get gateway -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,ADDR:.status.addresses[0].value'`
  и
  `kubectl get svc -A -o json | jq -r '.items[]|select(.status.loadBalancer.ingress[0].ip=="192.168.88.213")|"\(.metadata.namespace)/\(.metadata.name)"'`
- **THEN** Gateway `monitoring`/`monitoring-gateway` имеет адрес `192.168.88.212` и
  обслуживает оба hostname, а `.213` занят только `argocd`/`argocd-gateway` (по
  `docs/plan.md`); отдельного LB-IP/Gateway для Alertmanager нет, HTTPRoute
  `monitoring/alertmanager` и `monitoring/alertmanager-http-redirect` привязаны
  только к `monitoring-gateway`.

### Requirement: Доставка алертов не меняется

Публикация интерфейса Alertmanager SHALL не менять конфигурацию Alertmanager и
доставку алертов.

#### Scenario: Алёрты продолжают доходить до Alertmanager

- **WHEN** применяют тестовое правило `ObservabilitySmokeTestAlert` из README и
  через ~60–90 с запрашивают
  `curl -s --resolve alertmanager.homelab.lan:443:192.168.88.212 https://alertmanager.homelab.lan/api/v2/alerts`
- **THEN** в ответе есть алерт с `alertname=ObservabilitySmokeTestAlert`, а
  `alertmanager_notifications_failed_total` отсутствует

### Requirement: OTLP-логи приложений доставляются в Loki с меткой потока

Логи, присланные приложением по OTLP gRPC напрямую в `otel-gateway` без
resource-атрибутов `namespace`/`pod`/`container`/`node`, SHALL сохраняться в
Loki в потоке с меткой `namespace="otlp-direct"`, а не отбрасываться. Логи
`otel-agent` SHALL сохранять реальные метки `namespace`, `pod`, `container`,
`node` без подмены на `otlp-direct`.

#### Scenario: Лог приложения без меток namespace/pod/container/node принят Loki

- **WHEN** отправитель через gRPC `otel-gateway.monitoring.svc:4317`
  (`opentelemetry/proto/collector/logs/v1/logs_service.proto`, `Export`) шлёт
  запись лога с resource-атрибутом `service.name="bot-max"` и без
  `namespace`/`pod`/`container`/`node`, затем в течение 60 с выполняют
  `curl -sG 'http://localhost:3100/loki/api/v1/query_range' --data-urlencode
  'query={namespace="otlp-direct"}' --data-urlencode 'limit=5'`
  (порт-форвард `svc/loki 3100:3100`)
- **THEN** ответ `status: success` содержит записи лога, а
  `kubectl -n monitoring logs deploy/otel-gateway-collector --since=10m` не
  содержит `at least one label pair is required per stream` и
  `dropped_items` от `otlp_http/loki`

#### Scenario: Логи подов от otel-agent сохраняют реальные метки

- **WHEN** выполняют
  `curl -sG 'http://localhost:3100/loki/api/v1/query_range' --data-urlencode
  'query={namespace="monitoring",container="vmstorage"}' --data-urlencode
  'limit=1'` (порт-форвард `svc/loki 3100:3100`)
- **THEN** ответ `status: success` содержит записи с метками `namespace`,
  `pod`, `container`, `node`, а `curl -s
  'http://localhost:3100/loki/api/v1/series' --data-urlencode
  'match[]={namespace="otlp-direct"}' --data-urlencode
  'start=1'` не содержит серий от `monitoring`-подов (значение метки — только
  `otlp-direct` при отсутствии `namespace` у отправителя)

## MODIFIED Requirements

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

## ADDED Requirements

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

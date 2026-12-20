# Spec Delta

## ADDED Requirements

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
`HubbleHTTP5xxRateHigh` и доставлять сработавшие алерты через Alertmanager в
Telegram; при штатной работе кластера активных алертов Hubble MUST NOT быть.

#### Scenario: Правила Hubble загружены в VMAlert

- **WHEN** выполняют `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080` и `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] | select(.name=="hubble.rules") | .rules[].name' | sort`
- **THEN** вывод содержит ровно пять строк: `HubbleDNSFailureRateHigh`, `HubbleDropRateHigh`, `HubbleHTTP5xxRateHigh`, `HubbleMetricsAbsent`, `HubbleMetricsTargetDown`

#### Scenario: Тестовый алерт по метрике Hubble доходит до Telegram

- **WHEN** применяют тестовое правило из README с `expr: sum(hubble_flows_processed_total) * 0 + 1`, ждут 2–3 минуты и выполняют `kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-alertmanager 9093:9093` и `curl -s localhost:9093/api/v2/alerts | jq -r '.[].labels.alertname' | sort -u`
- **THEN** в списке есть `HubblePipelineTest`, сообщение с ним пришло в чат дежурного Telegram, после проверки тестовое правило удалено

#### Scenario: В штатной работе алертов Hubble нет

- **WHEN** выполняют `curl -sk 'https://alertmanager.homelab.lan/api/v2/alerts?active=true' | jq -r '.[].labels.alertname' | rg '^Hubble'`
- **THEN** вывод пустой (код `rg` `1`), активных алертов Hubble нет

### Requirement: Дашборды Hubble в Grafana

ConfigMap'ы дашбордов Hubble (`hubble-dashboard`, `hubble-dns-namespace`,
`hubble-l7-http-metrics-by-workload`, `hubble-network-overview-namespace`) SHALL
иметь метку `grafana_dashboard=1` и обнаруживаться sidecar'ом Grafana без
ручного импорта.

#### Scenario: ConfigMap'ы дашбордов созданы

- **WHEN** выполняют `kubectl -n monitoring get cm -l grafana_dashboard=1 --no-headers | rg -c '^hubble-'`
- **THEN** вывод `4`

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

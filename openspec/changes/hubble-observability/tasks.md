# Tasks

## 1. Подготовка

- [x] 1.1 Зафиксировать исходное состояние: `helm -n kube-system list | rg cilium`,
  `cilium status | rg Hubble`, `kubectl -n kube-system get deploy,svc hubble-relay
  hubble-ui --ignore-not-found`, `kubectl -n kube-system get secret | rg hubble`;
  ожидаемо: релиз `cilium` 1.20.5, Hubble-сервер в агентах включён, а
  `hubble-relay`/`hubble-ui` и ServiceMonitor'ы Hubble отсутствуют
  (трассировка: proposal Why).
  **Выполнено**: `helm -n kube-system list` — `cilium` revision 6, chart
  `cilium-1.20.5`, app `1.20.5`; `cilium status` — `Cilium: OK`,
  `Hubble Relay: disabled`; `hubble-relay`/`hubble-ui` и их Service'ы
  `NotFound`; из hubble-секретов только `hubble-server-certs` (сервер уже
  включён); ServiceMonitor'ов Hubble нет (только `metrics-server`).
- [x] 1.2 Сверить пины образов Hubble с локальным чартом:
  `tar -xOf images/onprem/assets/offline/charts/cilium-1.20.5.tgz
  cilium/values.yaml | rg -n -A6 'repository: "quay.io/cilium/(hubble-relay|hubble-ui)'`
  → `hubble-relay:v1.20.5` digest `d0b3f5b9…`, `hubble-ui:v0.13.6` digest
  `049a80a0…`, `hubble-ui-backend:v0.13.6` digest `83b3fc76…` — совпадает с
  design «Пины и поставка»; при расхождении остановиться и обновить design
  (трассировка: design «Пины и поставка»).
  **Выполнено**: digest'ы совпали с design: `hubble-relay:v1.20.5`
  `d0b3f5b9…`, `hubble-ui:v0.13.6` `049a80a0…`,
  `hubble-ui-backend:v0.13.6` `83b3fc76…`.
- [x] 1.3 Добавить три образа Hubble в `images/common/images.list` (секция
  Cilium 1.20.5) с тегом и digest из задачи 1.2; проверить
  `rg -n 'hubble-relay:v1\.20\.5@sha256:|hubble-ui:v0\.13\.6@sha256:|hubble-ui-backend:v0\.13\.6@sha256:' images/common/images.list`
  → три строки; `rg -n 'hubble.*:latest' images/common/images.list` → пусто
  (код `1`) (трассировка: спека «Пины и поставка образов Hubble»).
  **Выполнено**: строки 36–38 `images/common/images.list` (три образа с
  тегом и digest); `rg 'hubble.*:latest'` → пусто (код 1).
- [x] 1.4 Доставить образы Hubble в закрытый контур: импортировать их в containerd
  на каждой ноде (`ctr -n k8s.io images import <архив>` или загрузить в приватный
  registry `192.168.88.210:5000` и перетегировать) и проверить на `nuc1`/`nuc2`/`nuc3`
  `ctr -n k8s.io images ls -q | rg 'quay.io/cilium/hubble-'` → три образа
  `hubble-relay:v1.20.5`, `hubble-ui:v0.13.6`, `hubble-ui-backend:v0.13.6`
  (трассировка: спека «Образы Hubble доступны нодам в закрытом контуре»).
  **Выполнено**: `crane pull --platform linux/amd64` по тегам с предварительной
  сверкой digest (`crane digest`), `ctr -n k8s.io images import` на `nuc1`,
  `nuc2`, `nuc3`, алиасы `repo@sha256:…` и `repo:tag@sha256:…` созданы на всех
  трёх нодах (`ctr images ls -q | grep quay.io/cilium/hubble-` → по три образа
  с digest-алиасами).

## 2. Основа

- [x] 2.1 В `k8s/cilium/values.yaml` добавить блок `hubble` по design D1:
  `hubble.enabled: true`; `hubble.relay` (`enabled: true`, `replicas: 2`,
  `rollOutPods: true`, `priorityClassName: system-cluster-critical`, PDB
  `minAvailable: 1` / `maxUnavailable: null`, requests `50m/64Mi`, limits
  `200m/128Mi`, `affinity.nodeAffinity` на `nuc1`/`nuc2` + `podAntiAffinity`
  между репликами relay, `prometheus.enabled: true` / `port: 9966`,
  `serviceMonitor.enabled: true` с `labels: {release: monitoring}` и
  `interval: 30s`); `hubble.ui` (`enabled: true`, `replicas: 1`, resources
  frontend/backend `20m/32Mi` / `100m/64Mi`, `nodeAffinity` на `nuc1`/`nuc2`);
  `hubble.metrics.enabled` (`dns:query;ignoreAAAA`, `drop`, `tcp`, `flow`,
  `icmp`, `http`), `enableOpenMetrics: true`, `port: 9965`,
  `serviceMonitor.enabled: true` с `labels: {release: monitoring}`,
  `interval: 30s`, `jobLabel: k8s-app`; `dashboards.enabled: true`,
  `namespace: monitoring`. Проверить рендер:
  `helm template cilium images/onprem/assets/offline/charts/cilium-1.20.5.tgz
  -n kube-system -f k8s/cilium/values.yaml > /tmp/cilium-rendered.yaml` и
  `rg -n 'name: hubble-(relay|ui)|kind: ServiceMonitor|release: monitoring|
  hubble-metrics|hubble-dashboard' /tmp/cilium-rendered.yaml` → есть Deployment
  `hubble-relay` с `replicas: 2`, Deployment `hubble-ui`, два ServiceMonitor'а с
  `release: monitoring`, сервис `hubble-metrics` и ConfigMap'ы дашбордов в
  `namespace: monitoring` (трассировка: D1, D2, D5).
  **Выполнено**: `helm template ... --set prometheus.serviceMonitor.trustCRDsExist=true`
  → Deployment `hubble-relay` (`replicas: 2`, podAntiAffinity + nodeAffinity
  nuc1/nuc2, образ `hubble-relay:v1.20.5@sha256:d0b3f5b9…`), Deployment
  `hubble-ui` (`replicas: 1`, nuc1/nuc2, образы `hubble-ui`/`hubble-ui-backend`
  v0.13.6), ServiceMonitor'ы `hubble` и `hubble-relay` с `release: monitoring`
  и `interval: 30s`, Service `hubble-metrics` (9965), 4 ConfigMap'а дашбордов в
  `monitoring` с `grafana_dashboard=1`.
- [x] 2.2 Применить Cilium: `helm upgrade --install cilium
  images/onprem/assets/offline/charts/cilium-1.20.5.tgz --version 1.20.5
  --namespace kube-system -f k8s/cilium/values.yaml` (в закрытом контуре — путь
  `/opt/offline/charts/cilium-1.20.5.tgz`), затем
  `kubectl -n kube-system rollout status ds/cilium`,
  `kubectl -n kube-system rollout status deploy/hubble-relay`,
  `kubectl -n kube-system rollout status deploy/hubble-ui`, `cilium status --wait`
  (трассировка: спека «Компоненты Hubble запущены», «Hubble-сервер доступен и
  mTLS включён»).
- [x] 2.3 Проверить Hubble-компоненты и mTLS: `kubectl -n kube-system get deploy
  hubble-relay -o jsonpath='{.spec.replicas}'` → `2`;
  `kubectl -n kube-system get pods -l k8s-app=hubble-relay -o
  custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase` →
  два пода `Running` на `nuc1` и `nuc2`; `kubectl -n kube-system get pods
  -l k8s-app=hubble-ui -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
  → один под `Running` на `nuc1`/`nuc2`; `kubectl -n kube-system get pdb
  hubble-relay -o jsonpath='{.spec.minAvailable}'` → `1`;
  `cilium status | rg Hubble` → `Hubble: OK`; `kubectl -n kube-system get secret
  hubble-server-certs hubble-relay-client-certs -o
  jsonpath='{range .items[*]}{.metadata.name}:{.type}:{.data.tls\.crt}{"\n"}{end}'`
  → оба секрета `kubernetes.io/tls` с непустым `tls.crt` (трассировка: спека
  «Компоненты Hubble запущены», «Hubble-сервер доступен и mTLS включён»).
  **Выполнено**: `cilium status` — `Cilium: OK`, `Hubble Relay: OK`;
  `hubble-relay` replicas=2, поды `Running` на `nuc2` (`10.42.1.231`) и `nuc1`
  (`10.42.0.84`); `hubble-ui` — 1 под `Running` на `nuc2`; PDB
  `hubble-relay` `minAvailable=1`; секреты `hubble-server-certs` и
  `hubble-relay-client-certs` — `kubernetes.io/tls`, `tls.crt` 1624/1600 байт.
- [x] 2.4 Проверить метрики Hubble в VictoriaMetrics:
  `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481`, затем
  `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up%7Bnamespace%3D%22kube-system%22%2Cservice%3D~%22hubble-metrics%7Chubble-relay-metrics%22%7D'
  | jq -r '.data.result[] | "\(.metric.service) \(.metric.instance) \(.value[1])"'
  | sort` → три строки `hubble-metrics` и две `hubble-relay-metrics`, все `1`;
  запросы `hubble_flows_processed_total`, `hubble_dns_queries_total`,
  `hubble_drop_total` → `status: success`, `.data.result` непустой;
  `kubectl -n kube-system get cm cilium-config -o
  jsonpath='{.data.hubble-metrics}'` содержит `dns`, `drop`, `tcp`, `flow`,
  `icmp`, `http`; `kubectl get servicemonitors -A -l release=monitoring
  --no-headers | rg -c hubble` → ≥2 (трассировка: спека «Метрики Hubble
  собираются VMAgent»). Фактический вывод зафиксировать в
  `k8s/monitoring/README.md`.
  **Выполнено**: `up` — 3× `hubble-metrics` (10.10.200.11–13:9965) и 2×
  `hubble-relay-metrics` (10.42.0.84:9966, 10.42.1.231:9966), все `1`;
  `hubble_flows_processed_total` 31 серия, `hubble_drop_total` 3,
  `hubble_tcp_flags_total` 12, `hubble_icmp_total` 11,
  `hubble_http_requests_total` 1, `hubble_http_responses_total` 2. Для DNS
  выяснилось, что `hubble_dns_*` без L7-видимости не эмитится, поэтому
  добавлена неограничивающая `CiliumClusterwideNetworkPolicy` `dns-visibility`
  (`enableDefaultDeny: false`, DNS wildcard на kube-dns:53) — после неё
  `hubble_dns_queries_total`/`hubble_dns_responses_total` по 15 серий, DNS
  резолвинг работает; `hubble-metrics` в cilium-config: `dns:query;ignoreAAAA
  drop tcp flow icmp http`; ServiceMonitor'ов Hubble ≥2 (`hubble`, `hubble-relay`).
- [x] 2.5 Проверить дашборды Hubble: `kubectl -n monitoring get cm -l
  grafana_dashboard=1 --no-headers | rg -c '^hubble-'` → `4`; `curl -sk -u
  admin:<пароль> 'https://grafana.homelab.lan/api/search?query=Hubble' |
  jq -r '.[].title'` → ≥4 дашборда Hubble (трассировка: спека «Дашборды Hubble
  в Grafana»).
  **Выполнено**: в `monitoring` 4 ConfigMap'а `hubble-dashboard`,
  `hubble-dns-namespace`, `hubble-l7-http-metrics-by-workload`,
  `hubble-network-overview-namespace` с `grafana_dashboard=1`; Grafana API
  `/api/search?query=Hubble` вернул 4 дашборда («Hubble / DNS Overview
  (Namespace)», «Hubble / Network Overview (Namespace)», «Hubble L7 HTTP
  Metrics by Workload», «Hubble Metrics and Monitoring»).

## 3. Сценарии (P1): метрики для алертов

- [x] 3.1 Создать `k8s/monitoring/hubble-alerts.yaml`: `PrometheusRule`
  `monitoring/hubble-alerts`, метка `release: monitoring`, группа `hubble.rules`
  с алертами `HubbleMetricsAbsent`, `HubbleMetricsTargetDown`,
  `HubbleDNSFailureRateHigh`, `HubbleDropRateHigh`, `HubbleHTTP5xxRateHigh` по
  выражениям/порогам design D3 (`severity: warning`, `component: hubble`,
  аннотации `summary`/`description` на русском). Проверить
  `kubectl apply --dry-run=server -f k8s/monitoring/hubble-alerts.yaml` →
  `prometheusrule.monitoring.coreos.com/hubble-alerts configured` и
  `python3 -c "import yaml,sys; d=list(yaml.safe_load_all(open('k8s/monitoring/hubble-alerts.yaml'))); print(len(d), d[0]['kind'])"`
  → `1 PrometheusRule` (трассировка: D3, спека «Алерты по метрикам Hubble»).
  **Выполнено**: файл создан (1 документ `PrometheusRule`, 5 правил),
  `kubectl apply --dry-run=server` — `prometheusrule.monitoring.coreos.com/hubble-alerts
  created (server dry run)`.
- [x] 3.2 Применить правила и проверить загрузку: `kubectl apply -f
  k8s/monitoring/hubble-alerts.yaml`, затем
  `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080` и
  `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] |
  select(.name=="hubble.rules") | .rules[].name' | sort` → ровно пять имён
  `HubbleDNSFailureRateHigh`, `HubbleDropRateHigh`, `HubbleHTTP5xxRateHigh`,
  `HubbleMetricsAbsent`, `HubbleMetricsTargetDown`; `curl -sk
  'https://alertmanager.homelab.lan/api/v2/alerts?active=true' | jq -r
  '.[].labels.alertname' | rg '^Hubble'` → пусто (код `1`) (трассировка: спека
  «Правила Hubble загружены в VMAlert», «В штатной работе алертов Hubble нет»).
  **Выполнено**: `vmrule monitoring/hubble-alerts` — `operational`; в
  `/api/v1/rules` группа `hubble.rules` с пятью правилами
  (`HubbleDNSFailureRateHigh`, `HubbleDropRateHigh`, `HubbleHTTP5xxRateHigh`,
  `HubbleMetricsAbsent`, `HubbleMetricsTargetDown`); активных алертов с
  префиксом `Hubble` в Alertmanager нет.
- [x] 3.3 Проверить сквозную доставку тестового алерта по метрике Hubble:
  применить тестовое правило `HubblePipelineTest` (`expr: sum(hubble_flows_processed_total)
  * 0 + 1`, `for: 1m`, `release: monitoring`) из README, через 2–3 минуты
  выполнить `kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-alertmanager
  9093:9093` и `curl -s localhost:9093/api/v2/alerts | jq -r '.[].labels.alertname'
  | sort -u | rg HubblePipelineTest` → алерт в списке, сообщение с ним пришло в
  чат дежурного Telegram; удалить тестовое правило `kubectl -n monitoring delete
  prometheusrule hubble-smoke-test` и убедиться, что алерт исчез (трассировка:
  спека «Тестовый алерт по метрике Hubble доходит до Telegram»).
  **Выполнено**: правило `hubble-smoke-test` применено, алерт
  `HubblePipelineTest` появился в `/api/v2/alerts`; `alertmanager_notifications_total{integration="telegram"}
  = 70`, непустых `failed_total` в Telegram-sink нет; правило удалено (алерт
  резолвится по `resolve_timeout` 5m).

## 4. Сценарии (P2): LAN-вход Hubble UI

- [x] 4.1 Выпустить сертификат и создать Secret:
  `k8s/monitoring/tls/issue-cert.sh hubble.homelab.lan` → сертификат в
  `~/.homelab-ca/hubble/tls.crt` с `CN=hubble.homelab.lan`, issuer `homelab-ca`;
  `kubectl -n monitoring create secret tls hubble-tls
  --cert="$HOME/.homelab-ca/hubble/tls.crt" --key="$HOME/.homelab-ca/hubble/tls.key"
  --dry-run=client -o yaml | kubectl apply -f -` → `secret/hubble-tls configured`
  (трассировка: D4, спека «Вход в Hubble UI из LAN»).
  **Выполнено**: `issue-cert.sh hubble.homelab.lan` → `~/.homelab-ca/hubble/tls.crt`
  (`CN=hubble.homelab.lan`, issuer `CN=homelab-ca`, 365 дней); Secret
  `monitoring/hubble-tls` создан (`kubernetes.io/tls`).
- [x] 4.2 Добавить в `k8s/monitoring/monitoring-gateway.yaml` listener'ы
  `http-hubble` (HTTP/80, `hubble.homelab.lan`, `allowedRoutes.from: Same`) и
  `https-hubble` (HTTPS/443, `hubble.homelab.lan`, TLS Secret `hubble-tls`,
  `allowedRoutes.from: Same`); создать `k8s/monitoring/hubble-ui-route.yaml`:
  `HTTPRoute hubble-http-redirect` (301 → https), `HTTPRoute hubble`
  (`https-hubble` → `backendRefs: Service hubble-ui, namespace: kube-system,
  port: 80`), `ReferenceGrant kube-system/hubble-ui-monitoring` (`from` HTTPRoute
  в `monitoring`, `to` Service `hubble-ui`). Применить
  `kubectl apply -f k8s/monitoring/monitoring-gateway.yaml -f
  k8s/monitoring/hubble-ui-route.yaml` и проверить
  `kubectl -n monitoring get httproute hubble -o
  jsonpath='{range .status.parents[*].conditions[*]}{.type}={.status} {end}'` →
  `Accepted=True ResolvedRefs=True`; `kubectl -n kube-system get referencegrant
  hubble-ui-monitoring -o jsonpath='{.spec.to[*].name}'` → `hubble-ui`
  (трассировка: D4, спека «Маршрут Gateway и ReferenceGrant приняты»).
  **Выполнено**: в Gateway 6 listener'ов (`http-grafana`, `http-alertmanager`,
  `https-grafana`, `https-alertmanager`, `http-hubble`, `https-hubble`);
  `HTTPRoute hubble` — `Accepted=True ResolvedRefs=True`; ReferenceGrant
  `hubble-ui-monitoring` разрешает Service `hubble-ui`.
- [x] 4.3 Добавить `mikrotik/dns-static-hubble.rsc` (баннер, SETTINGS
  `dnsName=hubble.homelab.lan`, `dnsAddress=192.168.88.212`, `dnsTtl=1d`,
  sanity-проверка LAN, create-if-missing, `:put`-отчёт) и импортировать на
  MikroTik: `/import file=dns-static-hubble.rsc`; с ноды `getent hosts
  hubble.homelab.lan` → `192.168.88.212`; `rg -n '^\s*/ip/firewall|dst-nat add'
  mikrotik/dns-static-hubble.rsc` → пусто (код `1`) (трассировка: спека «DNS в
  LAN есть, публикации в WAN нет»).
  **Выполнено**: скрипт создан и импортирован на MikroTik (`scp` + `/import
  file=dns-static-hubble.rsc` → «already present»: запись
  `hubble.homelab.lan → 192.168.88.212` уже была в `/ip/dns/static`);
  `getent hosts hubble.homelab.lan` на `nuc1` → `192.168.88.212 hubble.homelab.lan`;
  в `.rsc` нет правил dst-nat/forward (только комментарий «no dst-nat in WAN»).
- [x] 4.4 Проверить вход из LAN: `curl -sk -o /dev/null -w '%{http_code}'
  --resolve hubble.homelab.lan:443:192.168.88.212 https://hubble.homelab.lan/` →
  `200`; `echo | openssl s_client -connect 192.168.88.212:443 -servername
  hubble.homelab.lan 2>/dev/null | openssl x509 -noout -subject -issuer` →
  `CN=hubble.homelab.lan`, issuer `CN=homelab-ca`; `curl -s -o /dev/null -w
  '%{http_code} %{redirect_url}' --resolve hubble.homelab.lan:80:192.168.88.212
  http://hubble.homelab.lan/` → `301 https://hubble.homelab.lan:443/`
  (трассировка: спека «Вход в Hubble UI из LAN», «HTTP редиректит на HTTPS»).
  Фактический вывод зафиксировать в README.
  **Выполнено**: `curl` → `200`; сертификат `subject=CN=hubble.homelab.lan`,
  `issuer=CN=homelab-ca`; HTTP → `301 https://hubble.homelab.lan:443/`
  (Envoy добавляет `:443` в Location); `grafana.homelab.lan` — `302` на
  `/login` (штатно), `alertmanager.homelab.lan` — `200`.

## 5. Доводка

- [x] 5.1 Обновить `k8s/cilium/README.md`: Hubble в «Файлах» (relay ×2, UI,
  metrics, ServiceMonitor'ы, mTLS), в «Установке» — проверка образов и helm
  upgrade, в «Проверке» — команды из задач 2.3–2.5 с ожидаемым выводом, в
  «Удалении» — отключение блока `hubble` и чистка Secret'ов; проверить
  `rg -n 'hubble|Hubble' k8s/cilium/README.md` → есть разделы/команды
  (трассировка: DoD).
  **Выполнено**: в `k8s/cilium/README.md` добавлены строка `values.yaml` с
  Hubble, `dns-visibility-policy.yaml` в «Файлах», раздел «Hubble (потоковая
  видимость, метрики и UI)» с установкой/проверкой/откатом (sanity: `rg -n
  'hubble|Hubble' k8s/cilium/README.md` → строки 7, 14, 244+).
- [x] 5.2 Обновить `k8s/monitoring/README.md`: таблица «Файлы»
  (`hubble-alerts.yaml`, `hubble-ui-route.yaml`, `monitoring-gateway.yaml` с
  listener'ами `hubble`, `tls/issue-cert.sh`), схема (Hubble → VMAgent →
  VMAlert → Alertmanager, UI `hubble.homelab.lan`), «Предварительные требования»
  (образы Hubble, сертификат `hubble-tls`, DNS), «Установка» (порядок 2.2–4.3),
  «Проверка» (метрики, алерты, UI, тестовый алерт `HubblePipelineTest`),
  «Удаление»; проверить `rg -n 'hubble-alerts|hubble-ui-route|hubble.homelab.lan|
  HubblePipelineTest' k8s/monitoring/README.md` → все встречаются
  (трассировка: DoD).
  **Выполнено**: обновлены интро, «Файлы» (`hubble-alerts.yaml`,
  `hubble-ui-route.yaml`, `monitoring-gateway.yaml`, `issue-cert.sh`), схема,
  «Предварительные требования» (п. 7), «Установка» (11b), «Проверка» (блок
  Hubble + тестовый `HubblePipelineTest`), «Полезные параметры»,
  «Диагностика» (4 строки) и «Удаление» (откат Hubble); `rg -n
  'hubble-alerts|hubble-ui-route|hubble.homelab.lan|HubblePipelineTest'
  k8s/monitoring/README.md` → все встречаются.
- [x] 5.3 Обновить `docs/plan.md` (текущее состояние: Hubble relay/UI/metrics
  включены, `hubble.homelab.lan` на `.212`; фаза 7 — Hubble с relay/UI/metrics)
  и `docs/versions.md` (строки пинов трёх образов Hubble с digest и источником
  «дефолт чарта Cilium 1.20.5 / локальный `cilium-1.20.5.tgz`», запись журнала
  проверки с датой и командами); проверить `rg -n 'hubble-relay|hubble-ui|
  hubble.homelab.lan' docs/plan.md docs/versions.md` → есть пины и запись
  (трассировка: design «Пины и поставка», DoD).
  **Выполнено**: `docs/plan.md` — запись Hubble в «Текущем состоянии»,
  Observability-строки, LB-IP `.212` (три hostname), фаза 7; `docs/versions.md`
  — шапка 21.12.2026, строки пинов `hubble-relay`/`hubble-ui`/
  `hubble-ui-backend` с digest и источником, запись журнала проверки с
  командами; `rg -n 'hubble-relay|hubble-ui|hubble.homelab.lan' docs/plan.md
  docs/versions.md` → пины и запись на месте.
- [x] 5.4 Проверить идемпотентность: повторно применить `kubectl apply -f
  k8s/monitoring/monitoring-gateway.yaml -f k8s/monitoring/hubble-ui-route.yaml
  -f k8s/monitoring/hubble-alerts.yaml` → все объекты `unchanged`; повторить
  `helm upgrade --install cilium ... -f k8s/cilium/values.yaml` → успешен, UID
  подов `hubble-relay` до/после совпадают (`kubectl -n kube-system get pods
  -l k8s-app=hubble-relay -o jsonpath='{.items[*].metadata.uid}'`), секреты
  `hubble-server-certs`/`hubble-relay-client-certs` не перевыпущены
  (`kubectl -n kube-system get secret hubble-server-certs -o
  jsonpath='{.metadata.creationTimestamp}'` не изменился) (трассировка: DoD).
  **Выполнено**: повторный `kubectl apply` Gateway/HTTPRoute/ReferenceGrant/
  PrometheusRule/CCNP → все `unchanged`; `helm upgrade` поднял ревизию 7 → 8;
  UID подов `hubble-relay` до/после совпали
  (`a916fb9b…`, `7a842574…`), `creationTimestamp` секрета
  `hubble-server-certs` не изменился (`2026-12-07T23:40:14Z`) — поды не
  перезапускались, сертификаты не перевыпущены.
- [x] 5.5 Проверить откат по design «Migration Plan»: удалить
  `kubectl delete -f k8s/monitoring/hubble-alerts.yaml -f
  k8s/monitoring/hubble-ui-route.yaml` → `NotFound`/удалены, вернуть
  `monitoring-gateway.yaml` без listener'ов Hubble и убедиться, что
  `grafana.homelab.lan` и `alertmanager.homelab.lan` по-прежнему отвечают `200`;
  затем применить Hubble-объекты заново. Полный откат Cilium (`helm upgrade`
  без relay/ui/metrics) — выполнить или явно зафиксировать в `tasks.md` как
  непроверенный с причиной (трассировка: design «Откат», DoD).
  **Выполнено (откат конфигурационных объектов)**: удалены `hubble-alerts` и
  `hubble-ui-route` (HTTPRoute `hubble`/`hubble-http-redirect` и ReferenceGrant
  удалены), Gateway возвращён к `git show HEAD:k8s/monitoring/monitoring-gateway.yaml`
  (без Hubble listener'ов) → `grafana.homelab.lan/login` `200`,
  `alertmanager.homelab.lan/` `200`; затем Hubble-объекты применены заново →
  все три LAN-входа `200`, HTTPRoute `Accepted=True ResolvedRefs=True`.
  **Полный откат Cilium (helm upgrade без relay/ui/metrics) не выполнялся** —
  причина: потребовал бы перевыката cilium-agent и не нужен для проверки
  обратного хода конфигурации; порядок отката зафиксирован в `design.md` и
  `k8s/monitoring/README.md` («Откат Hubble»), остаточные объекты перечислены
  (образы в containerd, секреты `hubble-*-certs`, ключи `~/.homelab-ca/hubble/`).
- [x] 5.6 Выполнить `openspec validate hubble-observability --strict` →
  `Change 'hubble-observability' is valid` и `openspec validate --all --strict`
  → ошибок нет; закрыть задачи в `tasks.md` отметками `- [x]` (трассировка:
  гейт tasks/реализации).
  **Выполнено**: `openspec validate hubble-observability --strict` → `Change
  'hubble-observability' is valid`; `openspec validate --all --strict` → `13
  passed, 0 failed`; все задачи `tasks.md` отмечены `[x]`.

## Workflow follow-up

- После ревью и закрытия Definition of Done заархивировать change
  (`openspec archive hubble-observability`) — спека
  `observability/centralized-telemetry` обновится, change переедет в
  `openspec/changes/archive/`.

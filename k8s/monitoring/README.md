# Monitoring — централизованные метрики, логи и трейсы (VictoriaMetrics + OpenTelemetry + Grafana)

Единый контур наблюдаемости лаборатории в namespace `monitoring`:
**VictoriaMetrics** (`VMCluster` `metrics`, `VMAgent` `scraper`, `VMAlert`
`ruler` через оператор `victoria-metrics-operator` 0.69.0 / v0.76.0) —
хранение, сбор и оценка правил алертов; **kube-prometheus-stack** 96.8.1 без
Prometheus и Grafana (`prometheus.enabled: false`, `grafana.enabled: false`) —
Alertmanager (2 реплики), CRD `ServiceMonitor`/`PrometheusRule`, node-exporter,
kube-state-metrics, prometheus-operator, а сам экземпляр **Grafana** 13.4.0,
его datasource'ы и дашборды — через **Grafana Operator** 5.26.0 (CRD
`Grafana`, `GrafanaDatasource`, `GrafanaDashboard`; change
`grafana-operator`); **OpenTelemetry Collector** (агент логов и шлюз OTLP) +
**Loki** (логи) + **Tempo** (трейсы). Grafana доступна из LAN по
`https://grafana.homelab.lan` и интерфейс Alertmanager —
`https://alertmanager.homelab.lan`; оба LAN-входа — на одном LB-IP
`192.168.88.212` (единый Cilium Gateway `monitoring-gateway`, SNI/Host); в WAN
не публикуются. Change: `openspec/changes/alertmanager-lan-gateway/` (LAN-вход
Alertmanager на общем LB-IP с Grafana).
Change: `openspec/changes/centralized-observability/`,
`openspec/changes/alerting-fault-tolerance/` (замена Prometheus на
VictoriaMetrics и отказоустойчивость алертов),
`openspec/changes/tempo-stable-upgrade/` (Tempo переведён на стабильный чарт
`grafana-community/tempo` 3.2.2 / Tempo 3.1.2),
`openspec/changes/grafana-sso-keycloak/` (вход в Grafana через Keycloak OIDC:
роли по группам `k8s-admins` → Admin, `grafana-users` → Viewer, локальный
admin — break-glass).
**Hubble** (Cilium 1.20.5): relay ×2 + UI + метрики `dns/drop/tcp/flow/icmp/http`
→ VMAgent → VictoriaMetrics, правила алертов `hubble.rules` → VMAlert →
Alertmanager, UI — LAN `https://hubble.homelab.lan` на общем `.212`;
change `openspec/changes/hubble-observability/`.
Change `openspec/changes/grafana-operator/` — перевод Grafana на Grafana
Operator: `Grafana` CR (образ 13.4.0-distroless по дайджесту, PVC, OIDC,
break-glass admin), `GrafanaDatasource` CR (Prometheus → VMSelect, Loki, Tempo),
`GrafanaDashboard` CR (28 штатных + 4 Hubble + 3 кастомных), маршруты на
`grafana-service:3000`, офлайн-поставка оператора.

## Файлы

| Файл | Назначение |
|---|---|
| `namespace.yaml` | Namespace `monitoring` с меткой `priority.homelab.io/allow-high-priority=true` |
| `kube-prometheus-stack-values.yaml` | Values чарта `prometheus-community/kube-prometheus-stack` **96.8.1**: `prometheus.enabled: false`; `grafana.enabled: false` + `forceDeployDashboards`/`forceDeployDatasources` + `grafana.operator.*` (change `grafana-operator`: чарт рендерит 3 `GrafanaDatasource` CR — Prometheus → VMSelect, Loki, Tempo — и 28 `GrafanaDashboard` CR с `configMapRef` на свои ConfigMap; Alertmanager-datasource отключён — плагина нет в Grafana 13), Alertmanager 2 реплики (PVC 1Gi/реплика, anti-affinity; доставка алертов в Telegram через под-выход `tg-egress`: receiver `alerts` с `telegram_configs` и `http_config.proxy_url` на `tg-egress.tg-egress.svc.cluster.local:1080`, шаблон `telegram.bounded.message`, `Watchdog` → `null`; change `alertmanager-telegram-tg-egress`), авторизация control-plane ServiceMonitor'ов на `victoriametrics-scrape-token`, `kubeProxy.enabled: false`; `customRules` для `KubeNodePressure` (`for: 2m`, `severity: warning`) и `KubeNodeEviction` (`for: 1m`, `severity: warning`); `prometheus-node-exporter.priorityClassName: high-priority` (защита от первоочередного вытеснения на `nuc3`, change `nuc3-memory-rebalance-and-alerts`); RAPL (`permissionInitContainer.fixes.rapl: true` + pinned `busybox:1.38.0`), textfile-sidecar `textfile-collector` (Wi-Fi/NIC/BQL, цикл 30s, CPU limits 1000m — change `fix-monitoring-load-and-cpu-limits`), `extraArgs --collector.textfile.directory=/run/prometheus` (change `network-and-power-monitoring`) |
| `grafana-operator-values.yaml` | Values чарта `grafana/grafana-operator` **5.26.0** (app v5.26.0): `namespaceScope: false`, `watchNamespaces: "monitoring,dev-raspisatr"` (в `dev-raspisatr` — `GrafanaDashboard` CR дашбордов raspisatr, `allowCrossNamespaceImport: true`, их манифесты в репозитории raspisatr), CRD из `crds/` (immutable), образ оператора по тегу+дайджесту, `serviceMonitor.enabled: true` (метка `release: monitoring`), requests 50m/96Mi, limits 200m/256Mi (change `grafana-operator`) |
| `grafana.yaml` | `Grafana` CR `monitoring/grafana` (change `grafana-operator`, design D2): образ `docker.io/grafana/grafana:13.4.0-distroless@sha256:…`, `grafana.ini` (`config`: `server.root_url: https://grafana.homelab.rupreht.ru/`, `auth.generic_oauth` — Keycloak OIDC: issuer `https://sso.homelab.rupreht.ru`, клиент `grafana`, роли `k8s-admins` → Admin, `grafana-users` → Viewer, `role_attribute_strict`, `allow_sign_up`, CA `ISRG Root X1` через `tls_client_ca` и ConfigMap `grafana-oauth-ca` в `/etc/grafana/certs`, `signout_redirect_url`), PVC 1Gi `topolvm-thin-retain` (`grafana-pvc`), том `grafana-data` переопределён на PVC (оператор по умолчанию монтирует `emptyDir`), `securityContext` 472:472, `nodeSelector` `nuc2`, `envFrom` Secret `grafana-oauth`, requests 100m/256Mi, стратегия Deployment `Recreate` (`spec.deployment.spec.strategy.type` — change `fix-grafana-rollout-strategy`: SQLite и bleve-индекс на PVC `grafana-pvc` допускают только одного писателя, старый под останавливается до старта нового); оператор создаёт Deployment `grafana-deployment`, Service `grafana-service:3000`, ConfigMap `grafana-ini` |
| `grafana-dashboards/hubble.yaml` | 4 `GrafanaDashboard` CR дашбордов Hubble с `configMapRef` на ConfigMap'ы чарта Cilium (`hubble-dashboard`, `hubble-dns-namespace`, `hubble-l7-http-metrics-by-workload`, `hubble-network-overview-namespace`) — JSON не дублируется (change `grafana-operator`, design D6) |
| `grafana-dashboards/custom.yaml` | 3 `GrafanaDashboard` CR с инлайн JSON: `nuc8-bgp` (BGP Cilium: сессии, анонсы/получения маршрутов, реконсиляция), `nuc8-network-health` (внешние интерфейсы, Wi-Fi, softnet/conntrack/TCP, дропы Cilium), `nuc8-hardware-health` (RAPL, S.M.A.R.T., температуры) — заменили `*-dashboard.json` и `import-dashboard.sh` (changes `network-and-power-monitoring`, `bgp-monitoring`, `monitor-nuc-hardware-metrics`, `grafana-operator`) |
| `victoria-metrics-operator-values.yaml` | Values чарта `victoria-metrics-operator` **0.69.0** (оператор v0.76.0): CRD из subchart `crds/` (`crds.plain: true`), `enable_converter_ownership: true`, `serviceMonitor.enabled: true` (метка `release: monitoring`), `global.versions.metrics: v1.158.0` |
| `victoriametrics.yaml` | CR `VMCluster` `metrics` (2× vmstorage по 10Gi на `nuc1`/`nuc2`, `replicationFactor: 2`, retention 15d; 2× vminsert/vmselect, `vmselect` CPU requests 200m/limits 2000m), `VMAgent` `scraper` (2 реплики, scrape 30s), `VMAlert` `ruler` (2 реплики, evaluation 30s, CPU requests 100m/limits 1000m, правила из PrometheusRule, отправка в Alertmanager; `extraArgs` `external.url`/`external.alert.source` — ссылка «Source» алертов ведёт в Grafana Explore), `dedup.minScrapeInterval: 30s`; ServiceMonitor'ы самоконтроля VM и SA/Secret/ClusterRole `victoriametrics-scrape` для скрейпа control-plane (change `fix-monitoring-load-and-cpu-limits`) |
| `patch-kubeadm-config-metrics.py` | Идемпотентный патч `kube-system/kubeadm-config` (`ClusterConfiguration`): `scheduler.extraArgs`/`controllerManager.extraArgs` `bind-address=0.0.0.0`, `etcd.local.extraArgs` `listen-metrics-urls=http://0.0.0.0:2381` (сохраняется при `kubeadm upgrade`); бэкап в `/tmp/kubeadm-config-<timestamp>.yaml` |
| `enable-control-plane-metrics.sh` | Пер-нодовый скрипт (root, по одной ноде) — бэкапит и патчит static-манифесты `kube-scheduler`/`kube-controller-manager`/`etcd` на `0.0.0.0`, ждёт etcd healthy/3 `started` и порты `10257`/`10259`/`2381`; `--rollback [BACKUP_DIR]` возвращает `127.0.0.1` |
| `loki-values.yaml` | Values чарта `grafana/loki` **7.7.0** (single-binary, filesystem, PVC 10Gi, retention 168h, лимиты, OTLP-маппинг labels) |
| `tempo-values.yaml` | Values чарта `grafana-community/tempo` **3.2.2** / app **3.1.2** (Tempo 3.x monolithic, local, PVC 10Gi на `nuc2`, retention 168h; `memBallastSizeMbs` удалён в Tempo 3.0) |
| `opentelemetry-operator-values.yaml` | Values чарта `open-telemetry/opentelemetry-operator` **0.132.0** (contrib-образ коллектора, autoGenerateCert, RBAC коллекторов) |
| `otel-collectors.yaml` | CR `OpenTelemetryCollector` `otel-agent` (DaemonSet, filelog, `priorityClassName: high-priority` — защита от первоочередного вытеснения) и `otel-gateway` (Deployment, OTLP только gRPC 4317 → `remote_write` в `vminsert-metrics`/Loki/Tempo), Service `otel-gateway`/`otel-agent`, ServiceMonitor'ы (change `fix-otel-otlp-grpc-only`: OTLP HTTP 4318 и порт `otlp-http` удалены) |
| `otel-gateway-network-policy.yaml` | `CiliumNetworkPolicy` `monitoring/otel-gateway-ingress` (change `otel-gateway-ingress-policy`): ingress в поды `otel-gateway` — OTLP gRPC `4317/TCP` от любого пода (отдельные правила `fromEndpoints: [{}]` и `fromEntities: [cluster, host]` — Cilium не поддерживает их сочетание в одном правиле) и метрики `8888/TCP` только из `monitoring` (скрейп `VMAgent`) и с `host` (`port-forward`); egress не ограничивается |
| `monitoring-gateway.yaml` | Единый Cilium Gateway `monitoring-gateway` на LB-IP `.212` для LAN-входов: listener'ы `http-grafana`/`http-alertmanager`/`http-hubble`, `https-grafana` (TLS `grafana-tls`), `https-alertmanager` (TLS `alertmanager-tls`), `https-hubble` (TLS `hubble-tls`); HTTPRoute'ы `grafana` (→ `grafana-service:3000`, Service Grafana Operator; change `grafana-operator`), `alertmanager` (→ `monitoring-kube-prometheus-alertmanager:9093`), редиректы 80→443; HTTPRoute `hubble` и `hubble-http-redirect` — в `hubble-ui-route.yaml` |
| `hubble-ui-route.yaml` | LAN-вход Hubble UI: HTTPRoute `hubble-http-redirect` (301 → https) и `hubble` (`https-hubble` → Service `kube-system/hubble-ui:80`) + `ReferenceGrant` `kube-system/hubble-ui-monitoring` (разрешает HTTPRoute из `monitoring` ссылаться на Service `hubble-ui`) |
| `hubble-alerts.yaml` | `PrometheusRule` `monitoring/hubble-alerts` (`release: monitoring`, группа `hubble.rules`): `HubbleMetricsAbsent`, `HubbleMetricsTargetDown`, `HubbleDNSFailureRateHigh`, `HubbleDropRateHigh`, `HubbleHTTP5xxRateHigh` (severity `warning`); метрики Hubble — ServiceMonitor'ы Cilium `kube-system/hubble` (9965) и `kube-system/hubble-relay` (9966) с `release=monitoring` |
| `node-memory-alerts.yaml` | `PrometheusRule` `monitoring/node-memory-alerts` (`release: monitoring`, группа `node-memory.rules`): `NodeMemoryAvailableLow` (`MemAvailable < 500MiB` 5m, с меткой `node` через `kube_node_info`), `NodePodFailed` (Failed-поды на ноде 2m), `MonitoringDaemonSetDegraded` (`node-exporter`/`otel-agent` не готовы 5m); все `warning` |
| `node-textfile-collector.yaml` | ConfigMap `monitoring/node-exporter-textfile-scripts` со скриптом `collect.sh` (busybox `sh`+`awk`) для sidecar `textfile-collector` в поде node-exporter: `/proc/net/wireless` → `node_wifi_*` (level/noise/quality, retry/misc, missed beacons), `/host/sys/class/net/*/statistics` → `node_netdev_{rx_crc,rx_length,rx_over,rx_missed,tx_aborted,tx_window,tx_heartbeat}_errors_total`, `byte_queue_limits` → `node_netdev_tx_queue_{inflight,limit}_bytes`/`stall_total`; фильтр устройств `eno*|enp*|eth*|wl*`; цикл обновления `INTERVAL=30` (change `network-and-power-monitoring`) |
| `network-alerts.yaml` | `PrometheusRule` `monitoring/network-monitoring.rules` (`release: monitoring`): группы `network-interface.rules` (ошибки/дропы внешних интерфейсов, скорость линка ниже 1 Гбит/с — `NetworkLinkSpeedLow`, NIC-счётчики, BQL stall), `network-stack.rules` (softnet dropped/squeezed/backlog, conntrack > 80%, TCP retrans > 5%), `network-wifi.rules` (сигнал < -75 dBm, ретраи, missed beacons, `WifiMetricsAbsent`), `network-cilium.rules` (`CiliumDropRateHigh`, `CiliumAgentMetricsTargetDown`); все `warning` (changes `network-and-power-monitoring`, `alert-link-speed-degradation`) |
| `bgp-alerts.yaml` | `PrometheusRule` `monitoring/bgp-monitoring.rules` (`release: monitoring`, группа `bgp.rules`): `CiliumBGPSessionDown` (`session_state == 0`, 2m, critical), `CiliumBGPNoAdvertisedRoutes` (0 анонсов при up-сессии, 10m), `CiliumBGPReconcileSlow` (p99 реконсиляции > 1s, 15m), `CiliumBGPMetricsAbsent` (30m); остальные — `warning` (change `bgp-monitoring`) |
| `tls/issue-cert.sh` | Выпуск сертификата от `homelab-ca` для LAN-входа: аргумент — DNS-имя (`grafana.homelab.lan` по умолчанию, `alertmanager.homelab.lan`, `hubble.homelab.lan`), ключи вне git в `~/.homelab-ca/<имя>/` |
| `README.md` | этот файл |

Связанные файлы: `mikrotik/dns-static-grafana.rsc` (A-запись
`grafana.homelab.lan → 192.168.88.212`), `mikrotik/dns-static-alertmanager.rsc`
(A-запись `alertmanager.homelab.lan → 192.168.88.212`),
`mikrotik/dns-static-hubble.rsc` (A-запись `hubble.homelab.lan → 192.168.88.212`),
`k8s/cilium/values.yaml` (Hubble relay/UI/metrics/дашборды),
`k8s/cilium/dns-visibility-policy.yaml` (L7-видимость DNS для метрик Hubble),
`k8s/metrics-server/values.yaml`
(`metrics.enabled`/`serviceMonitor.enabled`), `images/common/images.list`
(образы с дайджестами), `images/onprem/build.sh` и
`images/cloud/scripts/05-assets.sh` (чарты для офлайн-набора),
`docs/versions.md` (пины).

## Схема

```
 приложения (OTLP gRPC 4317) ─┐
 /var/log/pods ─ otel-agent ───┤
                               ▼
                   otel-gateway.monitoring.svc:4317 (OTLP gRPC)
                    ├── metrics → vminsert-metrics:8480 /insert/0/prometheus/api/v1/write
                    ├── logs    → Loki :3100 /otlp/v1/logs
                    └── traces  → Tempo :4317

 VMAgent scraper (×2) ── scrape ServiceMonitor/PodMonitor (release=monitoring)
        │  в т.ч. kube-system/hubble :9965 (cilium-agent) и hubble-relay :9966
        │  (метрики Hubble: dns/drop/tcp/flow/icmp/http + relay)
        │  remote_write (dedup.minScrapeInterval=30s)
        ▼
 VMCluster metrics: vmstorage ×2 (nuc1/nuc2, RF=2, PVC 10Gi)
        │  vmselect (×2) — Grafana datasource, запросы
        ▼
 VMAlert ruler (×2) ── правила PrometheusRule → VMRule (конвертация оператором)
        │  notifiers → alertmanager-...-{0,1}.alertmanager-operated:9093 (обе реплики)
        │  Source (generatorURL) алертов → https://grafana.homelab.lan/explore?... (Grafana, datasource prometheus)
        ▼
 Alertmanager (×2) ── receiver alerts: Telegram через под-выход tg-egress
                   │  (telegram_configs: api.telegram.org, proxy_url
                   │   http://tg-egress.tg-egress.svc.cluster.local:1080)
                   ├─ Watchdog → null
                   └─ UI/API из LAN: https://alertmanager.homelab.lan (Gateway .212)
                      (в кластере — monitoring-kube-prometheus-alertmanager:9093)

 LAN-вход мониторинга: один LB-IP 192.168.88.212 → Cilium Gateway
 monitoring-gateway (SNI/Host): grafana.homelab.lan → grafana-service:3000 → datasources
 Prometheus (VMSelect) / Loki / Tempo (declarative); alertmanager.homelab.lan →
 monitoring-kube-prometheus-alertmanager:9093; hubble.homelab.lan →
 kube-system/hubble-ui:80 (ReferenceGrant hubble-ui-monitoring)
```

Хранилище (TopoLVM, StorageClass `topolvm-thin-retain`, локальные LV без
репликации): `vmstorage` 10Gi ×2 — по одному на `nuc1`/`nuc2`
(`replicationFactor: 2` переживает потерю одной из двух нод; change
`nuc3-node-memory-resilience` — с `nuc3` нагрузка убрана); Alertmanager 1Gi
×2 — `nuc1` + `nuc2`; Loki 10Gi и Grafana 1Gi — `nuc2`; Tempo 10Gi — `nuc2`
(перенесено с `nuc3`). Stateless-компоненты VictoriaMetrics (`vminsert`,
`vmselect`, `vmagent`, `vmalert`) — по 2 реплики на `nuc1`/`nuc2`. На `nuc3`
(4 CPU / ~3.9 GiB) stateful-нагрузки не размещаются: в манифестах
`nodeAffinity`/`nodeSelector` только на `nuc1`/`nuc2`.

## Предварительные требования

1. Кластер v1.36.x, Cilium 1.20.5 с Gateway API и LB IPAM (пул
   `192.168.88.200–240`), TopoLVM с StorageClass `topolvm-thin-retain`,
   `homelab-ca` доверен нодам — см. `docs/plan.md`.
2. Свободное место в thin-pool: ≥11Gi на `nuc1`/`nuc2` (10Gi `vmstorage` +
   1Gi Alertmanager) с учётом существующих томов; при
   нехватке — уменьшить PVC `vmstorage` (например до 8Gi) в
   `k8s/monitoring/victoriametrics.yaml`.
3. Для установки из интернета — `helm repo add` (см. «Установка»); в закрытом
   контуре — чарты `/opt/offline/charts/<чарт>-<версия>.tgz` и образы из
   `images/common/images.list` (или приватный registry `192.168.88.210:5000`).
4. Созданы Secret'ы `grafana-admin`, `grafana-admin-credentials` (копия
   `grafana-admin` с ключами `GF_SECURITY_ADMIN_USER`/`GF_SECURITY_ADMIN_PASSWORD` —
   break-glass admin для `Grafana` CR, оператор сохраняет записанные значения),
   `grafana-tls` и `alertmanager-tls` (создаются вручную, в git только
   команды/placeholder).
4a. Grafana Operator: на нодах есть образ
   `ghcr.io/grafana/grafana-operator:v5.26.0` по дайджесту
   `sha256:f7051c56…` (aliases `repo@sha256:…`, `repo:v5.26.0@sha256:…`),
   чарт `grafana-operator-5.26.0.tgz` — в `/opt/offline/charts` (или
   `helm repo add grafana https://grafana.github.io/helm-charts`); для Grafana —
   образ `docker.io/grafana/grafana:13.4.0-distroless@sha256:c8375d4b…` на
   `nuc2`. Доставка в закрытом контуре — `crane pull --platform linux/amd64`,
   `ctr -n k8s.io images import` на каждой ноде (nuc1/nuc2/nuc3) и алиасы
   дайджеста, см. `images/common/images.list`.
5. `metrics-server` чарт 3.14.0 (обновляется по values из
   `k8s/metrics-server/values.yaml`).
6. Для Hubble UI/алертов: в `k8s/cilium/values.yaml` включён Hubble
   (`relay` ×2, `ui`, метрики, дашборды) и на нодах есть образы
   `hubble-relay:v1.20.5`, `hubble-ui:v0.13.6`, `hubble-ui-backend:v0.13.6`
   (`images/common/images.list`; доставка — `k8s/cilium/README.md`);
   применена `CiliumClusterwideNetworkPolicy` `dns-visibility`
   (`k8s/cilium/dns-visibility-policy.yaml`) — без неё нет метрик `hubble_dns_*`.
7. Для входа Grafana через Keycloak (change `grafana-sso-keycloak`): в realm
   `homelab` есть клиент `grafana` (confidential, redirect URI
   `https://grafana.homelab.lan/login/generic_oauth`, scopes
   `profile,email,groups`, мапперы `preferred_username`/`audience-grafana`) и
   группа `grafana-users` — команды Admin REST в
   [`../keycloak/README.md`](../keycloak/README.md); у пользователей Keycloak
   заданы уникальные `email` и `emailVerified: true` (без email вход в Grafana
   невозможен).

## Установка

Порядок важен: namespace → секреты → оператор Grafana и `Grafana` CR (CRD
`grafana.integreatly.org` нужны релизу `monitoring`) → kube-prometheus-stack
(CRD/Alertmanager, без Prometheus и Grafana; рендерит `GrafanaDatasource` и 28
`GrafanaDashboard` CR) → дашборды Hubble/кастомные (CR) → оператор
VictoriaMetrics → VMCluster/VMAgent/VMAlert → Loki → Tempo → оператор OTel →
коллекторы → Gateway (маршруты на `grafana-service:3000`) → metrics-server →
DNS.

```bash
# 1) Namespace
kubectl apply -f k8s/monitoring/namespace.yaml

# 2) Секреты (значения — вне git; пароль генерируется на месте)
kubectl -n monitoring create secret generic grafana-admin \
  --from-literal=admin-user=admin \
  --from-literal=admin-password="$(openssl rand -base64 24)"
# Сертификат grafana.homelab.lan от homelab-ca: ключи вне git (~/.homelab-ca/grafana)
k8s/monitoring/tls/issue-cert.sh
kubectl -n monitoring create secret tls grafana-tls \
  --cert="$HOME/.homelab-ca/grafana/tls.crt" \
  --key="$HOME/.homelab-ca/grafana/tls.key"

# 2.6) Вход Grafana через Keycloak (change grafana-sso-keycloak; обязательно ДО
#      helm upgrade: values ссылаются на Secret grafana-oauth и ConfigMap grafana-oauth-ca).
#      Сначала — клиент grafana и группа grafana-users в живом realm (команды Admin
#      REST — k8s/keycloak/README.md), затем секрет клиента и CA:
#      Значение client secret — вне git (Keycloak → Clients → grafana → Credentials)
kubectl -n monitoring create configmap grafana-oauth-ca \
  --from-file=letsencrypt-root-x1.crt=k8s/keycloak/tls/letsencrypt-root-x1.crt \
  --from-file=homelab-ca.crt=k8s/keycloak/tls/homelab-ca.crt \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n monitoring create secret generic grafana-oauth \
  --from-literal=GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET='<client-secret>' \
  --dry-run=client -o yaml | kubectl apply -f -

# 3) Репозитории Helm (на машине с интернетом; в закрытом контуре — пропустить и
#    использовать /opt/offline/charts/<чарт>-<V>.tgz из шага 4)
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts
helm repo add grafana https://grafana.github.io/helm-charts
helm repo add grafana-community https://grafana-community.github.io/helm-charts
helm repo add vm https://victoriametrics.github.io/helm-charts
helm repo update

# 3.4) ConfigMap со скриптом textfile-коллектора — ОБЯЗАТЕЛЬНО ДО helm upgrade
#      monitoring: values монтируют его в sidecar node-exporter
kubectl apply -f k8s/monitoring/node-textfile-collector.yaml

# 3.5) Grafana Operator (change grafana-operator; в закрытом контуре:
#      /opt/offline/charts/grafana-operator-5.26.0.tgz). Ставится ДО релиза
#      monitoring: чарт kube-prometheus-stack рендерит CR GrafanaDatasource/
#      GrafanaDashboard, которым нужны CRD оператора (14 шт.,
#      grafana.integreatly.org/v1beta1, ставятся из crds/ чарта; immutable).
helm upgrade --install grafana-operator grafana/grafana-operator \
  --version 5.26.0 --namespace monitoring \
  -f k8s/monitoring/grafana-operator-values.yaml

# 3.6) Break-glass admin для Grafana CR — Secret grafana-admin-credentials
#      (ключи с префиксом GF_, значения — из grafana-admin; оператор сохраняет
#      записанные значения и не перегенерирует пароль). Обязательно ДО 3.7.
kubectl -n monitoring create secret generic grafana-admin-credentials \
  --from-literal=GF_SECURITY_ADMIN_USER="$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-user}' | base64 -d)" \
  --from-literal=GF_SECURITY_ADMIN_PASSWORD="$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)" \
  --dry-run=client -o yaml | kubectl apply -f -

# 3.7) Grafana CR: оператор поднимает grafana-pvc, grafana-deployment,
#      grafana-service:3000, ConfigMap grafana-ini (OIDC)
kubectl apply -f k8s/monitoring/grafana.yaml
kubectl -n monitoring wait --for=condition=GrafanaReady grafana/grafana --timeout=180s
kubectl -n monitoring rollout status deploy/grafana-deployment --timeout=180s

# 3.8) Secret доставки алертов Alertmanager → Telegram (ОБЯЗАТЕЛЬНО ДО 4/helm
#      upgrade: Alertmanager монтирует его и не стартует без него; значения —
#      токен бота и chat_id чата дежурного, вне git, ADR-0018)
kubectl -n monitoring create secret generic alertmanager-telegram \
  --from-literal=bot-token='<ТОКЕН БОТА>' \
  --from-literal=chat-id='<CHAT_ID ДЕЖУРНОГО>' \
  --dry-run=client -o yaml | kubectl apply -f -

# 4) kube-prometheus-stack (в закрытом контуре: /opt/offline/charts/kube-prometheus-stack-96.8.1.tgz)
#    Grafana в этом релизе выключена (grafana.enabled: false): чарт рендерит
#    GrafanaDatasource CR (3: Prometheus → VMSelect, Loki, Tempo) и
#    GrafanaDashboard CR (28, configMapRef на ConfigMap'ы дашбордов) — их
#    подхватывает оператор.
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack \
  --version 96.8.1 --namespace monitoring \
  -f k8s/monitoring/kube-prometheus-stack-values.yaml

# 4.1) Дашборды Hubble (4 CR, configMapRef на ConfigMap'ы чарта Cilium) и
#      кастомные дашборды (3 CR с инлайн JSON: nuc8-bgp, nuc8-network-health,
#      nuc8-hardware-health). JSON-файлов и import-dashboard.sh больше нет —
#      дашборды применяются kubectl/Argo CD (Application grafana,
#      apps/grafana/application.yaml).
kubectl apply -f k8s/monitoring/grafana-dashboards/

# 5) Оператор VictoriaMetrics (CRD ставятся из subchart crds/ до шаблонов;
#    в закрытом контуре: /opt/offline/charts/victoria-metrics-operator-0.69.0.tgz)
helm upgrade --install victoria-metrics-operator vm/victoria-metrics-operator \
  --version 0.69.0 --namespace monitoring \
  -f k8s/monitoring/victoria-metrics-operator-values.yaml

# 6) VMCluster/VMAgent/VMAlert, ServiceMonitor'ы самоконтроля и RBAC скрейпа
kubectl apply -f k8s/monitoring/victoriametrics.yaml

# 7) Loki (в закрытом контуре: /opt/offline/charts/loki-7.7.0.tgz)
helm upgrade --install loki grafana/loki --version 7.7.0 \
  --namespace monitoring -f k8s/monitoring/loki-values.yaml

# 8) Tempo 3.1.2 (в закрытом контуре: /opt/offline/charts/tempo-3.2.2.tgz)
helm upgrade --install tempo grafana-community/tempo --version 3.2.2 \
  --namespace monitoring -f k8s/monitoring/tempo-values.yaml

# 9) OpenTelemetry Operator (в закрытом контуре: /opt/offline/charts/opentelemetry-operator-0.132.0.tgz)
helm upgrade --install opentelemetry-operator open-telemetry/opentelemetry-operator \
  --version 0.132.0 --namespace monitoring \
  -f k8s/monitoring/opentelemetry-operator-values.yaml

# 10) Коллекторы, Service и ServiceMonitor'ы (метрики → vminsert-metrics)
kubectl apply -f k8s/monitoring/otel-collectors.yaml

# 11) LAN-вход мониторинга на одном LB-IP 192.168.88.212: сертификаты обоих
#     hostname от homelab-ca (ключи вне git: ~/.homelab-ca/<имя>) → Secret'ы →
#     единый Gateway monitoring-gateway → DNS-записи на MikroTik
#     (grafana.homelab.lan и alertmanager.homelab.lan → 192.168.88.212)
k8s/monitoring/tls/issue-cert.sh                              # grafana.homelab.lan (если ещё нет)
k8s/monitoring/tls/issue-cert.sh alertmanager.homelab.lan     # alertmanager.homelab.lan
kubectl -n monitoring create secret tls grafana-tls \
  --cert="$HOME/.homelab-ca/grafana/tls.crt" \
  --key="$HOME/.homelab-ca/grafana/tls.key" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n monitoring create secret tls alertmanager-tls \
  --cert="$HOME/.homelab-ca/alertmanager/tls.crt" \
  --key="$HOME/.homelab-ca/alertmanager/tls.key" \
  --dry-run=client -o yaml | kubectl apply -f -
# если применялись прежние раздельные Gateway (grafana-gateway / alertmanager-gateway) —
# удалить их, чтобы освободить .212, затем применить единый манифест:
kubectl delete -f k8s/monitoring/grafana-gateway.yaml -f k8s/monitoring/alertmanager-gateway.yaml --ignore-not-found
kubectl apply -f k8s/monitoring/monitoring-gateway.yaml
# файлы mikrotik/dns-static-grafana.rsc и mikrotik/dns-static-alertmanager.rsc
# скопировать на роутер (Winbox/файлы) и импортировать:
#   /import file=dns-static-grafana.rsc
#   /import file=dns-static-alertmanager.rsc

# 11b) Hubble UI (LAN https://hubble.homelab.lan на том же .212) и правила
#      алертов Hubble (нужны Hubble relay/UI/метрики из k8s/cilium/README.md):
#      сертификат hubble.homelab.lan → Secret hubble-tls → Gateway + HTTPRoute/
#      ReferenceGrant → DNS MikroTik → PrometheusRule алертов
k8s/monitoring/tls/issue-cert.sh hubble.homelab.lan
kubectl -n monitoring create secret tls hubble-tls \
  --cert="$HOME/.homelab-ca/hubble/tls.crt" \
  --key="$HOME/.homelab-ca/hubble/tls.key" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f k8s/monitoring/monitoring-gateway.yaml
kubectl apply -f k8s/monitoring/hubble-ui-route.yaml
# на MikroTik: /import file=dns-static-hubble.rsc (A-запись hubble.homelab.lan → .212)
kubectl apply -f k8s/monitoring/hubble-alerts.yaml

# 11c) Правила инцидента памяти нод (change nuc3-memory-rebalance-and-alerts):
#      NodeMemoryAvailableLow/NodePodFailed/MonitoringDaemonSetDegraded; штатные
#      KubeNodePressure/KubeNodeEviction уже настроены в values (customRules)
kubectl apply -f k8s/monitoring/node-memory-alerts.yaml

# 12) metrics-server: ServiceMonitor в VMAgent (образ и чарт не меняются)
helm upgrade --install metrics-server metrics-server/metrics-server \
  --version 3.14.0 -n kube-system -f k8s/metrics-server/values.yaml

# 13) Метрики control-plane на 0.0.0.0 (kube-scheduler :10259,
#     kube-controller-manager :10257, etcd :2381): kubeadm-config + static-манифесты.
#     Строго по одной ноде nuc1 → nuc2 → nuc3 с гейтом (Nodes Ready, etcd 3 started);
#     рестарт etcd может на 2–3 минуты уронить локальный kube-apiserver (см. «Диагностика»).
python3 k8s/monitoring/patch-kubeadm-config-metrics.py
for n in 11 12 13; do
  scp k8s/monitoring/enable-control-plane-metrics.sh 192.168.88.$n:/tmp/
done
ssh 192.168.88.11 'sudo bash /tmp/enable-control-plane-metrics.sh'
# гейт: kubectl get nodes (все Ready), etcd 3 started → затем nuc2, затем nuc3:
# ssh 192.168.88.12 'sudo bash /tmp/enable-control-plane-metrics.sh'
# ssh 192.168.88.13 'sudo bash /tmp/enable-control-plane-metrics.sh'
```

Замечания:

- В закрытом контуре `--version` оставляйте: он документирует пин, даже если
  чарт ставится из локального tgz (`helm upgrade --install ... /opt/offline/charts/<чарт>-<V>.tgz --version <V>`).
- Для `victoria-metrics-operator` CRD ставятся из subchart `crds/` только при
  `crds.plain: true` (иначе `VMServiceScrape` из того же релиза не мапится:
  `ensure CRDs are installed first`); CRD иммутабельны, обновление — вручную
  `kubectl apply` файла CRD нужной версии.
- Оператор OTel создаёт для коллекторов `ServiceAccount`, `ClusterRole` и
  `ClusterRoleBinding` сам (`manager.createRbacPermissions: true` в values —
  нужно `k8s_attributes`-процессору). После смены этого флага перезапустите
  оператор: `kubectl -n monitoring rollout restart deploy/opentelemetry-operator`.
- В `otel-collectors.yaml` образ коллектора — `opentelemetry-collector-contrib`
  0.165.0 (в k8s-дистрибутиве нет `prometheus_remote_write` экспортёра).
- Control-plane ServiceMonitor'ы чарта авторизуются токеном Secret
  `victoriametrics-scrape-token` (SA/RBAC — в `victoriametrics.yaml`), так как
  при `prometheus.enabled: false` SA/Secret/ClusterRole Prometheus удаляются.
- Метрики control-plane (`kube-scheduler`/`kube-controller-manager`/`etcd`)
  в kubeadm по умолчанию слушают `127.0.0.1`, а ServiceMonitor'ы чарта скрейпят
  `InternalIP` нод (`10.10.200.11–13`) — без шага 13 в `vmagent` `connection
  refused`, а в Alertmanager 11 штатных алертов `kube-system` (`TargetDown`,
  `etcdMembersDown`, `etcdInsufficientMembers`,
  `KubeSchedulerInstanceUnreachable`, `KubeControllerManagerInstanceUnreachable`).
  Скрипт `enable-control-plane-metrics.sh` идемпотентен (повторный запуск —
  «уже применено (изменений нет)», static-поды не перезапускаются) и делает
  staged-патч (сначала scheduler/controller-manager, затем etcd).

## Проверка

```bash
# Поды и PVC
kubectl -n monitoring get pods -o wide
kubectl -n monitoring get pvc
kubectl -n monitoring get opentelemetrycollector
kubectl -n monitoring get svc | rg 'vm|alertmanager|otel-gateway|grafana'
```

Ожидаемо (проверено `19.12.2026`, состав после change
`nuc3-node-memory-resilience`; Grafana — после change `grafana-operator`,
29.12.2026): все поды `Running`: `vmstorage-metrics-0..1`
(по одному на `nuc2`/`nuc1`), `vminsert-metrics-*` ×2, `vmselect-metrics-0/1`,
`vmagent-scraper-*` ×2, `vmalert-ruler-*` ×2 (stateless — на `nuc1`/`nuc2`),
`alertmanager-...-0/1` (2/2, `nuc1`/`nuc2`), `grafana-deployment-...` (1/1,
`nuc2` — Deployment оператора, StatefulSet `grafana` и поды `grafana-0` с
sidecar'ами больше нет), `grafana-operator-...` (1/1),
`loki-0` (2/2, `nuc2`), `tempo-0` (1/1, `nuc2`),
`victoria-metrics-operator-...`, `opentelemetry-operator-...`,
`otel-gateway-collector-...`, `otel-agent-collector-...` на каждой ноде,
`monitoring-kube-prometheus-operator-...`, `monitoring-kube-state-metrics-...`,
`monitoring-prometheus-node-exporter-...` ×3; подов `prometheus-*` нет.
PVC `Bound` на `topolvm-thin-retain`: 2×10Gi (`vmstorage`) + 2×1Gi
(`alertmanager`) + 1Gi `grafana-pvc` + 10Gi `loki` + 10Gi `tempo` (старый PVC
`storage-grafana-0` остаётся `Bound` как точка отката и не монтируется). Оба
`OpenTelemetryCollector` — `3/3` и `1/1`; `otel-gateway` — `ClusterIP` с
портами `4317/TCP,8888/TCP` (OTLP HTTP `4318` не публикуется — change
`fix-otel-otlp-grpc-only`).

```bash
# VictoriaMetrics: состав и репликация
kubectl -n monitoring get pods -l app.kubernetes.io/name=vmstorage \
  -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase
kubectl -n monitoring get vmcluster metrics -o jsonpath='{.spec.replicationFactor}{"\n"}'   # 2
kubectl -n monitoring get pod -l app.kubernetes.io/name=vminsert \
  -o jsonpath='{.items[0].spec.containers[0].args}' | rg -o -- '-replicationFactor=2'

# Конвертация Prometheus-CRD и метрики
kubectl get prometheusrules,servicemonitors -A --no-headers | wc -l
kubectl get vmrules,vmservicescrapes -A --no-headers | wc -l
kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481 &
curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.status'
curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' \
  | jq -r '.data.result[].metric.job' | sort -u
```

Ожидаемо (`19.12.2026`, после change `nuc3-node-memory-resilience`): `vmstorage`
— 2× `Running` на `nuc1`/`nuc2` (без `nuc3`),
`replicationFactor=2` и флаг `-replicationFactor=2` у `vminsert`;
VM-объектов (`VMRule`/`VMServiceScrape`) не меньше исходных
(`PrometheusRule`/`ServiceMonitor`; проверено 54 → 60 с учётом самоконтроля);
`status: success`; в списке job'ов есть `node-exporter`, `kube-state-metrics`,
`metrics-server`, `otel-agent`, `otel-gateway`, `apiserver`, `coredns`,
`kubelet`, `grafana`.

```bash
# Метрики control-plane: все 9 целей up=1, в Alertmanager нет алертов kube-system
kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481 &
curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up%7Bnamespace%3D%22kube-system%22%2Cjob%3D~%22kube-scheduler%7Ckube-controller-manager%7Ckube-etcd%22%7D' \
  | jq -r '.data.result[] | "\(.metric.job) \(.metric.instance) \(.value[1])"' | sort
curl -sk 'https://alertmanager.homelab.lan/api/v2/alerts?active=true&silenced=false&inhibited=false&muted=false&filter=namespace%3D%22kube-system%22' | jq 'length'
for n in 11 12 13; do ssh 192.168.88.$n "sudo ss -ltn | grep -E ':(10257|10259|2381)\s'"; done
curl -sk -o /dev/null -w 'cm=%{http_code}\n' https://192.168.88.11:10257/metrics   # без токена: 403
curl -sk -o /dev/null -w 'sched=%{http_code}\n' https://192.168.88.11:10259/metrics # без токена: 403
curl -s -o /dev/null -w 'etcd=%{http_code}\n' http://192.168.88.11:2381/metrics   # 200
kubectl -n kube-system get cm kubeadm-config -o jsonpath='{.data.ClusterConfiguration}' \
  | rg -A2 'bind-address|listen-metrics-urls'
```

Ожидаемо (`20.12.2026`): 9 строк `kube-scheduler`/`kube-controller-manager`/`kube-etcd`
для `10.10.200.11–13` со значением `1`; `0` активных алертов `kube-system` в
Alertmanager; на всех нодах `*:10257`, `*:10259`, `*:2381`; без bearer-токена
`kube-controller-manager`/`kube-scheduler` отдают `403` (delegated authn/authz
сохранена), etcd `/metrics` — `200`; в `kubeadm-config` — `bind-address: 0.0.0.0`
(`scheduler`, `controllerManager`) и `listen-metrics-urls: http://0.0.0.0:2381`
(`etcd.local`).

```bash
# VMAlert: правила и отправка в Alertmanager
kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080 &
curl -s localhost:8080/api/v1/rules | jq -r '.status, (.data.groups|length)'
curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[].name' | sort -u | head
```

Ожидаемо (`19.12.2026`): `status: success`, 34 группы правил
(`alertmanager.rules`, `etcd`, `general.rules`, `kube-apiserver-*`,
`kube-prometheus-*`, `kubernetes-*`, `k8s.rules.*`, `node-exporter.rules` и др.);
в логах VMAlert нет ошибок загрузки правил (предупреждения периода старта
`lookup vminsert-metrics ... no such host` исчезают после создания `vminsert`).

```bash
# Алерты памяти нод и мониторинговых DaemonSet (change nuc3-memory-rebalance-and-alerts)
kubectl -n monitoring get prometheusrule node-memory-alerts -o jsonpath='{.metadata.labels.release}{"\n"}'
kubectl -n monitoring get vmrules node-memory-alerts
kubectl -n monitoring get prometheusrule monitoring-kube-prometheus-kubernetes-system-kubelet \
  -o jsonpath='{range .spec.groups[].rules[?(@.alert=="KubeNodePressure")]}{.alert} {.for} {.labels.severity}{"\n"}{end}'
kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080 &
curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] |
  select(.name=="node-memory.rules") | .rules[] | [.name,.health] | @tsv'
curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[].rules[] |
  select(.name=="KubeNodePressure" or .name=="KubeNodeEviction") |
  [.name,.duration,.labels.severity,.health] | @tsv'
# исторический срез инцидента 21.12.2026T11:10:00Z (16:10 +05): алерты увидели бы nuc3
kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481 &
curl -s -G 'http://localhost:8481/select/0/prometheus/api/v1/query' \
  --data-urlencode 'time=1797851400' \
  --data-urlencode 'query=max by (namespace, pod, node) ((kube_pod_status_phase{phase="Failed"} == 1) * on(namespace, pod) group_left(node) kube_pod_info)' \
  | jq -r '.status, (.data.result[]? | [.metric.namespace,.metric.pod,.metric.node] | @tsv)' | head
curl -s -G 'http://localhost:8481/select/0/prometheus/api/v1/query' \
  --data-urlencode 'time=1797851400' \
  --data-urlencode 'query=sum(rate(kubelet_evictions{job="kubelet", metrics_path="/metrics"}[15m])) by (eviction_signal, instance) * on(instance) group_left(node) max by (instance, node) (kubelet_node_name{job="kubelet", metrics_path="/metrics"}) > 0' \
  | jq -r '.status, (.data.result[]? | [.metric.node,.metric.eviction_signal] | @tsv)'
```

Ожидаемо (`21.12.2026`): `monitoring`, `vmrules node-memory-alerts` —
`operational`; `KubeNodePressure 2m warning`; VMAlert отдаёт
`NodeMemoryAvailableLow ok`, `NodePodFailed ok`,
`MonitoringDaemonSetDegraded ok`, у `KubeNodePressure`/`KubeNodeEviction` —
`duration 120/60`, `severity warning`, `health ok`; на историческом срезе
`NodePodFailed` возвращает `nuc3` с подами
`monitoring-prometheus-node-exporter-*`, `otel-agent-collector-*`,
`topolvm-controller-*`, а `KubeNodeEviction` — `nuc3` с
`eviction_signal=allocatableMemory.available`.

```bash
# Ссылка «Source» (generatorURL) алертов ведёт в Grafana Explore
kubectl -n monitoring get vmalert ruler -o jsonpath='{.spec.extraArgs}' | jq .
kubectl -n monitoring get pod -l app.kubernetes.io/name=vmalert \
  -o jsonpath='{.items[0].spec.containers[0].args}' | tr ',' '\n' | rg 'external'
# -external.alert.source=explore?left={"datasource":"prometheus","queries":[{"expr":{{ .Expr|jsonEscape|queryEscape }},"refId":"A"}],"range":{"from":"{{ .ActiveAt.UnixMilli }}","to":"now"}}
# -external.url=https://grafana.homelab.lan
curl -sk https://alertmanager.homelab.lan/api/v2/alerts \
  | jq -r '.[].generatorURL' | sort -u | head -2
# https://grafana.homelab.lan/explore?left={"datasource":"prometheus","queries":[{"expr":%22...%22,"refId":"A"}],"range":{"from":"1797644280000","to":"now"}}
curl -sk -o /dev/null -w '%{http_code}\n' --resolve grafana.homelab.lan:443:192.168.88.212 \
  'https://grafana.homelab.lan/explore?orgId=1'                 # 302 (на /login), не 404
```

Ожидаемо (`20.12.2026`): все `generatorURL` активных алертов — абсолютные
URL вида `https://grafana.homelab.lan/explore?...` с `datasource: prometheus`,
выражением алерта и `from` = момент его активации; адресов `vmalert-ruler` /
`:8080/vmalert/alert` среди них нет, а сама ссылка открывается из LAN (Grafana
требует логин — `302` на `/login`, сертификат `homelab-ca`). Ссылка работает
только из LAN — как и сама Grafana; ссылка на конкретный дашборд/панель не
настраивается (дашборды kube-prometheus-stack не соответствуют алертам 1:1).

```bash
# Синхронность реплик Alertmanager: VMAlert шлёт алерты в обе реплики (не ClusterIP)
kubectl -n monitoring get pod -l app.kubernetes.io/name=vmalert \
  -o jsonpath='{.items[0].spec.containers[0].args}' | tr ',' '\n' | rg 'notifier.url'
# -notifier.url=http://alertmanager-monitoring-kube-prometheus-alertmanager-0.alertmanager-operated:9093,http://...-1.alertmanager-operated:9093
# (в аргументах два URL; ClusterIP monitoring-kube-prometheus-alertmanager:9093 в notifiers отсутствует)
kubectl -n monitoring port-forward pod/alertmanager-monitoring-kube-prometheus-alertmanager-0 19093:9093 &
kubectl -n monitoring port-forward pod/alertmanager-monitoring-kube-prometheus-alertmanager-1 19094:9093 &
for p in 19093 19094; do
  curl -s http://127.0.0.1:$p/api/v2/alerts \
    | jq -r '.[] | [.labels.alertname, (.labels.namespace // "")] | @tsv' | sort > /tmp/am-$p.txt
done
diff /tmp/am-19093.txt /tmp/am-19094.txt && echo 'alerts identical'
```

Ожидаемо (`20.12.2026`): `alerts identical` — обе реплики Alertmanager
отдают одинаковый набор активных алертов (`/api/v2/alerts`).

```bash
# Loki
kubectl -n monitoring port-forward svc/loki 3100:3100 &
curl -s localhost:3100/ready                    # ready
curl -sG 'http://localhost:3100/loki/api/v1/query_range' \
  --data-urlencode 'query={namespace="monitoring",container="vmstorage"}' \
  --data-urlencode 'limit=5' | jq -r '.status, (.data.result|length)'
```

Ожидаемо: `ready`, `success`, `5`; в `stream` метки `namespace=monitoring`,
`pod=vmstorage-metrics-...`, `container=vmstorage`, `node=...` и уровень
`detected_level=info`.

```bash
# Tempo 3.1.2
helm -n monitoring list | rg tempo                        # tempo-3.2.2 / app 3.1.2 / deployed
kubectl -n monitoring get sts tempo -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'  # docker.io/grafana/tempo:3.1.2
kubectl -n monitoring get cm tempo -o jsonpath='{.data.tempo\.yaml}' | rg -n 'block_retention'
kubectl -n monitoring port-forward svc/tempo 3200:3200 &
curl -s localhost:3200/ready                    # ready
# после отправки тестового трейса (ниже, trace_id 0123...cdef):
curl -s -o /dev/null -w '%{http_code}\n' localhost:3200/api/traces/0123456789abcdef0123456789abcdef  # 200
```

Ожидаемо (`19.12.2026`): релиз на чарте `tempo-3.2.2` / app `3.1.2`, образ
`docker.io/grafana/tempo:3.1.2`, в конфиге две строки
`block_retention: 168h` (`backend_worker` и `backend_scheduler`), `/ready` →
`ready`, тестовый трейс `200`; PVC `storage-tempo-0` сохранён, старые блоки
vParquet4 в `/var/tempo/traces/single-tenant` читаются Tempo 3.1. Образ Tempo
3.x distroless — `kubectl exec tempo-0 -- sh` недоступен (для осмотра тома —
`kubectl debug` с `--custom`, `runAsUser: 10001`).

```bash
# Grafana из LAN
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
curl -sk -o /dev/null -w '%{http_code}\n' \
  --resolve grafana.homelab.lan:443:192.168.88.212 https://grafana.homelab.lan/login   # 200
echo | openssl s_client -connect 192.168.88.212:443 -servername grafana.homelab.lan 2>/dev/null \
  | openssl x509 -noout -subject -issuer     # CN=grafana.homelab.lan, issuer CN=homelab-ca
curl -sk -u admin:<пароль> --resolve grafana.homelab.lan:443:192.168.88.212 \
  https://grafana.homelab.lan/api/datasources | jq -r '.[].type'
for u in prometheus loki tempo; do
  curl -sk -u admin:<пароль> --resolve grafana.homelab.lan:443:192.168.88.212 \
    https://grafana.homelab.lan/api/datasources/uid/$u/health; echo
done
```

Ожидаемо (`29.12.2026`, после change `grafana-operator`): `200` на `/login`,
сертификат от `CN=homelab-ca` с `CN=grafana.homelab.lan`; datasources ровно
три — `prometheus`, `loki`, `tempo` (datasource `alertmanager` больше не
создаётся: плагина alertmanager в Grafana 13 нет); datasource `prometheus`
(uid `prometheus`) указывает на
`http://vmselect-metrics.monitoring.svc:8481/select/0/prometheus`, health
`{"status":"OK", ...}` у всех трёх. `getent hosts grafana.homelab.lan` на ноде →
`192.168.88.212` (после импорта `mikrotik/dns-static-grafana.rsc`).

```bash
# Grafana Operator: экземпляр, datasource'ы и дашборды — CR (change grafana-operator)
kubectl -n monitoring get pods -l app.kubernetes.io/name=grafana-operator --no-headers
#   grafana-operator-...  1/1 Running
kubectl -n monitoring get grafana grafana \
  -o jsonpath='{.status.conditions[?(@.type=="GrafanaReady")].status}{" "}{.status.version}{"\n"}'  # True 13.4.0
kubectl -n monitoring get deploy grafana-deployment \
  -o jsonpath='{.spec.template.spec.containers[?(@.name=="grafana")].image}{"\n"}'
#   docker.io/grafana/grafana:13.4.0-distroless@sha256:c8375d4b...
kubectl -n monitoring get deploy grafana-deployment \
  -o jsonpath='{range .spec.template.spec.volumes[*]}{.name}:{.emptyDir}{.persistentVolumeClaim.claimName}{"\n"}{end}'
#   grafana-data:grafana-pvc (emptyDir у тома нет)
kubectl -n monitoring get pvc grafana-pvc \
  -o jsonpath='{.spec.resources.requests.storage}{" "}{.spec.storageClassName}{" "}{.status.phase}{"\n"}'  # 1Gi topolvm-thin-retain Bound
kubectl -n monitoring get svc grafana-service -o jsonpath='{.spec.ports[0].port}{"\n"}'   # 3000
kubectl -n monitoring get statefulset grafana 2>&1 | tail -1                            # NotFound (сабчарт выключен)
kubectl -n monitoring get grafanadatasource -o jsonpath='{range .items[*]}{.spec.datasource.uid}{" "}{.spec.datasource.type}{"\n"}{end}' | sort
#   loki loki / prometheus prometheus / tempo tempo
kubectl -n monitoring get grafanadashboard --no-headers | wc -l                          # 35
kubectl -n monitoring get grafanadashboard -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.conditions[?(@.type=="DashboardSynchronized")].status}{"\n"}{end}' | rg -c 'True'
kubectl -n monitoring get cm grafana-ini -o jsonpath='{.data.grafana\.ini}' | rg -A3 '\[auth.generic_oauth\]'
kubectl -n monitoring get secret grafana-admin-credentials \
  -o jsonpath='{.data.GF_SECURITY_ADMIN_PASSWORD}' | base64 -d | shasum -a 256
kubectl -n monitoring get secret grafana-admin \
  -o jsonpath='{.data.admin-password}' | base64 -d | shasum -a 256   # хеши совпадают (пароль перенесён)
# дашборды видны в Grafana (port-forward svc/grafana-service 3000:3000)
curl -s -u admin:<пароль> 'http://localhost:3000/api/search?type=dash-db&limit=200' | jq -r '.[].uid' | rg 'nuc8-|hubble'
curl -s -u admin:<пароль> 'http://localhost:3000/api/search?query=Hubble' | jq -r '.[].title'   # 4 дашборда
```

Ожидаемо (`29.12.2026`): оператор `1/1 Running` из офлайн-образа
`ghcr.io/grafana/grafana-operator:v5.26.0@sha256:f7051c56…` (14 CRD
`grafana.integreatly.org/v1beta1`); `Grafana` CR `GrafanaReady=True`,
`version 13.4.0`; том `grafana-data` — PVC `grafana-pvc` (не `emptyDir`),
PVC `1Gi topolvm-thin-retain Bound`; Service `grafana-service:3000`
(StatefulSet `grafana` — `NotFound`); 3 `GrafanaDatasource` и 35
`GrafanaDashboard` (28 штатных `monitoring-kube-prometheus-*` + 4 Hubble + 3
кастомных), все `DashboardSynchronized=True`; datasource `alertmanager`
отсутствует; `grafana-ini` содержит `[auth.generic_oauth]` с `enabled = true`,
`client_id = grafana`, `role_attribute_strict = true`,
`tls_client_ca = /etc/grafana/certs/letsencrypt-root-x1.crt`; хеши
break-glass пароля в `grafana-admin-credentials` и `grafana-admin` совпадают;
в Grafana 35 дашбордов, из них 4 Hubble и `nuc8-bgp`,
`nuc8-network-health`, `nuc8-hardware-health`; импорт-скриптов и
`*-dashboard.json` в репозитории нет. Дашборды `dev-raspisatr`
(`raspisatr-overview`, `raspisatr-webui`) доставляются `GrafanaDashboard` CR в
`dev-raspisatr` из репозитория raspisatr (`deploy/k8s`) — оператор смотрит оба
namespace (`WATCH_NAMESPACE=monitoring,dev-raspisatr`).

```bash
# LAN-вход мониторинга: один Gateway/один LB-IP 192.168.88.212 на оба hostname
kubectl -n monitoring get gateway monitoring-gateway \
  -o jsonpath='{.status.addresses[0].value}'; echo    # 192.168.88.212
kubectl -n monitoring get httproute
# grafana, alertmanager, grafana-http-redirect, alertmanager-http-redirect — Accepted=True
for h in grafana.homelab.lan alertmanager.homelab.lan; do
  for u in / /api/v2/status; do
    curl -sk -o /dev/null -w "$h$u -> %{http_code}\n" \
      --resolve $h:443:192.168.88.212 "https://$h$u"
  done
  echo | openssl s_client -connect 192.168.88.212:443 -servername $h 2>/dev/null \
    | openssl x509 -noout -subject -issuer   # SNI выбирает сертификат своего hostname
  curl -s -o /dev/null -w "%{http_code} %{redirect_url}\n" \
    --resolve $h:80:192.168.88.212 "http://$h/"
done
getent hosts grafana.homelab.lan alertmanager.homelab.lan   # оба → 192.168.88.212
kubectl get svc -A -o json | jq -r '[.items[]|select(.status.loadBalancer.ingress[0].ip=="192.168.88.213")]|length'  # 0
```

Ожидаемо (проверено `20.12.2026`): Gateway `monitoring-gateway` с LB-IP
`192.168.88.212` (`Programmed=True`), все 4 HTTPRoute `Accepted=True
ResolvedRefs=True`; `grafana.homelab.lan/login` — `200` (`/` → `302` на логин),
`alertmanager.homelab.lan/` и `/api/v2/status` — `200`; SNI отдаёт
`CN=grafana.homelab.lan` и `CN=alertmanager.homelab.lan` с `issuer=CN=homelab-ca`;
редирект для обоих — `301 https://<host>:443/`; чужой Host — `400`; в WAN
`.212` не публикуется (нет dst-nat на MikroTik); `.213` в пуле свободен (0
сервисов); доставка алертов не менялась.

```bash
# Hubble: метрики, алерты и LAN-вход UI
kubectl -n kube-system get deploy hubble-relay -o jsonpath='{.spec.replicas}{"\n"}'  # 2
kubectl -n kube-system get pods -l k8s-app=hubble-relay \
  -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase
# два пода Running на nuc1/nuc2
kubectl -n kube-system get pods -l k8s-app=hubble-ui \
  -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase
# один под Running на nuc1/nuc2
kubectl -n kube-system get cm cilium-config -o jsonpath='{.data.hubble-metrics}{"\n"}'
# dns:query;ignoreAAAA drop tcp flow icmp http
kubectl get servicemonitors -A -l release=monitoring | rg hubble
# kube-system/hubble, kube-system/hubble-relay
kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481 &
curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up%7Bnamespace%3D%22kube-system%22%2Cservice%3D~%22hubble-metrics%7Chubble-relay-metrics%22%7D' \
  | jq -r '.data.result[] | "\(.metric.service) \(.metric.instance) \(.value[1])"' | sort
# 3× hubble-metrics (10.10.200.11-13:9965) и 2× hubble-relay-metrics (...:9966), все 1
for q in hubble_flows_processed_total hubble_dns_queries_total hubble_drop_total \
         hubble_tcp_flags_total hubble_icmp_total hubble_http_requests_total; do
  curl -sG 'http://localhost:8481/select/0/prometheus/api/v1/query' \
    --data-urlencode "query=count($q)" | jq -r '"\(.status) \(.data.result[0].value[1] // "none")"'
done
kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080 &
curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] | select(.name=="hubble.rules") | .rules[].name' | sort
# 5 алертов: HubbleDNSFailureRateHigh, HubbleDropRateHigh, HubbleHTTP5xxRateHigh,
#            HubbleMetricsAbsent, HubbleMetricsTargetDown
curl -sk --resolve alertmanager.homelab.lan:443:192.168.88.212 \
  'https://alertmanager.homelab.lan/api/v2/alerts?active=true' \
  | jq -r '.[].labels.alertname' | rg '^Hubble' || echo 'no active Hubble alerts'
# UI из LAN
curl -sk -o /dev/null -w '%{http_code}\n' \
  --resolve hubble.homelab.lan:443:192.168.88.212 https://hubble.homelab.lan/   # 200
curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' \
  --resolve hubble.homelab.lan:80:192.168.88.212 http://hubble.homelab.lan/
# 301 https://hubble.homelab.lan:443/
echo | openssl s_client -connect 192.168.88.212:443 -servername hubble.homelab.lan 2>/dev/null \
  | openssl x509 -noout -subject -issuer   # CN=hubble.homelab.lan, issuer CN=homelab-ca
getent hosts hubble.homelab.lan            # 192.168.88.212 (LAN DNS MikroTik)
kubectl -n monitoring get grafanadashboard -o name | rg hubble       # 4 CR (configMapRef на CM чарта Cilium)
curl -sk -u admin:<пароль> --resolve grafana.homelab.lan:443:192.168.88.212 \
  'https://grafana.homelab.lan/api/search?query=Hubble' | jq -r '.[].title'  # ≥4
```

Ожидаемо (проверено `21.12.2026`): `hubble-relay` ×2 (`nuc1`/`nuc2`), `hubble-ui`
×1, `Hubble Relay: OK` в `cilium status`; цели `hubble-metrics`/`hubble-relay-metrics`
все `up=1`; в VictoriaMetrics есть серии `hubble_flows_processed_total`,
`hubble_dns_queries_total`/`hubble_dns_responses_total`, `hubble_drop_total`,
`hubble_tcp_flags_total`, `hubble_icmp_total`, `hubble_http_requests_total`,
`hubble_http_responses_total`; группа `hubble.rules` — 5 правил, активных
алертов Hubble нет; UI отвечает `200` с сертификатом `homelab-ca`, HTTP
редиректит `301` на `https://hubble.homelab.lan:443/`; 4 дашборда Hubble видны
в Grafana. Тестовый алерт по метрике Hubble (удалить после проверки):

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: hubble-smoke-test
  namespace: monitoring
  labels:
    release: monitoring
spec:
  groups:
    - name: hubble-smoke-test
      rules:
        - alert: HubblePipelineTest
          expr: sum(hubble_flows_processed_total) * 0 + 1
          for: 1m
          labels:
            severity: warning
```

```bash
kubectl apply -f hubble-smoke-test.yaml
# через ~2–3 минуты (VMRule, оценка 30s, for 1m, group_wait 30s):
kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-alertmanager 9093:9093 &
curl -s localhost:9093/api/v2/alerts | jq -r '.[].labels.alertname' | sort -u | rg HubblePipelineTest
kubectl -n monitoring delete prometheusrule hubble-smoke-test
```

Проверено `21.12.2026`: алерт `HubblePipelineTest` появился в Alertmanager;
после удаления правила алерт резолвится по `resolve_timeout` 5m.

```bash
# Метрики переживают перезапуск пода хранилища
kubectl -n monitoring delete pod vmstorage-metrics-0
kubectl -n monitoring wait --for=condition=Ready pod/vmstorage-metrics-0 --timeout=120s
# (StatefulSet создаётся с OnDelete — kubectl rollout status для него недоступен)
```

Ожидаемо (`19.12.2026`): под `vmstorage-metrics-0` снова `Running` (тот же PVC
`vmstorage-db-vmstorage-metrics-0` на ноде `nuc2`), метрики доступны через
`vmselect`, PVC в статусе `Bound`.

Тестовый алерт (гарантированно `firing`, удалить после проверки):

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: observability-smoke-test
  namespace: monitoring
  labels:
    release: monitoring
spec:
  groups:
    - name: observability-smoke-test
      rules:
        - alert: ObservabilitySmokeTestAlert
          expr: vector(1)
          for: 0m
          labels:
            severity: warning
            namespace: monitoring
          annotations:
            summary: "Smoke test alert for centralized-observability"
```

```bash
kubectl apply -f test-rule.yaml
kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-alertmanager 9093:9093 &
# через ~60–90 с (конвертация PrometheusRule → VMRule, оценка 30s, group_wait 30s):
curl -s localhost:9093/api/v2/alerts | jq -r '.[]|select(.labels.alertname=="ObservabilitySmokeTestAlert")|.labels.alertname+" ns="+.labels.namespace'
# ObservabilitySmokeTestAlert ns=monitoring
kubectl delete -f test-rule.yaml
```

Проверено `29.12.2026`: правило конвертируется в `VMRule`, VMAlert загружает
группу `observability-smoke-test` (`state: firing`), алерт
`ObservabilitySmokeTestAlert` появляется в Alertmanager и доставляется в
Telegram через под-выход `tg-egress` (change `alertmanager-telegram-tg-egress`).
Проверка доставки:

```bash
kubectl -n monitoring port-forward pod/alertmanager-monitoring-kube-prometheus-alertmanager-0 9093:9093 &
curl -s localhost:9093/metrics | rg 'alertmanager_notifications_(total|failed_total)\{integration="telegram"\}'
# alertmanager_notifications_total{integration="telegram"} ≥ 1,
# все alertmanager_notifications_failed_total{integration="telegram",reason="..."} = 0
kubectl -n monitoring port-forward pod/alertmanager-monitoring-kube-prometheus-alertmanager-0 9093:9093 \
  >/dev/null 2>&1 || true
kubectl -n tg-egress get pods -l app.kubernetes.io/name=raspisatr-tg-egress
```

Сообщение приходит в чат дежурного Telegram от бота (токен и `chat-id` — в
Secret `monitoring/alertmanager-telegram`, вне git); прокси транспорта —
`tg-egress.tg-egress.svc.cluster.local:1080`.

Отказ одной ноды (`nuc1`; проверено `19.12.2026` остановкой
`kubelet`+`containerd` на `nuc1` — `systemctl stop kubelet containerd`, возврат —
`systemctl start containerd && sleep 5 && systemctl start kubelet`; **только
одна нода за раз**, etcd-кворум 2/3):

```bash
kubectl get nodes
kubectl -n monitoring get pods -l app.kubernetes.io/name=vmstorage \
  -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase
kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481 &
curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.status'
kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080 &
curl -s localhost:8080/api/v1/rules | jq -r '.status'
```

Ожидаемо: `nuc1` переходит в `NotReady`, API через VIP (`192.168.88.2:6443`)
остаётся доступным (лидер kube-vip на `nuc2`/`nuc3`), `vmstorage`/`vminsert`/
`vmselect`/`vmagent`/`vmalert`/`alertmanager` на `nuc2` продолжают работать,
запросы `vmselect` — `success` (при необходимости с `isPartial`), правила
VMAlert — `success`; тестовый алерт, сработавший во время недоступности `nuc1`,
виден в `/api/v2/alerts` живого экземпляра Alertmanager на `nuc2`. После
возврата `nuc1` — все ноды `Ready`, поды и PVC вернулись на `nuc1`.

> `KubeNodeNotReady` имеет `for: 15m` и при коротком (~2–3 мин) отказе не
> успевает сработать — для проверки доставки используется тестовое правило,
> реагирующее на пропажу `up{job="node-exporter"}`.

Закрытость из WAN:

```bash
# на MikroTik: /ip/firewall/nat/print — правила dst-nat на 192.168.88.212 нет
curl -m 5 -k https://192.168.88.212/     # с внешнего адреса — timeout
```

Ожидаемо: dst-nat на `.212` отсутствует, снаружи `.212` недоступен; публичный
Gateway `.220` не менялся.

```bash
# Вход Grafana через Keycloak (SSO, change grafana-sso-keycloak) —
# конфигурация, редирект и break-glass администратор:
kubectl -n monitoring get cm grafana-ini -o jsonpath='{.data.grafana\.ini}' | rg -A18 '\[auth.generic_oauth\]'   # ConfigMap создаёт Grafana Operator (change grafana-operator)
kubectl -n monitoring get secret grafana-oauth -o jsonpath='{.data.GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET}' | wc -c
kubectl -n monitoring get cm grafana-oauth-ca -o go-template='{{len (index .data "letsencrypt-root-x1.crt")}}{{"\n"}}'
# 302 на Keycloak с redirect_uri=https://grafana.homelab.lan/login/generic_oauth
curl -sk -o /dev/null -w '%{http_code} %{redirect_url}\n' \
  --resolve grafana.homelab.lan:443:192.168.88.212 https://grafana.homelab.lan/login/generic_oauth
# break-glass локальный admin (basic auth) — работает независимо от Keycloak
curl -sk -u "admin:<admin-password>" https://grafana.homelab.lan/api/user | jq '{login,isGrafanaAdmin}'
# роли пользователей в организации Grafana
curl -sk -u "admin:<admin-password>" https://grafana.homelab.lan/api/org/users \
  | jq -c '.[]|{login,role}'
# клиент и группа в живом realm Keycloak (Admin REST, токен — из keycloak-admin в master)
curl -fsS -H "Authorization: Bearer $ADMIN_TOKEN" \
  'https://sso.homelab.lan/admin/realms/homelab/clients?clientId=grafana' \
  | jq '.[0]|{clientId,publicClient,redirectUris,defaultClientScopes}'
curl -fsS -H "Authorization: Bearer $ADMIN_TOKEN" \
  'https://sso.homelab.lan/admin/realms/homelab/groups?search=grafana-users' | jq -c '[.[].name]'
```

Ожидаемо (проверено `24.12.2026`; после change `grafana-operator` конфигурация
перенесена 1:1 из values в `Grafana` CR `monitoring/grafana` → ConfigMap
`grafana-ini`, 29.12.2026): в `grafana.ini` — `enabled = true`,
`client_id = grafana`, `role_attribute_strict = true`,
`tls_client_ca = /etc/grafana/certs/letsencrypt-root-x1.crt`, `allow_sign_up = true`,
`tls_skip_verify_insecure` отсутствует; длина значения Secret `grafana-oauth`
больше нуля; ConfigMap `grafana-oauth-ca` содержит `homelab-ca.crt` (`1789`
байт); `/login/generic_oauth` → `302` на
`https://sso.homelab.lan/realms/homelab/protocol/openid-connect/auth?...client_id=grafana&redirect_uri=https%3A%2F%2Fgrafana.homelab.lan%2Flogin%2Fgeneric_oauth...`;
`/api/user` под локальным admin — `200`, `login: admin`, `isGrafanaAdmin:
true`; клиент `grafana` — `publicClient: false`,
`defaultClientScopes: [profile, groups, email]`, группа `grafana-users` есть.

Проверка входа и ролей (браузер из LAN, либо curl с cookie-jar —
Authorization Code через форму Keycloak; тестовые пользователи заводятся в
Keycloak через Admin REST с `emailVerified: true` и удаляются после проверки):

| Пользователь | Группы Keycloak | Ожидаемо в Grafana (`/api/org/users`) |
|---|---|---|
| `gv-test` | `grafana-users` | запись `login=gv-test`, `role=Viewer`, `isGrafanaAdmin=false` |
| `ga-test` | `k8s-admins` (или обе группы) | запись `login=ga-test`, `role=Admin`, `isGrafanaAdmin=false` |
| `gn-test` | нет | входа нет: callback → `302 /login` без cookie `grafana_session`, `/api/user` → `401`, записи в `/api/org/users` нет |

Дополнительно (проверено `24.12.2026`): `gv-test` входит и создаётся его
учётная запись (первый вход), повторный вход не дублирует запись (в
`/api/org/users` одна строка `gv-test`); после входа
`curl -sk -b <cookies> -o /dev/null -w '%{http_code} %{redirect_url}'
https://grafana.homelab.lan/logout` → `302` на
`https://sso.homelab.lan/realms/homelab/protocol/openid-connect/logout?id_token_hint=...&post_logout_redirect_uri=https%3A%2F%2Fgrafana.homelab.lan%2Flogin`
(сессия Keycloak завершается). Удаление учётки Grafana:
`DELETE /api/admin/users/<userId>` (id — из `/api/org/users`), для Keycloak —
`DELETE /admin/realms/homelab/users/{id}`.

### Сеть, питание (RAPL), Wi-Fi/NIC-телеметрия и метрики Cilium

Change `network-and-power-monitoring` (после `helm upgrade` monitoring и cilium):

```bash
# 1) node-exporter: 2 контейнера (node-exporter + textfile-collector) на каждой ноде
kubectl -n monitoring get ds monitoring-prometheus-node-exporter   # DESIRED 3 READY 3
kubectl -n monitoring get pods -l app.kubernetes.io/name=prometheus-node-exporter \
  -o jsonpath='{range .items[*]}{.spec.nodeName}{" "}{range .spec.containers[*]}{.name}{","}{end}{"\n"}{end}'
# nuc1 node-exporter,textfile-collector

# 2) RAPL: пакет/psys по 3 ноды, core — 3, dram/uncore — 2 (только nuc1/nuc2)
kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481 &
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' \
  --data-urlencode 'query=count by (__name__)({__name__=~"node_rapl_.*_joules_total"})'
# package=3, psys=3, core=3, dram=2, uncore=2
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' \
  --data-urlencode 'query=sum by (instance)(rate(node_rapl_package_joules_total[5m]))'
# 3 серии, ватты > 0 (27.12.2026: 11.2 / 5.5 / 2.3 Вт)

# 3) textfile-метрики (Wi-Fi, NIC, BQL)
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=node_wifi_level_dbm'
# 3 серии: wlp0s20f3 (nuc1/nuc2), wlo1 (nuc3), значения -42..-48
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=node_netdev_rx_crc_errors_total{device="eno1"}'
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=node_netdev_tx_queue_limit_bytes{device="eno1"}'
# по 3 серии; limit > 0, inflight >= 0, stall_total = 0
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=time() - timestamp(node_wifi_level_dbm)'
# возраст серий < 60 секунд

# 4) метрики cilium-agent (:9962)
kubectl -n kube-system get servicemonitor cilium-agent   # AGE > 0
kubectl -n kube-system get svc cilium-agent             # headless, 9962/TCP
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=count(up{job="cilium-agent"})'
# 3
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/series' \
  --data-urlencode 'match[]=cilium_drop_count_total' --data-urlencode 'start=-15m'
# непустой список (reason=..., direction=..., node=nuc1/nuc2/nuc3)

# 5) правила алертов
kubectl -n monitoring get vmrule network-monitoring.rules   # STATUS operational
kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080 &
curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] |
  select(.name | startswith("network-")) | .rules[] | [.name,.health] | @tsv'
# 19 правил, все health=ok, в штате state=inactive

# 5b) скорость линка: все проводные eno1 = 1 Гбит/с (125000000 Б/с),
#     NetworkLinkSpeedLow не горит (change alert-link-speed-degradation)
kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481 &
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' \
  --data-urlencode 'query=node_network_speed_bytes{job="node-exporter",device=~"eno1|enp.*|eth.*"}'
# 3 серии: eno1 на nuc1/nuc2/nuc3, значение 125000000 (1 Гбит/с = 125e6 Б/с)
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' \
  --data-urlencode 'query=(node_network_speed_bytes{job="node-exporter",device=~"eno1|enp.*|eth.*"} < 125000000 and node_network_speed_bytes{job="node-exporter",device=~"eno1|enp.*|eth.*"} > 0) * on(instance) group_left(nodename) node_uname_info'
# пустой вектор; при любой скорости ниже 1 Гбит/с (100 Мбит/с и ниже) — серия с nodename и device

# 6) дашборды
# ВАЖНО (change grafana-operator): import-dashboard.sh и *-dashboard.json удалены —
# дашборды применяются как GrafanaDashboard CR (kubectl/Argo CD, оператор сам
# сверяет с Grafana). Проверка:
kubectl apply --dry-run=client -f k8s/monitoring/grafana-dashboards/custom.yaml   # 3 CR without changes
curl -s -u admin:<пароль> 'http://grafana-service.monitoring.svc:3000/api/search?type=dash-db&limit=200' \
  | jq -r '.[].uid' | rg 'nuc8-bgp|nuc8-network-health|nuc8-hardware-health'   # все три (через port-forward)
```

### BGP (Cilium BGP Control Plane)

Change `bgp-monitoring` (метрики `cilium_bgp_control_plane_*` с `:9962`
скрейпятся с change `network-and-power-monitoring`):

```bash
# 1) Правила (4 алерта в группе bgp.rules)
kubectl -n monitoring get vmrule bgp-monitoring.rules   # STATUS operational
kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080 &
curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] |
  select(.name=="bgp.rules") | .rules[] | [.name,.health,.state] | @tsv'
# CiliumBGPSessionDown ok inactive
# CiliumBGPNoAdvertisedRoutes ok inactive
# CiliumBGPReconcileSlow ok inactive
# CiliumBGPMetricsAbsent ok inactive

# 2) Метрики: 3 сессии = 1 (Up), анонсы 5 маршрутов на ноду
kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481 &
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' \
  --data-urlencode 'query=cilium_bgp_control_plane_session_state'
# 3 серии: node=nuc1/nuc2/nuc3, neighbor=192.168.88.1:179, neighbor_asn=64512, local_asn=64513, value=1
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' \
  --data-urlencode 'query=cilium_bgp_control_plane_advertised_routes'
# 3 серии по 5 (afi=ipv4, safi=unicast)

# 3) Дашборд
# дашборд nuc8-bgp — GrafanaDashboard CR (k8s/monitoring/grafana-dashboards/custom.yaml),
# проверка: kubectl -n monitoring get grafanadashboard nuc8-bgp -o jsonpath='{.status.conditions}'
```

**Ожидаемо (проверено 27.12.2026):** `bgp-monitoring.rules` — `operational`,
4 правила `health=ok`, `state=inactive`; сессии Up на всех трёх нодах,
advertised_routes = 5; дашборд `nuc8-bgp` импортирован.

**Ожидаемо (проверено 27.12.2026):** `node_rapl_*` — 5 имён метрик;
`node_wifi_level_dbm` — 3 серии (`-46`/`-45`/`-42`);
`node_netdev_tx_queue_limit_bytes{device="eno1"}` — 3 серии
(`15140`/`30634`/`21953`); `count(up{job="cilium-agent"})` = `3`;
`network-monitoring.rules` — `operational`, все 19 правил `health=ok`;
`node_network_speed_bytes{device="eno1"}` — 3 серии по `125000000`,
`NetworkLinkSpeedLow` — `ok`, `inactive`.

## Как приложению отправлять телеметрию (OTLP)

Внутрикластерный контракт приёма (ClusterIP, наружу не публикуется):

| Сигнал | Эндпоинт |
|---|---|
| OTLP gRPC (метрики/логи/трейсы) | `otel-gateway.monitoring.svc.cluster.local:4317` |
| Метрики самого Collector'а | `:8888/metrics` (scrape VMAgent) |

Приём OTLP — только по gRPC: протокол `http` в `receivers.otlp.protocols` не
включён, порт `4318` в Service отсутствует (change `fix-otel-otlp-grpc-only`).
Экспорт из `otel-gateway`: метрики → `prometheus_remote_write`
(`vminsert-metrics:8480/insert/0/prometheus/api/v1/write`, VictoriaMetrics),
логи → `otlp_http/loki` (`loki:3100/otlp`, Loki), трейсы → `otlp_grpc/tempo`
(`tempo:4317`, Tempo).

Переменные окружения для приложения (OpenTelemetry SDK):

```yaml
env:
  - name: OTEL_EXPORTER_OTLP_ENDPOINT
    value: http://otel-gateway.monitoring.svc.cluster.local:4317
  - name: OTEL_EXPORTER_OTLP_PROTOCOL
    value: grpc
  - name: OTEL_SERVICE_NAME
    value: my-app
```

Логи подов собираются **без изменений приложения**: `otel-agent` читает
`/var/log/pods` на каждой ноде и шлёт в Loki с метками
`namespace/pod/container/node`.

Логи, присланные приложением по OTLP **напрямую** в `otel-gateway` (без
`file_log`, только с `service.name`/`deployment.environment`),
`transform/loki_labels` шлюза помечает `namespace="otlp-direct"` (change
`fix-otel-logs-loki-label-fallback`): Loki индексирует только
`namespace/pod/container/node` и иначе отклоняет поток целиком (`400 at least
one label pair is required per stream`). Реальное значение `namespace`, если
приложение его передало, не подменяется; метки `pod`/`container`/`node` у таких
логов отсутствуют, `service.name` и прочие атрибуты остаются в structured
metadata: `{namespace="otlp-direct"} | service_name="api"`.

Минимальные smoke-проверки (порт-форварды `svc/otel-gateway 4317:4317`,
`svc/vmselect-metrics 8481:8481`, `svc/tempo 3200:3200`, `svc/loki 3100:3100`;
для `grpcurl` нужен каталог `opentelemetry-proto` v1.5.0 на рабочей машине:
`git clone --depth 1 --branch v1.5.0 https://github.com/open-telemetry/opentelemetry-proto /tmp/opentelemetry-proto`;
рефлексии у OTLP-приёмника нет, поэтому proto передаётся через `-proto`):

```bash
OTEL_PROTO=/tmp/opentelemetry-proto

# Метрика: otel_smoke_metric → vminsert → vmstorage → vmselect
grpcurl -plaintext -import-path "$OTEL_PROTO" \
  -proto opentelemetry/proto/collector/metrics/v1/metrics_service.proto \
  -d '{"resourceMetrics":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"otel-smoke"}}]},"scopeMetrics":[{"metrics":[{"name":"otel_smoke_metric","gauge":{"dataPoints":[{"timeUnixNano":"'$(date +%s)000000000'","asDouble":1.5}]}}]}]}]}' \
  localhost:4317 opentelemetry.proto.collector.metrics.v1.MetricsService/Export   # {"partialSuccess": {}}
curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=otel_smoke_metric'   # status success, непустой result (≤60 с)

# Трейс: фиксированный trace_id 0123456789abcdef0123456789abcdef → Tempo
# (в protobuf-JSON bytes-поля traceId/spanId кодируются base64: ASNFZ4mrze8BI0VniavN7w== / ASNFZ4mrze8=)
grpcurl -plaintext -import-path "$OTEL_PROTO" \
  -proto opentelemetry/proto/collector/trace/v1/trace_service.proto \
  -d '{"resourceSpans":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"otel-smoke"}}]},"scopeSpans":[{"spans":[{"traceId":"ASNFZ4mrze8BI0VniavN7w==","spanId":"ASNFZ4mrze8=","name":"smoke-span","kind":1,"startTimeUnixNano":"'$(date +%s)000000000'","endTimeUnixNano":"'$(date +%s)000000000'"}]}]}]}' \
  localhost:4317 opentelemetry.proto.collector.trace.v1.TraceService/Export   # {"partialSuccess": {}}
curl -s -o /dev/null -w '%{http_code}\n' localhost:3200/api/traces/0123456789abcdef0123456789abcdef   # 200

# Лог без изменений приложения: временный под, строка в stdout
kubectl run otel-log-smoke --image=docker.io/library/registry:2.8.3 --restart=Never \
  --command -- sh -c 'echo otel-log-smoke; sleep 120'
curl -sG 'http://localhost:3100/loki/api/v1/query_range' \
  --data-urlencode 'query={namespace="default"}' --data-urlencode 'limit=5'   # строка otel-log-smoke ≤60 с
kubectl delete pod otel-log-smoke

# Лог, присланный приложением напрямую по OTLP (без namespace/pod/container/node):
# transform/loki_labels шлюза → namespace="otlp-direct" (change fix-otel-logs-loki-label-fallback)
grpcurl -plaintext -import-path "$OTEL_PROTO" \
  -proto opentelemetry/proto/collector/logs/v1/logs_service.proto \
  -d '{"resourceLogs":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"otel-logs-smoke"}}]},"scopeLogs":[{"scope":{"name":"smoke"},"logRecords":[{"timeUnixNano":"'$(date +%s)000000000'","severityNumber":9,"severityText":"INFO","body":{"stringValue":"smoke: otlp log without namespace label"}}]}]}]}' \
  localhost:4317 opentelemetry.proto.collector.logs.v1.LogsService/Export   # {"partialSuccess": {}}
curl -sG 'http://localhost:3100/loki/api/v1/query_range' \
  --data-urlencode 'query={namespace="otlp-direct"}' --data-urlencode 'limit=5'   # status success, запись тестового лога ≤60 с
kubectl -n monitoring logs deploy/otel-gateway-collector --since=10m | rg 'at least one label pair|dropped_items'   # пусто (ранее — 400 и дропы)
```

Проверено `19.12.2026`: `otel_smoke_metric` появилась в VictoriaMetrics
(`job=otel-smoke`), трейс вернул `200` и спан `smoke-span`; лог `otel-log-smoke`
найден в Loki с метками namespace/pod/container/node. Повторно по gRPC
`01.01.2027` после change `fix-otel-otlp-grpc-only`: `grpcurl` на `:4317`
вернул `partialSuccess {}` для метрики и трейса, `otel_smoke_metric` в VM
(значение `1.5`), трейс в Tempo `200`, логи `monitoring` поступают в Loki
(`otel-agent` → gateway → `/otlp/v1/logs`), порт `4318` в Service отсутствует.

Проверено `01.01.2027` (change `fix-otel-logs-loki-label-fallback`):
`transform/loki_labels` добавлен в пайплайн `logs` `otel-gateway`
(`processors: [memory_limiter, resource, transform/loki_labels, batch]`).
`grpcurl` `LogsService/Export` с `service.name=otel-logs-loki-fallback-smoke`
без `namespace` вернул `partialSuccess {}`, запись найдена в Loki под
`{namespace="otlp-direct"}` (`sum(count_over_time({namespace="otlp-direct"}[10m]))`
= `24` — логи `api`/приложений `dev-raspisatr`), в логах
`otel-gateway-collector` за 15 минут ни одного `at least one label pair is
required per stream`/`dropped_items`; логи `otel-agent` по-прежнему с
`namespace/pod/container/node` (`{namespace="monitoring"}` — 3728 записей за
10 минут, серия `{namespace="otlp-direct"}` — только `namespace`, без
`container`/`pod`).

## Сетевая политика OTLP-приёмника

`k8s/monitoring/otel-gateway-network-policy.yaml` — `CiliumNetworkPolicy`
`monitoring/otel-gateway-ingress` (change `otel-gateway-ingress-policy`)
выбирает только поды `otel-gateway` (`app.kubernetes.io/instance:
monitoring.otel-gateway`). После применения ingress на них default-deny:

- `4317/TCP` (OTLP gRPC) — от любого пода любого namespace
  (`fromEndpoints: [{}]`) и от `cluster`/`host` (`otel-agent` на каждой ноде,
  приложения, `kubectl port-forward` с ноды);
- `8888/TCP` (метрики Collector'а) — только из `monitoring` (`VMAgent`,
  ServiceMonitor `otel-gateway`) и с `host` (port-forward для диагностики);
- egress не ограничивается; прочие ingress-порты gateway закрыты.

```bash
kubectl apply -f k8s/monitoring/otel-gateway-network-policy.yaml
kubectl -n monitoring get cnp otel-gateway-ingress -o jsonpath='{.status.conditions[?(@.type=="Valid")].status}{"\n"}'   # True

# Из произвольного пода (не monitoring): 4317 доступен, 8888 — нет
kubectl -n default run netpol-smoke --image=docker.io/library/busybox:1.38.0 --restart=Never --rm -i --command -- sh -c '
  for p in 4317 8888; do nc -w 2 otel-gateway.monitoring.svc.cluster.local $p </dev/null >/dev/null 2>&1 && echo "$p reachable" || echo "$p blocked"; done'

# Скрейп метрик из monitoring сохранён (порт-форвард svc/vmselect-metrics 8481:8481)
curl -s 'localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=up{job="otel-gateway"}'   # значение 1
```

Проверено `01.01.2027`: `Valid`=`True`, из `default` `4317` reachable, `8888`
blocked; из `monitoring` оба порта reachable; `up{job="otel-gateway"}` = `1`;
`grpcurl` на `:4317` (port-forward с ноды) вернул `partialSuccess {}`, метрика
`otel_smoke_metric` (`2.5`) в VM, логи `monitoring` в Loki продолжают поступать,
в логах gateway ошибок нет.

## Доставка в закрытом контуре

Чарты (`--version` обязателен): `kube-prometheus-stack-96.8.1.tgz`,
`victoria-metrics-operator-0.69.0.tgz`,
`opentelemetry-operator-0.132.0.tgz`, `loki-7.7.0.tgz`, `tempo-3.2.2.tgz`
(в `images/onprem/build.sh` и `images/cloud/scripts/05-assets.sh`; на ноде —
`/opt/offline/charts/`).

Образы (дайджесты в `images/common/images.list`; блок VictoriaMetrics — 7
образов: `operator`/`config-reloader`, `vmagent`, `vmalert`, `vmselect`,
`vminsert`, `vmstorage` v1.158.0):

```bash
# залить те же образы в приватный registry текущего кластера (insecure HTTP)
crane copy --insecure docker.io/victoriametrics/vmstorage:v1.158.0-cluster \
  192.168.88.210:5000/victoriametrics/vmstorage:v1.158.0-cluster
# …и остальные образы из блоков «Централизованная наблюдаемость» и
# «VictoriaMetrics» images.list
```

## Полезные параметры

| Параметр | Где | Значение |
|---|---|---|
| Хранилище метрик | `victoriametrics.yaml` (`VMCluster` `metrics`) | `replicationFactor: 2`, `retentionPeriod: 15d`, `vmstorage` ×2 по PVC 10Gi `topolvm-thin-retain` (anti-affinity + `nodeAffinity` `nuc1`/`nuc2`, CPU `requests 200m`/`limits 1500m` — снят `CPUThrottlingHigh` 23–27%, change `fix-valkey-exporter-throttling-and-alert-pod`), `vminsert` (Recreate/rolling `maxUnavailable: 1`, иначе дедлок выката при hard anti-affinity) и `vmselect` ×2 (`nuc1`/`nuc2`, CPU `requests 200m`/`limits 2000m` — 2 CPU → `GOMAXPROCS=2`, дефолтный `-search.maxConcurrentRequests=4`; change `fix-monitoring-load-and-cpu-limits`), `dedup.minScrapeInterval: 30s` |
| Сбор метрик | `victoriametrics.yaml` (`VMAgent` `scraper`) | 2 реплики, `scrapeInterval: 30s` (глобальный; у ServiceMonitor'ов с явным `interval` — свои значения), селекторы `release: monitoring` во всех namespace, `remoteWrite` → `vminsert-metrics:8480/insert/0/prometheus` |
| Правила алертов | `victoriametrics.yaml` (`VMAlert` `ruler`) | 2 реплики, `evaluationInterval: 30s`, CPU `requests 100m`/`limits 1000m`, `datasource` → `vmselect-metrics:8481/select/0/prometheus`, правило-селектор `release: monitoring`, `rollingUpdate.maxUnavailable: 1` (иначе hard anti-affinity + `maxSurge: 1` дают дедлок выката), notifiers → обе реплики `alertmanager-...-{0,1}.alertmanager-operated:9093` (не ClusterIP: Alertmanager не gossip-ит сами алерты; при смене `replicas` обновить список) |
| Ссылка Source алертов | `victoriametrics.yaml` (`VMAlert` `ruler.spec.extraArgs`) | `external.url: https://grafana.homelab.lan`, `external.alert.source` — шаблон Grafana Explore с `datasource: prometheus`, выражением алерта (`{{ .Expr|jsonEscape|queryEscape }}`) и `from` = `{{ .ActiveAt.UnixMilli }}`; без этих флагов `generatorURL` — локальный `http://vmalert-ruler-...:8080/vmalert/alert?...` |
| Конвертация CRD | `victoria-metrics-operator-values.yaml` | `operator.enable_converter_ownership: true` — `ServiceMonitor`/`PodMonitor`/`PrometheusRule` → `VMServiceScrape`/`VMPodScrape`/`VMRule` с ownerReferences |
| Prometheus | `kube-prometheus-stack-values.yaml` | `prometheus.enabled: false` (Prometheus выведен; CRD, правила, дашборды, ServiceMonitor'ы сохранены) |
| Alertmanager | `kube-prometheus-stack-values.yaml` | 2 реплики, `podAntiAffinity: hard`, PVC 1Gi на реплику, `podManagementPolicy: Parallel`; доставка алертов в Telegram через под-выход `tg-egress` (`telegram_configs`: `api_url: https://api.telegram.org`, `http_config.proxy_url: http://tg-egress.tg-egress.svc.cluster.local:1080`, `bot_token_file`/`chat_id_file` — ключи Secret'а `alertmanager-telegram`), шаблон `telegram.bounded.message`, receiver по умолчанию `alerts`, `Watchdog` → `null`, `inhibit_rules` и интервалы группировки штатные; алерты также видны в UI/API Alertmanager и Grafana (change `alertmanager-telegram-tg-egress`) |
| Скрейп control-plane | `victoriametrics.yaml` + values чарта | SA/Secret/ClusterRole `victoriametrics-scrape` / `victoriametrics-scrape-token` (kubelet, apiserver, controller-manager, scheduler, etcd, coredns); метрики компонентов слушают `0.0.0.0` (`10257`/`10259`/`2381`) через `kubeadm-config` (`patch-kubeadm-config-metrics.py`) и static-манифесты (`enable-control-plane-metrics.sh`) |
| Grafana datasource | `kube-prometheus-stack-values.yaml` (`grafana.operator.datasourcesEnabled: true`) | `GrafanaDatasource` CR: `prometheus` (uid `prometheus`, default) → `grafana.sidecar.datasources.url: http://vmselect-metrics.monitoring.svc:8481/select/0/prometheus`, `timeInterval: 30s`; `loki`, `tempo` — из `grafana.additionalDataSources`; `sidecar.datasources.alertmanager.enabled: false` — плагина alertmanager в Grafana 13 нет (change `grafana-operator`) |
| Textfile-коллектор | `node-textfile-collector.yaml`, `kube-prometheus-stack-values.yaml` | sidecar `textfile-collector` в node-exporter: обновление `node_extra.prom` раз в 30s (`INTERVAL=30`), CPU `requests 10m`/`limits 1000m` (снят `CPUThrottlingHigh` 66–86%, change `fix-monitoring-load-and-cpu-limits`) |
| Retention логов | `loki-values.yaml` (`loki.limits_config` / `compactor`) | `168h`, compactor `retention_enabled: true`, `delete_request_store: filesystem` |
| Лимиты Loki | `loki-values.yaml` | `ingestion_rate_mb: 10`, `ingestion_burst_size_mb: 20`, `max_streams_per_user: 5000` |
| OTLP-маппинг логов | `loki-values.yaml` (`otlp_config.resource_attributes`), `otel-collectors.yaml` (`transform/loki_labels`) | index labels `namespace`, `pod`, `container`, `node`; остальное — structured metadata; логи, присланные приложением по OTLP напрямую без `namespace`, получают fallback `namespace="otlp-direct"` (change `fix-otel-logs-loki-label-fallback`) |
| Retention трейсов | `tempo-values.yaml` (`tempo.retention`) | `168h` — чарт 3.2.x рендерит в `backend_worker.compaction.block_retention` и `backend_scheduler.provider.compaction.compaction.block_retention` |
| Tempo 3.x | `tempo-values.yaml` | чарт `grafana-community/tempo` **3.2.2** / app **3.1.2**, образ `docker.io/grafana/tempo:3.1.2` (digest в `images.list`), monolithic (live-store + backend worker/scheduler, без Kafka), PVC 10Gi `nuc2`, лимит 512Mi; `memBallastSizeMbs` удалён в Tempo 3.0, `metricsGenerator`/`tempoQuery` выключены |
| Grafana | `grafana.yaml` (`Grafana` CR), `grafana-operator-values.yaml` (чарт **5.26.0**) | оператор создаёт Deployment `grafana-deployment`, Service `grafana-service:3000`, ConfigMap `grafana-ini`, PVC `grafana-pvc` 1Gi `topolvm-thin-retain` на `nuc2`, ServiceAccount `grafana-sa`; образ `docker.io/grafana/grafana:13.4.0-distroless` по дайджесту; том `grafana-data` переопределён на PVC (дефолт оператора — `emptyDir`); `securityContext` 472:472 (`disableDefaultSecurityContext: All`); requests 100m/256Mi; `watchNamespaces: monitoring,dev-raspisatr`; сабчарт `grafana` чарта `monitoring` выключен (`grafana.enabled: false`) |
| Дашборды Grafana | `grafana-dashboards/{hubble,custom}.yaml`, `kube-prometheus-stack-values.yaml` | 35 `GrafanaDashboard` CR: 28 штатных (`grafana.operator.dashboardsConfigMapRefEnabled: true` → `configMapRef` на ConfigMap'ы чарта), 4 Hubble (`configMapRef` на CM чарта Cilium), 3 кастомных (`nuc8-bgp`, `nuc8-network-health`, `nuc8-hardware-health` — инлайн JSON); `instanceSelector.matchLabels: {dashboards: grafana}`; `resyncPeriod: 10m`; импорт-скрипты и `*-dashboard.json` удалены (change `grafana-operator`) |
| Вход Grafana (SSO) | `grafana.yaml` (`spec.config`) | Keycloak OIDC (issuer `https://sso.homelab.rupreht.ru/realms/homelab`, клиент `grafana`), роли: `k8s-admins` → Admin, `grafana-users` → Viewer, без групп — отказ (`role_attribute_strict: true`), автосоздание учётки при первом входе (`allow_sign_up: true`), `role_attribute_path` синхронизируется при каждом входе; секрет клиента — Secret `grafana-oauth` (`envFromSecret`), CA `ISRG Root X1` — ConfigMap `grafana-oauth-ca` в `/etc/grafana/certs` (`tls_client_ca: /etc/grafana/certs/letsencrypt-root-x1.crt`); `server.root_url: https://grafana.homelab.rupreht.ru/`; выход завершает сессию Keycloak (`signout_redirect_url`); публичный вход — HTTPRoute `grafana-external` (`k8s/monitoring/grafana-external-route.yaml`) на Gateway `public-gateway` `.214`, LAN-алиас `grafana.homelab.lan` на `.212` сохранён; `/admin*` снаружи — `403` (политика `keycloak-admin-private-only`), change `open-external-grafana-sso` |
| OTel Collector | `otel-collectors.yaml` | contrib 0.165.0 (digest), агент DaemonSet `otel-agent`, шлюз Deployment `otel-gateway`, `remote_write` → `vminsert-metrics` |
| LB-IP / DNS | `monitoring-gateway.yaml`, `hubble-ui-route.yaml`, `mikrotik/dns-static-{grafana,alertmanager,hubble}.rsc` | `192.168.88.212` — три hostname (`grafana.homelab.lan`, `alertmanager.homelab.lan`, `hubble.homelab.lan`), `homelab-ca`, Secret'ы `grafana-tls`/`alertmanager-tls`/`hubble-tls`, только LAN |
| Hubble | `k8s/cilium/values.yaml`, `hubble-alerts.yaml`, `hubble-ui-route.yaml`, `k8s/cilium/dns-visibility-policy.yaml` | relay ×2 (`nuc1`/`nuc2`, PDB `minAvailable: 1`), UI ×1 (`nuc1`/`nuc2`), метрики `dns:query;ignoreAAAA drop tcp flow icmp http` (:9965) и relay (:9966), ServiceMonitor'ы `release: monitoring`, 4 дашборда Hubble (ConfigMap'ы чарта → `GrafanaDashboard` CR `grafana-dashboards/hubble.yaml` с `configMapRef`), правила `hubble.rules` (warning), `dns-visibility` — L7 DNS без default-deny |
| PVC | все бэкенды | `topolvm-thin-retain`; при переполнении — `allowVolumeExpansion: true` (расширить PVC) или сократить retention |
| Секреты | вручную | `monitoring/grafana-admin` (admin-user/admin-password — источник для скриптов), `monitoring/grafana-admin-credentials` (`GF_SECURITY_ADMIN_USER`/`GF_SECURITY_ADMIN_PASSWORD` — break-glass admin `Grafana` CR, оператор сохраняет записанные значения), `monitoring/grafana-oauth` (`GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET`), `monitoring/grafana-tls`, `monitoring/alertmanager-tls`, `monitoring/hubble-tls`, `monitoring/alertmanager-telegram` (`bot-token`, `chat-id` — доставка алертов в Telegram через `tg-egress`); ConfigMap `monitoring/grafana-oauth-ca` (публичный `homelab-ca.crt`); в git только команды/placeholder |
| Мониторинг kube-proxy | `kube-prometheus-stack-values.yaml` (`kubeProxy.enabled`) | `false`: в кластере Cilium с `kubeProxyReplacement=true`, kube-proxy нет — правила `KubeProxyDown`/`KubeProxyInstanceUnreachable`, ServiceMonitor и дашборд kube-proxy отключены |

## Диагностика

| Симптом | Причина и решение |
|---|---|
| `helm upgrade monitoring` → `no matches for kind "GrafanaDashboard"/"GrafanaDatasource"` | релиз `monitoring` рендерит CR Grafana Operator, а его CRD ещё не установлены: сначала `helm upgrade --install grafana-operator … -f k8s/monitoring/grafana-operator-values.yaml` (шаг 3.5 «Установки»), затем `monitoring`; CRD 14 шт. (`grafana.integreatly.org/v1beta1`) ставятся из `crds/` чарта оператора |
| `Grafana` CR не `GrafanaReady` (`stageStatus: failed`, в `lastMessage` `failed to authenticate with instance: … connection refused`) | оператор опрашивает `grafana-service:3000` сразу после создания Deployment — при первом reconcile под мог ещё не подняться; оператор повторяет попытку, проверять `kubectl -n monitoring get grafana grafana -o jsonpath='{.status.conditions[?(@.type=="GrafanaReady")].status}'` → `True`; если долго `False` — `kubectl -n monitoring logs deploy/grafana-operator | rg -i 'grafana|error'` и `kubectl -n monitoring logs deploy/grafana-deployment --tail=50` |
| Данные Grafana теряются после рестарта пода, `grafana-pvc` пуст | в `Grafana` CR не переопределён том `grafana-data`: оператор по умолчанию монтирует `emptyDir`; проверить `kubectl -n monitoring get deploy grafana-deployment -o jsonpath='{range .spec.template.spec.volumes[*]}{.name}:{.emptyDir}{.persistentVolumeClaim.claimName}{"\n"}{end}'` → `grafana-data:grafana-pvc`; правка — `spec.deployment.spec.template.spec.volumes` в `k8s/monitoring/grafana.yaml` |
| Под `grafana-deployment` в `CrashLoopBackOff`, в логах `permission denied` на `/var/lib/grafana` | дефолтный `securityContext` оператора — `runAsUser 10001`, а distroless-образ и PVC рассчитаны на `472:472`; в CR должно быть `disableDefaultSecurityContext: All` и `securityContext` `472:472` (pod + контейнер) |
| Grafana поднялась, но пустая: нет datasource'ов/дашбордов | `instanceSelector` CR должен находить `Grafana` CR: метка `dashboards: grafana` в `k8s/monitoring/grafana.yaml` и `grafana.operator.matchLabels` в values `monitoring`; проверить `kubectl -n monitoring get grafanadatasource,grafanadashboard` и условия `DashboardSynchronized=True`, `DatasourceSynchronized=True`, логи оператора |
| Дашборд `GrafanaDashboard` в статусе `DashboardSynchronized=False` (`failed to get dashboard from configmap`) | ConfigMap'а с JSON нет: для штатных — `helm upgrade monitoring` должен рендерить ConfigMap'ы (`grafana.forceDeployDashboards: true`), для Hubble — `helm upgrade cilium` с `hubble.metrics.dashboards.enabled: true`; проверить `kubectl -n monitoring get cm <имя>` и ключ `key` в `spec.configMapRef` |
| Дашборды `raspisatr-overview`/`raspisatr-webui` пропали из Grafana | sidecar'а Grafana больше нет, дашборды `dev-raspisatr` доставляются `GrafanaDashboard` CR в `dev-raspisatr` (репозиторий raspisatr, `deploy/k8s`); оператор должен смотреть этот namespace: `kubectl -n monitoring get deploy grafana-operator -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="WATCH_NAMESPACE")].value}'` → `monitoring,dev-raspisatr`; CR — `kubectl -n dev-raspisatr get grafanadashboard` |
| Импорт дашбордов `k8s/monitoring/import-dashboard.sh` → `No such file` | скрипты и `*-dashboard.json` удалены (change `grafana-operator`): дашборды — `GrafanaDashboard` CR в `k8s/monitoring/grafana-dashboards/` (`kubectl apply -f` или Argo CD `argocd app sync grafana`) |
| `WATCH_NAMESPACE`/RBAC оператора: CR в чужом namespace не синхронизируются | оператор наблюдает только `monitoring` и `dev-raspisatr` (`watchNamespaces` в `grafana-operator-values.yaml`); новый namespace с дашбордами нужно добавить туда и `helm upgrade grafana-operator`; для CR из чужого namespace — `spec.allowCrossNamespaceImport: true` |
| `kubectl -n monitoring get pods` — `ContainerCreating` надолго | медленная загрузка образа с docker.io; прогресс — `kubectl -n monitoring describe pod <pod>` (события `Pulling/Pulled`); в закрытом контуре образы должны быть в containerd/приватном registry |
| `helm upgrade victoria-metrics-operator` → `no matches for kind "VMServiceScrape" ... ensure CRDs are installed first` | CRD ставятся из шаблонов того же релиза раньше CR; в values должно быть `crds.plain: true` (CRD из subchart `crds/` применяются Helm до шаблонов) |
| `kubectl rollout status statefulset/vmstorage-metrics` → `only available for RollingUpdate` | StatefulSet VictoriaMetrics создаётся с `OnDelete`-стратегией; готовность проверять `kubectl -n monitoring wait --for=condition=Ready pod/vmstorage-metrics-0 --timeout=120s`; после изменения `vmcluster.spec.vmstorage.resources` оператор пересоздаёт поды по одному сам (24.12.2026: `vmstorage-metrics-0` → `-1` с новым лимитом) |
| `CPUThrottlingHigh` по `vmstorage` в `monitoring` (23–27% при старом лимите 500m) | проверять квоту CPU пода: `kubectl -n monitoring get pod -l app.kubernetes.io/name=vmstorage -o jsonpath='{range .items[*]}{.metadata.name}={.spec.containers[0].resources.limits.cpu}{"\n"}{end}'` → оба `1500m`; throttling — PromQL из `k8s/raspisatr/README.md` (для `namespace="monitoring",container="vmstorage"`) должен быть < 25 |
| `CPUThrottlingHigh` по `textfile-collector` в `monitoring` (66–86% при старом лимите 100m) | проверить `kubectl -n monitoring get pod -l app.kubernetes.io/name=prometheus-node-exporter -o jsonpath='{range .items[*]}{.metadata.name}={.spec.containers[?(@.name=="textfile-collector")].resources.limits.cpu}{"\n"}{end}'` → у всех трёх `1`; в ConfigMap `node-exporter-textfile-scripts` `INTERVAL="${INTERVAL:-30}"`; throttling PromQL (5m) < 25 |
| В логах `vmselect`/`vmalert` `unexpected response code 429` / `-search.maxConcurrentRequests=2` | проверить CPU `vmselect`: `kubectl -n monitoring get pod -l app.kubernetes.io/name=vmselect -o jsonpath='{range .items[*]}{.metadata.name}={.spec.containers[0].resources.limits.cpu}{"\n"}{end}'` → `2` у обоих (2 CPU → `GOMAXPROCS=2`, дефолтный `-search.maxConcurrentRequests=4`, метрика `vm_concurrent_select_capacity` = 4); `evaluationInterval` у `vmalert` = `30s` (штатный, change `fix-monitoring-load-and-cpu-limits`) |
| В логах `vmagent`/`vmalert` старта `lookup vminsert-metrics ... no such host` | оператор создаёт `vminsert` последним (после готовности `vmstorage`/`vmselect`); предупреждения временные, исчезают после создания сервиса; если остаются — проверить `kubectl -n monitoring get svc vminsert-metrics` и статус `VMCluster` |
| В логах `vmalert`/`vmagent` ошибки скрейпа `kube-scheduler`/`kube-controller-manager`/`kube-etcd` `connection refused`, алерты `TargetDown`/`...InstanceUnreachable`/`etcd*` в `kube-system` | метрики control-plane слушают `127.0.0.1` (kubeadm-дефолт), а ServiceMonitor'ы скрейпят `InternalIP` `10.10.200.11–13`; проверить `sudo ss -ltn | rg ':(10257|10259|2381)\s'` на нодах — должно быть `0.0.0.0`/`*`; применить `python3 k8s/monitoring/patch-kubeadm-config-metrics.py` и `sudo bash enable-control-plane-metrics.sh` по одной ноде (`nuc1` → `nuc2` → `nuc3`) |
| После запуска `enable-control-plane-metrics.sh` нода на 2–3 минуты `NotReady`, `kube-apiserver` в `CrashLoopBackOff`, в `kubectl -n kube-system get pods` `etcd`/`kube-scheduler`/`kube-controller-manager` временно `Pending`/`0/1` | рестарт etcd из-за смены манифеста временно лишает локальный `kube-apiserver` etcd на `127.0.0.1:2379`: liveness-проба `500` → kubelet перезапускает apiserver → kubelet не может обновить lease/статусы; кворум etcd 2/3 сохраняется (остальные ноды `Ready`), нода восстанавливается сама за 2–3 минуты (наблюдалось на `nuc2`/`nuc3` 20.12.2026). Скрипт ждёт до 360 с (`etcd healthy`, 3 `started`, порты на `0.0.0.0`); дождаться `Node Ready` перед следующей нодой, не прерывать на середине |
| Рассинхрон: `/api/v2/alerts` у реплик Alertmanager разный (одна с алертами, вторая пустая; в LAN-UI то N алертов, то 0) | gossip-кластер Alertmanager реплицирует только silences и notification log, не сами алерты; VMAlert должен слать в каждую реплику. Проверить `kubectl -n monitoring get vmalert ruler -o jsonpath='{.spec.notifiers[*].url}'` — должны быть оба per-pod URL `...-{0,1}.alertmanager-operated:9093` (не ClusterIP `monitoring-kube-prometheus-alertmanager:9093`); см. «Проверка» |
| Запрос `vmselect` возвращает `isPartial: true` | одна из `vmstorage` недоступна (нормально при потере ноды); с `replicationFactor: 2` данные сохранены на второй ноде; после возврата ноды `isPartial` пропадает |
| Упал скрейп `apiserver`/`kubelet` (`up=0`, 401/403) | ServiceMonitor'ы чарта ссылаются на Secret `victoriametrics-scrape-token`; проверить SA/Secret/ClusterRole `victoriametrics-scrape` в `victoriametrics.yaml` (`kubectl -n monitoring get secret victoriametrics-scrape-token`) и значения `authorization.credentials.name` в values чарта |
| `otel-agent` в `CrashLoopBackOff`, в логах `storage extension 'file_storage' not found` | расширение не перечислено в `service.extensions` (в `otel-collectors.yaml` должно быть `extensions: [file_storage]`) |
| `otel-agent` в логах `pods is forbidden ... cannot list pods` | у оператора нет прав создавать RBAC коллекторов: `manager.createRbacPermissions: true`, затем `kubectl -n monitoring rollout restart deploy/opentelemetry-operator` (после рестарта появляется `ClusterRole otel-agent-monitoring-cluster-role`) |
| `otel-agent` в логах `mkdir /var/lib/otel-agent/storage: permission denied` | том offset'ов не должен быть hostPath (контейнер не root) — используется `emptyDir`; при рестарте агент начинает с конца файлов (`start_at: end`) |
| `otel-gateway` не принимает конфиг CR: `cannot unmarshal string into ... Config` | в operator 0.132.0 (v1beta1) `spec.config` — объект, а не строка YAML; так и записано в `otel-collectors.yaml` |
| Loki `/ready` отдаёт `503` сразу после старта | нормально: readiness-проба до готовности ingester; поднимается за 1–2 минуты |
| Grafana `/login` → 404/503 | Gateway ещё не запрограммирован (`kubectl -n monitoring get gateway monitoring-gateway` — `PROGRAMMED True`) или не создан Secret `grafana-tls`/`alertmanager-tls`; смотрите `kubectl -n monitoring describe gateway monitoring-gateway` |
| `getent hosts grafana.homelab.lan` пусто | не импортирован `mikrotik/dns-static-grafana.rsc` на роутере (запись только в LAN DNS) |
| `hubble-relay`/`hubble-ui` в `ImagePullBackOff` | образы Hubble не загружены в containerd нод (внешний `quay.io` из кластера недоступен): импортировать `hubble-relay:v1.20.5`, `hubble-ui:v0.13.6`, `hubble-ui-backend:v0.13.6` и алиасы digest (см. `k8s/cilium/README.md`) |
| `hubble_dns_queries_total`/`hubble_dns_responses_total` пусты | нет L7-видимости DNS: применить `kubectl apply -f k8s/cilium/dns-visibility-policy.yaml` (`enableDefaultDeny: false`, wildcard DNS на `kube-dns:53`) — без неё метрика `dns` не эмитится |
| Hubble UI `500`/`503` или `ResolvedRefs=False` у HTTPRoute `hubble` | нет `ReferenceGrant` `kube-system/hubble-ui-monitoring` (или `hubble.ui.enabled=false`): применить `kubectl apply -f k8s/monitoring/hubble-ui-route.yaml` и проверить Service `kube-system/hubble-ui` |
| Алерты Hubble не активны/не приходят | проверить `kubectl -n monitoring get prometheusrule hubble-alerts -o jsonpath='{.metadata.labels.release}'` (`monitoring`), `kubectl get vmrule -A | rg hubble`, `curl -s localhost:8080/api/v1/rules` (группа `hubble.rules`); метрики — ServiceMonitor'ы `kube-system/hubble`/`hubble-relay` с `release=monitoring` |
| `helm upgrade` падает `another operation is in progress` | прерванный `helm ... --wait` (например, долгая загрузка образа): `helm -n monitoring uninstall <release>` (PVC `Retain` сохранится) и установить заново |
| Grafana datasource `alertmanager`: `Plugin unavailable` | плагин alertmanager не входит в образ Grafana 13; на сценарии VM/Loki/Tempo не влияет (VMAlert сам шлёт алерты в Alertmanager) |
| Алерты не приходят в Telegram, в метриках Alertmanager растёт `alertmanager_notifications_failed_total{integration="telegram"}` | проверить: Secret `monitoring/alertmanager-telegram` (ключи `bot-token`, `chat-id`), под-выход `kubectl -n tg-egress get pods` и `endpoints tg-egress` (`1080/TCP`), `CiliumNetworkPolicy raspisatr-tg-egress` в `tg-egress` открывает 1080 для `monitoring`/`app.kubernetes.io/name=alertmanager` (raspisatr `deploy/k8s/network-policy.yaml`); причина в `reason`: `authError` — неверный `bot-token`, `requestError`/`serverError` — недоступен `tg-egress`/Telegram, `templateError` — шаблон `telegram.bounded.message` не смонтирован (`templateFiles.telegram.tmpl` в values); после правки Secret — `kubectl -n monitoring rollout restart sts/alertmanager-monitoring-kube-prometheus-alertmanager` |
| В Telegram приходит `Alertmanager notification could not be sent: message length exceeds Telegram limits` | длинная группа алертов > 4096 символов при `parse_mode: HTML` — проверить, что в сгенерированном конфиге `message: '{{ template "telegram.bounded.message" . }}'` и в Secret'е `...-generated` ключ `telegram.tmpl` есть |
| В Alertmanager срабатывает `KubeProxyDown` | в кластере нет kube-proxy (Cilium `kubeProxyReplacement=true`): проверить `kubeProxy.enabled: false` в values и отсутствие PrometheusRule `monitoring-kube-prometheus-kubernetes-system-kube-proxy` |
| Тонкий пул заполняется / `no space left on device` | `sudo lvs -o lv_name,lv_size,data_percent,metadata_percent nuc-vg` на ноде; расширить PVC (StorageClass `allowVolumeExpansion: true`) или уменьшить retention; запасной вариант — `sudo lvextend -l +100%FREE nuc-vg/topolvm_thinpool` |
| В логах Tempo `level=error ... backendworker.go:... "error calling scheduler" err="... no jobs found"` раз в ~15 с | штатный шум monolithic-режима Tempo 3.x при отсутствии заданий компакции (backend worker опрашивает scheduler); на приём/чтение трейсов не влияет |
| В логах Tempo `level=warn ... wal.go:... "unowned file entry ignored during wal replay" file=blocks` | нормально после миграции 2.9 → 3.1: старый WAL ingester в `/var/tempo/wal` не используется live-store (новый WAL — `/var/tempo/live-store/traces`), файлы остаются на PVC |
| В логах Tempo `metrics-generator is not configured` | нормально: `tempo.metricsGenerator.enabled: false` (метрики из трейсов не строятся) |
| Вход через Keycloak: `invalid_redirect_uri` / в редиректе `redirect_uri=http://localhost:3000/...` | не задан `server.root_url` в `grafana.ini` (ingress выключен, иначе Grafana берёт дефолт `http://localhost:3000`): должно быть `server.root_url: https://grafana.homelab.lan/` и в клиенте `grafana` — redirect URI `https://grafana.homelab.lan/login/generic_oauth` |
| Вход через Keycloak: `invalid client secret` / `oauth2: cannot fetch token` (401) | секрет клиента в Secret `grafana-oauth` не совпадает с Keycloak (Clients → grafana → Credentials) или в имени ключа нет префикса `GF_`: ключ должен быть `GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET`; поправить Secret (`--dry-run=client -o yaml \| kubectl apply -f -`) и `kubectl -n monitoring rollout restart sts/grafana` |
| Вход через Keycloak: `x509: certificate signed by unknown authority` | Grafana не видит CA: `tls_client_ca = /etc/grafana/certs/letsencrypt-root-x1.crt`, ConfigMap `grafana-oauth-ca` смонтирован в `/etc/grafana/certs` (проверить `kubectl -n monitoring get sts grafana -o yaml | rg -A4 grafana-oauth-ca`); обновить CA (пересоздать ConfigMap из `k8s/keycloak/tls/letsencrypt-root-x1.crt` + `helm upgrade`) |
| Вход через Keycloak: после логина возврат на `/login` (или ошибка role), `/api/user` → `401` | у пользователя нет групп `k8s-admins`/`grafana-users` (role_attribute_strict) — добавить в группу Keycloak; либо в клиенте `grafana` не включён scope `groups` / у claim `groups` нет имён (проверить `defaultClientScopes` клиента и состав групп) |
| Вход через Keycloak: ошибка `email is required` / пользователь не создаётся | у пользователя Keycloak не задан `email` или `emailVerified: true` — задать в профиле пользователя realm; `oauth_allow_insecure_email_lookup` сознательно не включён |
| Вход через Keycloak: после ошибки Envoy 502/503 | после `helm upgrade` Gateway/monitoring ещё не заметили новые эндпоинты или Grafana не готова (`kubectl -n monitoring get sts grafana`); повторить через 5–10 с |
| Пользователь удалён из Keycloak, а в Grafana остался | осознанный trade-off автосоздания (`allow_sign_up: true`, `skip_org_role_sync: false`): удалить руками `DELETE /api/admin/users/<userId>` |
| `nuc3` под memory pressure / OOM | на `nuc3` только `vmstorage` (limit 768Mi), Tempo (limit 512Mi) и DaemonSet'ы; stateless-компоненты VM/Alertmanager закреплены на `nuc1`/`nuc2`; при давлении — снизить limits Tempo/`vmstorage` |
| `helm upgrade monitoring` → `volumes: duplicate entries for key [name="sys"]` | `sidecarHostVolumeMounts[].name` не должен совпадать с volume основного контейнера (`sys`/`proc`/`root`): в values используется `host-sys` |
| `node_rapl_*` = 0 серий, в логах node-exporter `Can't access energy_uj` | не отработал init-контейнер `permission-fix`: проверить `permissionInitContainer.fixes.rapl: true` и образ busybox в values; после `helm upgrade` — `kubectl -n monitoring logs ds/monitoring-prometheus-node-exporter -c node-exporter \| rg -i rapl`; права: `ls -l /sys/devices/virtual/powercap/intel-rapl/intel-rapl:0/energy_uj` → `root:nogroup 0440` (gid 65534) |
| `node_wifi_*`/`node_netdev_*` нет, `WifiMetricsAbsent` | проверить sidecar: `kubectl -n monitoring get pods -l app.kubernetes.io/name=prometheus-node-exporter` (2 контейнера), `kubectl -n monitoring logs <pod> -c textfile-collector`; ConfigMap `node-exporter-textfile-scripts` должен существовать до `helm upgrade`; `--collector.textfile.directory=/run/prometheus` в args node-exporter |
| `cilium_drop_count_total` пуст, `up{job="cilium-agent"}` = 0 | в `k8s/cilium/values.yaml` нет `prometheus.enabled: true` / `serviceMonitor.enabled: true` с `release: monitoring`; применить `helm upgrade --install cilium cilium/cilium --version 1.20.5 -n kube-system -f k8s/cilium/values.yaml` и проверить `kubectl -n kube-system get servicemonitor cilium-agent` |
| `CiliumBGPSessionDown` / `CiliumBGPMetricsAbsent` | сессия Down: `kubectl -n kube-system exec ds/cilium -- cilium bgp peers` (должно быть `Established`) и `cilium bgp routes advertised ipv4 unicast`; на MikroTik — `/routing bgp session print` (ASN 64513/64512, `192.168.88.1`); метрик нет — см. строку про `up{job="cilium-agent"}` |
| `CiliumBGPNoAdvertisedRoutes` | сессия Up, но `advertised_routes = 0`: проверить сервисы с меткой `bgp: advertise` (`kubectl get svc -A -l bgp=advertise`), `CiliumBGPAdvertisement`/`CiliumBGPPeerConfig` (`k8s/cilium/bgp-*.yaml`) и что LB-IP из пула `192.168.88.200–240` |

## Удаление

### Откат Grafana на сабчарт kube-prometheus-stack (change `grafana-operator`)

**Откат подготовлен по design.md, на живом кластере полностью не выполнялся**
(причина — риск на время окна остаться без UI Grafana; проверены
идемпотентность и точечные шаги). Старый PVC `storage-grafana-0` и Secret
`grafana-admin` не удаляются, поэтому откат возвращает прежнюю Grafana с её
базой (пользователи, дашборды, API-ключи).

```bash
# 1) Вернуть прежние values и маршруты (grafana:80) — из git до change
git checkout <база> -- k8s/monitoring/kube-prometheus-stack-values.yaml \
  k8s/monitoring/monitoring-gateway.yaml k8s/monitoring/grafana-external-route.yaml
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack \
  --version 96.8.1 --namespace monitoring \
  -f k8s/monitoring/kube-prometheus-stack-values.yaml
kubectl apply -f k8s/monitoring/monitoring-gateway.yaml -f k8s/monitoring/grafana-external-route.yaml

# 2) Снять CR дашбордов и Grafana CR (Argo CD: argocd app delete grafana --cascade)
kubectl delete -f k8s/monitoring/grafana-dashboards/ --ignore-not-found
kubectl delete grafana grafana -n monitoring --ignore-not-found

# 3) Удалить оператора (CRD остаются: аннотация helm.sh/resource-policy: keep)
helm -n monitoring uninstall grafana-operator

# 4) Остатки (вручную): PVC grafana-pvc, Secret grafana-admin-credentials,
#    ConfigMap grafana-ini/grafana-plugins, Service grafana-service, SA grafana-sa
kubectl -n monitoring delete pvc grafana-pvc secret grafana-admin-credentials --ignore-not-found
```

Остаётся после отката: CRD `grafana.integreatly.org` (immutable, удалять только
осознанно — вместе с CR), образ оператора в containerd нод, PVC
`storage-grafana-0` с данными прежней Grafana; дашборды Hubble и кастомные
возвращаются через sidecar Grafana после `helm upgrade monitoring`/`cilium`
(ConfigMap'ы `grafana_dashboard=1` никуда не девались). Секрет `grafana-admin`
не трогается — прежний StatefulSet читает его напрямую.

### Откат метрик control-plane на `127.0.0.1`

**Проверено 20.12.2026 на `nuc3`** (откат → `127.0.0.1:10257/10259/2381`, etcd
healthy, затем повторное применение). При откате 11 алертов `kube-system`
возвращаются (прежнее поведение), кворум etcd 2/3 сохраняется.

```bash
# На каждой ноде по одной (nuc3 → nuc2 → nuc1): восстановить манифесты из бэкапа
ssh 192.168.88.13 'sudo bash /tmp/enable-control-plane-metrics.sh --rollback'
# опционально явный бэкап: ... --rollback /var/backups/control-plane-metrics-<timestamp>

# Вернуть kubeadm-config из бэкапа, напечатанного скриптом
# (/tmp/kubeadm-config-<timestamp>.yaml — исходная ClusterConfiguration до патча):
kubectl -n kube-system patch cm kubeadm-config --type merge \
  -p "$(jq -n --rawfile c /tmp/kubeadm-config-<timestamp>.yaml '{data:{ClusterConfiguration:$c}}')"
```

Остаются только бэкапы `/var/backups/control-plane-metrics-*` на нодах и
`/tmp/kubeadm-config-*.yaml` на рабочей машине (можно удалить); ServiceMonitor'ы,
RBAC, правила алертов и PVC не затрагиваются.

### Откат Tempo 3.1.2 на 2.9.0 (чарт grafana/tempo 1.24.4)

Tempo 3.x не поддерживает in-place downgrade: блоки и WAL, записанные 3.1.2
(`/var/tempo/live-store`, новые блоки vParquet5), Tempo 2.9 не читает; старые
блоки 2.x на PVC остаются. PVC `storage-tempo-0` и Service `tempo`
сохраняются.

```bash
# 1) Вернуть прежний релиз (предыдущая helm-ревизия с чартом grafana/tempo 1.24.4)
helm -n monitoring history tempo
helm -n monitoring rollback tempo <ревизия с чартом 1.24.4>

# 2) Вернуть пины/values из git (revert коммита tempo-stable-upgrade)
#    и при необходимости удалить несовместимые данные live-store на PVC:
#    /var/tempo/live-store (только после остановки пода tempo-0)
```

### Откат миграции на Prometheus (до удаления старого PVC)

Старый PVC Prometheus (`prometheus-monitoring-kube-prometheus-prometheus-db-...-0`,
15Gi на `nuc1`) удалён при отключении Prometheus (`prometheus.enabled: false`:
ownerRef Prometheus CR), подтверждено отсутствие PVC и сервиса
`monitoring-kube-prometheus-prometheus`. Откат на Prometheus возможен только с
пустой историей метрик (вернуть `prometheus.enabled: true` и прежний
`prometheusSpec`, Grafana datasource и OTel `remote_write` на
`monitoring-kube-prometheus-prometheus:9090`, `Watchdog` → `null`):

```bash
# 1) Вернуть Prometheus и прежние URL (values kube-prometheus-stack/otel)
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack \
  --version 96.8.1 --namespace monitoring \
  -f k8s/monitoring/kube-prometheus-stack-values.yaml
kubectl apply -f k8s/monitoring/otel-collectors.yaml

# 2) Удалить VM-объекты и релиз оператора (PVC vmstorage удалить вручную)
kubectl delete -f k8s/monitoring/victoriametrics.yaml --ignore-not-found
helm -n monitoring uninstall victoria-metrics-operator
kubectl -n monitoring get pvc | rg vmstorage && kubectl -n monitoring delete pvc -l app.kubernetes.io/name=vmstorage
```

### Откат Hubble (openspec/changes/hubble-observability, design «Migration Plan»)

Проверено `21.12.2026`: удаление правил/маршрутов Hubble и возврат Gateway без
listener'ов Hubble не задевает `grafana.homelab.lan` (`/login` `200`) и
`alertmanager.homelab.lan` (`200`). Полный откат Cilium (без relay/ui/metrics)
описан ниже и **не выполнялся** (вернёт Hubble-сервер к исходному состоянию,
потребует перевыката cilium-agent; причина — проверка отката конфигурационных
объектов достаточна, полный откат — отдельное окно).

```bash
# 1) Убрать правила алертов и LAN-маршрут Hubble
kubectl delete -f k8s/monitoring/hubble-alerts.yaml --ignore-not-found
kubectl delete -f k8s/monitoring/hubble-ui-route.yaml --ignore-not-found
# вернуть monitoring-gateway.yaml без listener'ов http-hubble/https-hubble
# (git checkout <база> -- k8s/monitoring/monitoring-gateway.yaml && kubectl apply -f ...)
# 2) DNS/секрет/сертификат
# на MikroTik: /ip/dns/static/remove [find where name="hubble.homelab.lan"]
kubectl -n monitoring delete secret hubble-tls --ignore-not-found
# 3) Отключить Hubble в Cilium (вернуть values без блока hubble) и применить:
# helm upgrade --install cilium /opt/offline/charts/cilium-1.20.5.tgz \
#   --version 1.20.5 --namespace kube-system -f k8s/cilium/values.yaml
kubectl delete -f k8s/cilium/dns-visibility-policy.yaml --ignore-not-found
kubectl -n kube-system delete secret hubble-server-certs hubble-relay-client-certs \
  hubble-relay-server-certs hubble-ui-client-certs hubble-metrics-server-certs --ignore-not-found
# Остаются: образы Hubble в containerd нод (удалить вручную при необходимости),
# дашборды Hubble в Grafana исчезнут после helm upgrade; VMServiceScrape/VMRule
# Hubble удалятся оператором после исчезновения ServiceMonitor/PrometheusRule.
```

Остаётся после отката: образы `hubble-*` в containerd на нодах (безвредны),
ключи `~/.homelab-ca/hubble/` на рабочей машине; PVC не создавались.

### Откат входа Grafana через Keycloak (openspec/changes/grafana-sso-keycloak, design «Migration Plan»)

> После change `grafana-operator` конфигурация SSO живёт не в values
> `kube-prometheus-stack`, а в `Grafana` CR (`k8s/monitoring/grafana.yaml`,
> `spec.config.auth.generic_oauth`), секрет клиента — по-прежнему Secret
> `grafana-oauth` (`envFrom` контейнера), CA — ConfigMap `grafana-oauth-ca`.
> Откат SSO теперь: удалить блок `auth.generic_oauth` из CR (или
> `kubectl -n monitoring delete grafana grafana` + применить прежний CR) и
> удалить Secret/ConfigMap.

Проверено `24.12.2026`: откат на values без SSO + удаление Secret/ConfigMap →
Grafana пускает только `grafana-admin` (`/api/user` → `200`, `/login/generic_oauth`
→ `302 /login`, блока `[auth.generic_oauth]` в ConfigMap нет); возврат SSO
(ConfigMap/Secret + `helm upgrade`) — снова редирект на Keycloak.
Временные тестовые пользователи после проверки удалены.

```bash
# 1) Вернуть values без блока auth.generic_oauth/envFromSecret/extraConfigmapMounts
#    (git checkout <база> -- k8s/monitoring/kube-prometheus-stack-values.yaml)
#    либо helm rollback:
helm -n monitoring history monitoring
helm -n monitoring rollback monitoring <ревизия до grafana-sso-keycloak>

# 2) Удалить Secret и ConfigMap SSO
kubectl -n monitoring delete secret grafana-oauth configmap grafana-oauth-ca --ignore-not-found

# 3) Остальное (опционально; без конфигурации Grafana не используется):
#    клиент grafana и группа grafana-users в Keycloak — удалить через Admin REST/консоль
#    учётные записи пользователей Grafana — DELETE /api/admin/users/<userId>
```

Остаётся после отката: PVC Grafana на `nuc2` с дашбордами и учётными записями
пользователей (данные не теряются); Secret `grafana-admin` (break-glass работает
всегда); клиент `grafana`/группа `grafana-users` в `realm-homelab.json` (чтобы
применить повторно) и в живом realm, если не удалены (бездействуют); записи в
журнале `docs/versions.md`.

### Откат network-and-power-monitoring (сеть, RAPL, Wi-Fi/NIC, метрики Cilium)

```bash
kubectl delete -f k8s/monitoring/network-alerts.yaml --ignore-not-found
# убрать из k8s/monitoring/kube-prometheus-stack-values.yaml блоки
# prometheus-node-exporter.{permissionInitContainer,extraArgs,sidecarVolumeMount,
#   sidecarHostVolumeMounts,configmaps,sidecars} и повторить helm upgrade monitoring
# убрать из k8s/cilium/values.yaml блок prometheus и повторить helm upgrade cilium
kubectl delete configmap -n monitoring node-exporter-textfile-scripts --ignore-not-found
# дашборд — через API Grafana:
PASS=$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)
curl -s -u "admin:$PASS" -X DELETE 'https://grafana.homelab.lan/api/dashboards/uid/nuc8-network-health'
```

Остаётся после отката: метрики в VictoriaMetrics (исчезнут по retention 15d),
права `energy_uj` `root:65534 0440` (безвредно, сбрасываются при перезагрузке
ноды), Service `cilium-agent`/ServiceMonitor удаляются `helm upgrade`.

### Откат bgp-monitoring (BGP-алерты и дашборд)

```bash
kubectl delete -f k8s/monitoring/bgp-alerts.yaml --ignore-not-found
PASS=$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)
curl -s -u "admin:$PASS" -X DELETE 'https://grafana.homelab.lan/api/dashboards/uid/nuc8-bgp'
```

Метрики `cilium_bgp_*` остаются в VictoriaMetrics (их собирает
`network-health-alerts`, retention 15d).

### Полное удаление стека

**Полный откат стека на живом кластере не проверялся** (риск потери истории
инсталляции); порядок ниже — из `design.md`. PVC/PV/LV данных мониторинга
имеют `reclaimPolicy: Retain` и остаются до ручной очистки; CRD
prometheus-operator/OTel/VictoriaMetrics остаются, пока не удалены вручную
(удаление CRD удаляет все CR и правила — только осознанно).

```bash
# 1) Убрать тестовые правила/поды
kubectl delete prometheusrule observability-smoke-test -n monitoring --ignore-not-found
kubectl delete prometheusrule observability-bulk-test -n monitoring --ignore-not-found
kubectl delete prometheusrule observability-node-loss-smoke -n monitoring --ignore-not-found
kubectl delete pod otel-log-smoke --ignore-not-found

# 2) Удалить коллекторы и релизы (в обратном порядке)
kubectl delete -f k8s/monitoring/otel-collectors.yaml --ignore-not-found
kubectl delete -f k8s/monitoring/victoriametrics.yaml --ignore-not-found
kubectl delete -f k8s/monitoring/grafana-dashboards/ --ignore-not-found
kubectl delete grafana grafana -n monitoring --ignore-not-found
helm -n monitoring uninstall victoria-metrics-operator opentelemetry-operator tempo loki monitoring grafana-operator

# 3) Удалить LAN-вход и DNS; Secret'ы удалить вручную
kubectl delete -f k8s/monitoring/monitoring-gateway.yaml --ignore-not-found
kubectl -n monitoring delete secret grafana-admin grafana-admin-credentials grafana-tls alertmanager-tls --ignore-not-found
kubectl -n monitoring delete secret grafana-oauth --ignore-not-found
kubectl -n monitoring delete configmap grafana-oauth-ca grafana-ini grafana-plugins --ignore-not-found
# на MikroTik: /ip/dns/static/remove [find where name="grafana.homelab.lan"]
#              /ip/dns/static/remove [find where name="alertmanager.homelab.lan"]

# 4) PVC/PV/LV (с потерей истории) — вручную
kubectl -n monitoring get pvc
kubectl -n monitoring delete pvc --all
kubectl get pv | rg monitoring        # затем kubectl delete pv <имя> и sudo lvremove на ноде
kubectl delete namespace monitoring --ignore-not-found
```

`lens-metrics` откатом не восстанавливается (при необходимости пересоздаётся
resource stack'ом Lens); WAN и остальные сервисы не затрагиваются.

> Примечание по фактической проверке `19.12.2026`: полный откат не
> выполнялся (причина выше); проверены идемпотентность `helm upgrade` и откат
> маршрута `Watchdog` → `null`; старый PVC Prometheus удалился вместе с
> Prometheus CR (`prometheus.enabled: false`).

# Версии и совместимость — реестр пинов лаборатории

Единый источник истины по версиям: что закреплено, где именно, с чем это
совместимо и когда проверялось. Апгрейд без правки этого файла — ошибка
(правило в разделе 3, согласовано с `.clinerules`, раздел IaC: «версии
внешних зависимостей пинятся»).

Дата последней проверки: **24.12.2026** — сверка пинов репозитория с живым
кластером (новых пинов нет, апгрейдов не выполняли; вечером 24.12.2026 —
change `grafana-sso-keycloak`: вход Grafana через Keycloak, новых пинов нет —
чарт `kube-prometheus-stack` 96.8.1 / Grafana 13.4.0-distroless без изменений)
и обзор upstream:
доступны более новые версии (Kubernetes 1.38.0, Cilium 1.20.6, чарт `argo-cd`
10.20.14 с appVersion v3.6.7, cert-manager v1.22.0, keycloakx 7.4.1,
kube-prometheus-stack 96.9.5, loki 7.8.0, kube-vip v1.3.3, containerd 2.4.4,
Gateway API v1.7.1, helm v3.22.2, wrangler 4.177.0, OpenSpec 2.4.2) — ни одна не
взята без отдельного change, см. журнал `2026-12-24`; колонка «Версия в
репозитории» сокращена до одной версии на компонент (у чартов — версия чарта;
app-версии, теги образов и дайджесты — в `images/common/images.list`, values,
чартах и журнале);
**01.01.2027** — новые пины не требуются — change
`keycloak-db-backup-external-s3-secrets`: параметры внешнего S3
(`destinationPath`/`endpointURL`) убраны из git в Secret
`keycloak/keycloak-db-backup-s3` (ключи `DESTINATION_PATH`/`ENDPOINT_URL`),
`db-cluster.yaml` — placeholders, применение — `k8s/keycloak/apply-db-cluster.sh`
(живой кластер: `ObjectStore` unchanged, `cluster` configured,
`scheduledbackup` unchanged, `objectstore matches Secret: ok`, `Ready=True`,
`ContinuousArchiving=True`, `LastBackupSucceeded=True`, поды `Running`,
`RESTARTS 0`); ранее
**01.01.2027** — новые пины не требуются — change
`keycloak-db-backup-external-s3`: бэкапы/WAL `keycloak-db` переведены с MinIO
на внешний S3 (endpoint и бакет/префикс — из Secret `keycloak-db-backup-s3`,
ключи `ENDPOINT_URL`/`DESTINATION_PATH`; в git placeholders; префикс
`backups/keycloak-db/`, path-style, gzip), версии чартов/образов не менялись
(CNPG 1.31.0 / чарт 0.30.0, `plugin-barman-cloud` 0.9.0 / v0.16.0, PostgreSQL
18.7-system-trixie, MinIO `pgsty/minio` остаётся legacy); ранее
**01.01.2027** — новый пин — change `keycloak-db-backup-plugin`: CNPG-I плагин
Barman Cloud — чарт `cnpg/plugin-barman-cloud` **0.9.0** (app **v0.16.0**), образы
`ghcr.io/cloudnative-pg/plugin-barman-cloud:v0.16.0@sha256:6404a416…` и
`...-sidecar:v0.16.0@sha256:c669259e…` (копии в `192.168.88.210:5000/cloudnative-pg/`,
`images/common/images.list`), чарт — в `/opt/offline/charts/` на всех трёх нодах и
в офлайн-сборке (`images/onprem/build.sh`, `images/cloud/scripts/05-assets.sh`),
values — `k8s/databases/plugin-barman-cloud/values.yaml`; `keycloak-db` переведён
с deprecated `spec.backup.barmanObjectStore` на `ObjectStore keycloak-db-s3` +
`spec.plugins` + `ScheduledBackup method: plugin`; CNPG 1.32.0 на 01.01.2027
не выпущен (v1.31.0 — последний релиз, чарт 0.30.0) — апгрейд оператора
отдельным change; ранее
**29.12.2026** — новый пин — change `grafana-operator`: Grafana Operator
**5.26.0** (чарт `grafana/grafana-operator` 5.26.0 / app v5.26.0, образ
`ghcr.io/grafana/grafana-operator:v5.26.0@sha256:f7051c56…`, manifest list по
GHCR registry API; чарт в офлайн-наборе и `05-assets.sh`, образ — в
`images/common/images.list`); образ Grafana без изменений
(`docker.io/grafana/grafana:13.4.0-distroless@sha256:c8375d4b…`), сабчарт
`grafana` чарта `kube-prometheus-stack` 96.8.1 выключен (`grafana.enabled:
false`) — Grafana, её datasource'ы и дашборды теперь CRD оператора;
ранее
**28.12.2026** — новый пин — change `argo-rollouts`: контроллер Argo
Rollouts **v1.11.0** (официальный `install.yaml` релиза, образ
`quay.io/argoproj/argo-rollouts:v1.11.0` скопирован в приватный registry
`192.168.88.210:5000/argoproj/argo-rollouts:v1.11.0`, manifest list
`sha256:33929dff…`; подключён в `images/common/images.list`, ставится
отдельной Argo CD-аппликацией `argo-rollouts`, AppProject `homelab` расширен
namespaced-destination `argo-rollouts` и CRD в `clusterResourceWhitelist`);
ранее **27.12.2026** — пин тега образов — change `raspisatr-webui-own-static-headers`:
образы `raspisatr/*` `v0.9.0-26-g20ee5dd` → `v0.9.0-29-g9ae3535` (ветка
`raspisatr` `feat/webui-static-delivery`, change `webui-static-delivery`:
статика без Bulma, `auth.css` инлайном, gzip/ETag/`Cache-Control` в самом
`webui`); ранее
**27.12.2026** — новые пины не требуются — change `bgp-monitoring`: правила
`bgp-monitoring.rules` (`CiliumBGPSessionDown`/`CiliumBGPNoAdvertisedRoutes`/
`CiliumBGPReconcileSlow`/`CiliumBGPMetricsAbsent`) и дашборд «BGP (Cilium)»
(uid `nuc8-bgp`) по метрикам `cilium_bgp_control_plane_*` с `cilium-agent`
:9962 (Cilium 1.20.5); ранее
**27.12.2026** — новые пины не требуются — change `alert-link-speed-degradation`:
правило `NetworkLinkSpeedLow` (`network-interface.rules`, `node_network_speed_bytes`
< 125000000 Б/с — деградация проводного линка `eno1|enp.*|eth.*` ниже 1 Гбит/с, `for: 5m`,
`warning`), новые образы/чарты не нужны; ранее
**27.12.2026** — новые пины не требуются — change `network-and-power-monitoring`:
RAPL (`permissionInitContainer.fixes.rapl` в `prometheus-node-exporter` 6.0.1),
sidecar `textfile-collector` и init-контейнер на уже запечённом
`docker.io/library/busybox:1.38.0@sha256:850f8d5ddea5167d5818f023fbbf809d9dcffc9d3c844e597e26b27b401ab7d5`,
скрейп `cilium-agent` :9962 (Cilium 1.20.5, `prometheus.enabled`), правила
`network-monitoring.rules` и дашборд «Network Health (NUC8)»;
ранее **21.12.2026** (GitOps — чарт `argo-cd` 10.20.12
(appVersion v3.6.6), образ `argoproj/argocd:v3.6.7` (security-патч, тег
переопределён явно), `docker/library/redis:8.6.4-alpine` (дайджесты manifest
list, копии в `192.168.88.210:5000`) — change `gitops-argocd`; 21.12.2026 —
пересмотр резервов/порогов kubelet (`256Mi`/`200Mi`/`350Mi`, allocatable
`nuc3` `3217544Ki`), `priorityClassName: high-priority` у мониторинговых
DaemonSet и правила алертов `node-memory.rules` — change
`nuc3-memory-rebalance-and-alerts`, новых пинов нет (`kube-prometheus-stack`
96.8.1, Kubernetes v1.36.8); ранее 21.12.2026 — Hubble — `hubble-relay:v1.20.5`,
`hubble-ui:v0.13.6`, `hubble-ui-backend:v0.13.6` (digest'ы из чарта Cilium
1.20.5), метрики/алерты/UI — change `hubble-observability`; ранее 20.12.2026 —
cilium-operator HA — 2 реплики, PDB `minAvailable: 1`, requests `100m/128Mi`,
limits `500m/256Mi` — change `cilium-operator-ha`, новых пинов нет; ранее
20.12.2026 — kube-vip static pod — ресурсы
`requests 20m/64Mi`, `limits 200m/128Mi` и `priorityClassName:
system-node-critical` — новых пинов нет; ранее 20.12.2026 — ссылка «Source» алертов в Alertmanager
ведёт в Grafana Explore — VMAlert `extraArgs` `external.url`/
`external.alert.source`; новых пинов нет; ранее 20.12.2026 — рассинхрон
реплик Alertmanager — VMAlert отправляет алерты в обе реплики по per-pod
DNS-именам, новых пинов нет; ранее 20.12.2026 — LAN-вход Alertmanager
`https://alertmanager.homelab.lan` на общем LB-IP `.212` с Grafana, единый
Gateway `monitoring-gateway` — новых пинов нет; ранее
19.12.2026 — патч-апгрейд Kubernetes на нодах
v1.36.7 → v1.36.8 — пины и живой кластер совпадают; Tempo переведён на стабильный чарт
`grafana-community/tempo` 3.2.2 / Tempo 3.1.2; ранее в тот же день — замена
Prometheus на VictoriaMetrics и отказоустойчивость алертов:
чарт `victoria-metrics-operator` 0.69.0, VictoriaMetrics v1.158.0,
Alertmanager ×2, heartbeat Worker `tg-relay`; 18.12.2026 —
kube-prometheus-stack 96.8.1, opentelemetry-operator 0.132.0, loki 7.7.0,
tempo 1.24.4).

## 1. Пины

| Компонент | Версия в репозитории | Где закреплено | Источник |
| --- | --- | --- | --- |
| Kubernetes (control-plane) | **v1.36.8** | [`bootstrap-nodes.md`](bootstrap-nodes.md), [`images/onprem/build.sh`](../images/onprem/build.sh) (`K8S_VERSION`, `K8S_DEBS`), [`images/cloud/scripts/03-kubernetes.sh`](../images/cloud/scripts/03-kubernetes.sh), [`images/common/images.list`](../images/common/images.list) | [`pkgs.k8s.io`](https://pkgs.k8s.io/core:/stable:/v1.36/deb) (ветка v1.36) |
| cri-tools (`crictl`) | **1.36.0-1.1** | те же файлы | тот же репозиторий |
| kubernetes-cni | **1.9.1-1.1** | [`images/onprem/build.sh`](../images/onprem/build.sh) | тот же репозиторий |
| containerd.io | **2.4.2-4~debian.13~trixie** | [`bootstrap-nodes.md`](bootstrap-nodes.md), [`images/cloud/scripts/02-containerd.sh`](../images/cloud/scripts/02-containerd.sh), [`images/onprem/build.sh`](../images/onprem/build.sh) | [`download.docker.com`](https://download.docker.com/linux/debian) (trixie) |
| Cilium | **1.20.5** | [`k8s/cilium/values.yaml`](../k8s/cilium/values.yaml), [`images/onprem/build.sh`](../images/onprem/build.sh), [`images/cloud/build.sh`](../images/cloud/build.sh), [`images/common/images.list`](../images/common/images.list) | [`helm.cilium.io`](https://helm.cilium.io/cilium-1.20.5.tgz), [`quay.io/cilium`](https://quay.io/repository/cilium/cilium) |
| cilium-envoy | **v1.39.6** | [`images/common/images.list`](../images/common/images.list) | [чарт Cilium 1.20.5](https://helm.cilium.io/cilium-1.20.5.tgz) |
| Hubble relay | **v1.20.5** | [`images/common/images.list`](../images/common/images.list), [`k8s/cilium/values.yaml`](../k8s/cilium/values.yaml) | [чарт Cilium 1.20.5](https://helm.cilium.io/cilium-1.20.5.tgz) (дефолт) |
| Hubble UI | **v0.13.6** | [`images/common/images.list`](../images/common/images.list), [`k8s/cilium/values.yaml`](../k8s/cilium/values.yaml) | [чарт Cilium 1.20.5](https://helm.cilium.io/cilium-1.20.5.tgz) (дефолт) |
| Gateway API (CRD) | **v1.6.3** | [`images/onprem/build.sh`](../images/onprem/build.sh) (`GATEWAY_API_VERSION`), [`k8s/gateway-api/README.md`](../k8s/gateway-api/README.md) | [`kubernetes-sigs/gateway-api`](https://github.com/kubernetes-sigs/gateway-api/releases/tag/v1.6.3) |
| TopoLVM | **17.4.0** | [`k8s/storage/topolvm/values.yaml`](../k8s/storage/topolvm/values.yaml), [`images/onprem/build.sh`](../images/onprem/build.sh), [`images/cloud/build.sh`](../images/cloud/build.sh) | [`topolvm/topolvm`](https://github.com/topolvm/topolvm/releases/tag/v0.43.0) |
| metrics-server | **3.14.0** | [`k8s/metrics-server/values.yaml`](../k8s/metrics-server/values.yaml) | [`kubernetes-sigs/metrics-server`](https://github.com/kubernetes-sigs/metrics-server) |
| kube-prometheus-stack (Grafana, Alertmanager, CRD, экспортёры; Prometheus отключён с 19.12.2026) | **96.8.1** | [`k8s/monitoring/kube-prometheus-stack-values.yaml`](../k8s/monitoring/kube-prometheus-stack-values.yaml), [`images/onprem/build.sh`](../images/onprem/build.sh), [`images/cloud/scripts/05-assets.sh`](../images/cloud/scripts/05-assets.sh), [`images/common/images.list`](../images/common/images.list) | [`prometheus-community/helm-charts`](https://github.com/prometheus-community/helm-charts) |
| Grafana Operator (экземпляр Grafana, datasource'ы и дашборды через CRD `Grafana`/`GrafanaDatasource`/`GrafanaDashboard`) | **5.26.0** | [`k8s/monitoring/grafana-operator-values.yaml`](../k8s/monitoring/grafana-operator-values.yaml), [`k8s/monitoring/grafana.yaml`](../k8s/monitoring/grafana.yaml), [`images/onprem/build.sh`](../images/onprem/build.sh) (`CHART_GRAFANA_OPERATOR`), [`images/cloud/scripts/05-assets.sh`](../images/cloud/scripts/05-assets.sh), [`images/common/images.list`](../images/common/images.list) | [`grafana/helm-charts`](https://github.com/grafana/helm-charts) (`grafana-operator-5.26.0.tgz`), [`grafana-operator v5.26.0`](https://github.com/grafana/grafana-operator/releases/tag/v5.26.0) (релиз 16.11.2026, Grafana 13+), образ `ghcr.io/grafana/grafana-operator@sha256:f7051c56…` |
| smartctl-exporter (S.M.A.R.T. накопителей, DaemonSet) | **v0.15.0** | [`k8s/hw-monitoring/smartctl-exporter.yaml`](../k8s/hw-monitoring/smartctl-exporter.yaml), [`images/common/images.list`](../images/common/images.list) | [`prometheus-community/smartctl_exporter`](https://github.com/prometheus-community/smartctl_exporter/releases/tag/v0.15.0) |
| VictoriaMetrics (метрики: `VMCluster`/`VMAgent`/`VMAlert`) | **0.69.0** | [`k8s/monitoring/victoria-metrics-operator-values.yaml`](../k8s/monitoring/victoria-metrics-operator-values.yaml), [`k8s/monitoring/victoriametrics.yaml`](../k8s/monitoring/victoriametrics.yaml), [`images/onprem/build.sh`](../images/onprem/build.sh), [`images/cloud/scripts/05-assets.sh`](../images/cloud/scripts/05-assets.sh), [`images/common/images.list`](../images/common/images.list) | [`VictoriaMetrics/helm-charts`](https://github.com/VictoriaMetrics/helm-charts), [`operator`](https://github.com/VictoriaMetrics/operator/releases/tag/v0.76.0), [`VictoriaMetrics`](https://github.com/VictoriaMetrics/VictoriaMetrics/releases/tag/v1.158.0) |
| Argo Rollouts (прогрессивный выкат raspisatr: контроллер + CRD `Rollout`/`AnalysisTemplate`/`AnalysisRun`/`Experiment`) | **v1.11.0** | [`k8s/argo-rollouts/install.yaml`](../k8s/argo-rollouts/install.yaml), [`apps/argo-rollouts/application.yaml`](../apps/argo-rollouts/application.yaml), [`images/common/images.list`](../images/common/images.list) | [`argoproj/argo-rollouts`](https://github.com/argoproj/argo-rollouts/releases/tag/v1.11.0) (`install.yaml` релиза), [`quay.io/argoproj/argo-rollouts`](https://quay.io/repository/argoproj/argo-rollouts) |
| Argo CD (GitOps-контур) | **10.20.12** | [`k8s/argocd/values.yaml`](../k8s/argocd/values.yaml), [`images/common/images.list`](../images/common/images.list), [`images/onprem/build.sh`](../images/onprem/build.sh) (`CHART_ARGOCD`), [`images/cloud/scripts/05-assets.sh`](../images/cloud/scripts/05-assets.sh) | [`argoproj/argo-helm`](https://github.com/argoproj/argo-helm); образ v3.6.7 — security-патч ([GHSA-32j2-vqvw-hj3m](https://github.com/advisories/GHSA-32j2-vqvw-hj3m), [GHSA-43vj-mr2c-f2gw](https://github.com/advisories/GHSA-43vj-mr2c-f2gw)); в индексе уже есть 10.20.13/10.20.14 с app v3.6.7 |
| OpenTelemetry Operator (CRD/Collector) | **0.132.0** | [`k8s/monitoring/`](../k8s/monitoring/), [`images/onprem/build.sh`](../images/onprem/build.sh), [`images/cloud/scripts/05-assets.sh`](../images/cloud/scripts/05-assets.sh), [`images/common/images.list`](../images/common/images.list) | [`open-telemetry/opentelemetry-helm-charts`](https://github.com/open-telemetry/opentelemetry-helm-charts) |
| Loki (логи, single-binary) | **7.7.0** | [`k8s/monitoring/loki-values.yaml`](../k8s/monitoring/loki-values.yaml), [`images/onprem/build.sh`](../images/onprem/build.sh), [`images/cloud/scripts/05-assets.sh`](../images/cloud/scripts/05-assets.sh), [`images/common/images.list`](../images/common/images.list) | [`grafana/helm-charts`](https://github.com/grafana/helm-charts) |
| Tempo (трейсы, monolithic) | **3.2.2** | [`k8s/monitoring/tempo-values.yaml`](../k8s/monitoring/tempo-values.yaml), [`images/onprem/build.sh`](../images/onprem/build.sh), [`images/cloud/build.sh`](../images/cloud/build.sh), [`images/cloud/scripts/05-assets.sh`](../images/cloud/scripts/05-assets.sh), [`images/common/images.list`](../images/common/images.list) | [`grafana-community/helm-charts`](https://github.com/grafana-community/helm-charts), [`grafana/tempo v3.1.2`](https://github.com/grafana/tempo/releases/tag/v3.1.2) |
| kube-vip | **v1.3.2** | [`k8s/kube-vip/kube-vip.yaml`](../k8s/kube-vip/kube-vip.yaml) | [`kube-vip/kube-vip`](https://github.com/kube-vip/kube-vip/releases) |
| registry (приватный) | **2.8.3** | [`k8s/registry/registry.yaml`](../k8s/registry/registry.yaml), [`images/common/images.list`](../images/common/images.list) | [`docker.io/library/registry`](https://hub.docker.com/_/registry) |
| CloudNativePG (оператор БД IdP) | **0.30.0** | [`k8s/databases/README.md`](../k8s/databases/README.md), [`images/common/images.list`](../images/common/images.list) | [`cloudnative-pg/charts`](https://github.com/cloudnative-pg/charts) (app 1.31.0; на 01.01.2027 v1.31.0 — последний релиз, CNPG 1.32.0 ещё не выпущен — апгрейд отдельным change) |
| CNPG-I плагин Barman Cloud (бэкапы `keycloak-db`) | **0.9.0** | [`k8s/databases/plugin-barman-cloud/values.yaml`](../k8s/databases/plugin-barman-cloud/values.yaml), [`k8s/databases/README.md`](../k8s/databases/README.md), [`images/common/images.list`](../images/common/images.list), [`images/onprem/build.sh`](../images/onprem/build.sh) (`CHART_PLUGIN_BARMAN_CLOUD`), [`images/cloud/scripts/05-assets.sh`](../images/cloud/scripts/05-assets.sh) | [`cloudnative-pg/charts`](https://github.com/cloudnative-pg/charts) (`plugin-barman-cloud-0.9.0.tgz`, sha256 `7fb78e89…`, app v0.16.0); [`plugin-barman-cloud`](https://github.com/cloudnative-pg/plugin-barman-cloud); образы manifest list `sha256:6404a416…` (контроллер) и `sha256:c669259e…` (sidecar) — см. журнал 01.01.2027 |
| PostgreSQL (образ CNPG для IdP) | **18.7-system-trixie** | [`k8s/keycloak/db-cluster.yaml`](../k8s/keycloak/db-cluster.yaml), [`images/common/images.list`](../images/common/images.list) | [`cloudnative-pg/postgresql`](https://github.com/cloudnative-pg/postgresql) (патч ветки 18, см. журнал 15.12.2026) |
| MinIO (S3-хранилище бэкапов IdP, community fork `pgsty/minio`) | **RELEASE.2026-08-04T00-00-00Z** | [`k8s/backup/minio.yaml`](../k8s/backup/minio.yaml), [`images/common/images.list`](../images/common/images.list) | [`pgsty/minio`](https://github.com/pgsty/minio) (manifest list `sha256:b6bfe7239bfc83fb90d31612d9704d86039dd714f7904b3f1ad68f211e602372`, UBI9 micro; официальные образы MinIO недоступны, см. журнал 01.01.2027) |
| Keycloak (IdP, OIDC-вход разработчиков) | **7.4.0** | [`k8s/keycloak/values.yaml`](../k8s/keycloak/values.yaml), [`images/common/images.list`](../images/common/images.list) | [`codecentric/helm-charts`](https://github.com/codecentric/helm-charts), [`keycloak 26.8.1`](https://github.com/keycloak/keycloak/releases/tag/26.8.1) |
| cert-manager (TLS Let's Encrypt, DNS-01 через Cloudflare) | **v1.21.3** | [`images/common/images.list`](../images/common/images.list) | [`cert-manager`](https://github.com/cert-manager/cert-manager/releases/tag/v1.21.3) |
| kubelogin (клиент разработчика, на ноды не ставится) | **v1.36.5** | [`k8s/access/README.md`](../k8s/access/README.md) | [`int128/kubelogin`](https://github.com/int128/kubelogin/releases) |
| helm | **v3.22.1** | [`images/onprem/build.sh`](../images/onprem/build.sh) (`HELM_TGZ`), [`images/cloud/build.sh`](../images/cloud/build.sh) | [`get.helm.sh`](https://get.helm.sh/helm-v3.22.1-linux-amd64.tar.gz) |
| Debian | **13.8** | [`usb-install-debian.md`](usb-install-debian.md), [`images/onprem/preseed.cfg`](../images/onprem/preseed.cfg), [`images/onprem/build.sh`](../images/onprem/build.sh), [`images/cloud/build.sh`](../images/cloud/build.sh) | [`debian.org`](https://www.debian.org/releases/trixie/) |
| MikroTik RouterOS | **7.25.3** | [`mikrotik/README.md`](../mikrotik/README.md) | [`mikrotik.com/download`](https://mikrotik.com/download) (проверено на роутере 24.12.2026: `7.25.3` — up to date) |
| OpenSpec CLI — dev-инструмент, на ноды не ставится | **2.4.1** | [`sdd.md`](sdd.md) | [`@fission-ai/openspec`](https://www.npmjs.com/package/@fission-ai/openspec) |
| MinIO Client (`mc`) — dev-инструмент, на ноды не ставится | **RELEASE.2025-08-13T08-35-41Z** | [`k8s/backup/README.md`](../k8s/backup/README.md) («Предварительные требования», п. 4), [`k8s/keycloak/README.md`](../k8s/keycloak/README.md), журнал 01.01.2027 | [`dl.min.io/client/mc/release`](https://dl.min.io/client/mc/release/) (официальный источник MinIO; бинарник `mc.darwin-arm64.RELEASE.2025-08-13T08-35-41Z`, sha256 `a877fd0c183409da9f20f9d6e1811987298bbbca1aa03428eebdffba79fb9445`) |
| Valkey-оператор (самообслуживание Valkey; HA без шардирования — `standalone` + `replicas`, operator failover) | **0.7.0** | [`k8s/valkey/operator-values.yaml`](../k8s/valkey/operator-values.yaml), [`k8s/valkey/examples/valkey.yaml`](../k8s/valkey/examples/valkey.yaml), [`k8s/valkey/examples/valkey-ha.yaml`](../k8s/valkey/examples/valkey-ha.yaml), [`images/common/images.list`](../images/common/images.list), [`images/onprem/build.sh`](../images/onprem/build.sh) (`CHART_VALKEY_OPERATOR`), [`images/cloud/scripts/05-assets.sh`](../images/cloud/scripts/05-assets.sh) | [`hyperspike/valkey-operator`](https://github.com/hyperspike/valkey-operator/releases/tag/v0.7.0) |

> **Оформление таблицы.** «Версия в репозитории» — одна версия пина единым
> стилем (у чартов — версия чарта); app-версии, теги образов и дайджесты
> (`sha256:…`) — в [`images/common/images.list`](../images/common/images.list),
> values-файлах, чартах и журнале (раздел 4): пины по digest и теги образов
> сохраняются, но не дублируются в таблице. «Где закреплено» — ссылки на
> файлы и переменные кодом; «Источник» — ссылки с краткими пометками.
>
> **Пины совпадают с фактическим состоянием (24.12.2026).** Проверено в живом
> кластере: `helm list -A` — все 13 релизов совпадают с таблицей; образы подов
> (теги и дайджесты) — с `images/common/images.list`; на всех трёх нодах
> `dpkg-query`: `kubeadm`/`kubelet`/`kubectl` `1.36.8-1.1`, `cri-tools`
> `1.36.0-1.1`, `kubernetes-cni` `1.9.1-1.1`, `containerd.io`
> `2.4.2-4~debian.13~trixie`, `base-files` `13.8+deb13u8`; `kubectl get nodes`
> — **v1.36.8**, containerd 2.4.2, Debian 13.8 (апгрейд —
> [`upgrade-k8s-patch.md`](upgrade-k8s-patch.md), «Текущее состояние» —
> [`plan.md`](plan.md)). Новые ноды получают тот же пин из
> `bootstrap-nodes.md` / `build.sh`.

Офлайн-наборы (`cache/`, `images/*/assets/offline`, ISO и Packer-образ) —
производные от пинов: `.deb` и `.tar`-образы kube-* обновлены на 1.36.8,
сами ISO/образ пересобираются `images/onprem/build.sh` и `images/cloud/build.sh`
перед следующим добавлением ноды (в git они не попадают, `.gitignore`).

## 2. Матрица совместимости

Проверено 24.12.2026.

| Компонент в репозитории | Поддерживаемые Kubernetes (upstream) | Что это значит | Источник |
| --- | --- | --- | --- |
| Cilium **1.20.5** (в ветке 1.20 доступен патч 1.20.6) | **1.33–1.36** (e2e-тесты ветки 1.20) | 1.36 — верхняя граница; **1.37 и 1.38 не поддерживаются** | [compatibility](https://docs.cilium.io/en/v1.20/network/kubernetes/compatibility/) |
| Cilium 1.21.0-pre.5 | 1.34–1.37 (e2e, ветка dev) | GA нет (последний тег — pre.5 от 03.12.2026): на живом кластере не используем | [compatibility (dev)](https://docs.cilium.io/en/latest/network/kubernetes/compatibility/) |
| TopoLVM 0.43.0 (чарт 17.4.0) | 1.34–1.36 | второй ограничитель для 1.37/1.38 | README + release notes `v0.43.0` |
| metrics-server 0.9.0 (чарт 3.14.0) | ограничения `kubeVersion` в чарте нет; собран с зависимостями v1.36.x | 1.36.x — ок | `helm show chart` |
| Gateway API **v1.6.3** | Cilium 1.20.x объявляет ровно v1.6.3 (`gateway_api_version` в `Documentation/conf.py` ветки v1.20) | upstream v1.7.1 (18.12.2026) не ставим | [Gateway API support](https://docs.cilium.io/en/v1.20/network/servicemesh/gateway-api/gateway-api/) |
| kube-vip v1.3.2 | не привязан к минору k8s (client-go) | ок; в upstream есть v1.3.3 (21.12.2026) | [releases](https://github.com/kube-vip/kube-vip/releases) |

Ветки Kubernetes (на 24.12.2026):

| Ветка | Последний патч | End of Life |
| --- | --- | --- |
| 1.38 | 1.38.0 (16.12.2026) | 2028-02-28 |
| 1.37 | 1.37.4 (08.12.2026) | 2027-10-28 |
| 1.36 | **1.36.8** (09.12.2026) | 2027-06-28 |
| 1.35 | 1.35.12 (08.12.2026) | 2027-02-28 |
| 1.34 | 1.34.13 | EOL 2026-10-27 |

Следующие патчи (github.com/kubernetes/website, `data/releases/schedule.yaml`,
24.12.2026): 1.38.1 / 1.37.5 / 1.36.9 / 1.35.13 — 12.01.2027.

## 3. Правило обновления

1. **Патч внутри ветки** (1.36.7 → 1.36.8) — в любой момент, матрицы
   совместимости не меняются: процедура в [`upgrade-k8s-patch.md`](upgrade-k8s-patch.md).
2. **Minor** (1.36 → 1.37) — только когда выполнено всё сразу:
   - вышел **GA**-релиз Cilium с e2e-поддержкой целевого минора
     (pre-release/rc не считается);
   - CSI (TopoLVM) заявляет поддержку целевого минора;
   - `kubeadm upgrade plan` не показывает ошибок совместимости.
3. **Порядок при minor**: сначала CNI/CSI (Cilium должен уметь новый минор),
   затем `kubeadm upgrade`; откат Cilium между minor-версиями не поддерживается,
   поэтому «попробовать и вернуть» — не вариант на единственном кластере.
4. **`apt-mark hold`** на `kubeadm`/`kubelet`/`kubectl`/`cri-tools` сохраняется:
   обновление только осознанно, по runbook, а не через `apt upgrade`.
5. **Патчи рантайма и вспомогательных компонентов** (containerd, kube-vip)
   — отдельным окном, не в одном заходе с k8s.
6. **Любое изменение пина** — в одном коммите с обновлением этого файла и
   соответствующего README (иначе документация расходится с манифестами).

## 4. Журнал проверок

### 2026-12-10 — «новые версии k8s и Cilium»

| Что проверяли | Результат | Решение |
| --- | --- | --- |
| Kubernetes | stable 1.37.4; ветка 1.36 → **1.36.8** (вышла 09.12.2026); 1.35.12; 1.34 — EOL 27.10.2026 | обновили пин 1.36.7 → **1.36.8** |
| Cilium | 1.20.5 — последний стабильный (1.19.11, 1.18.17 в поддержке); 1.21.0-pre.5 от 03.12.2026 — pre-release | **обновлять нечего**, 1.20.5 остаётся |
| Kubernetes 1.37 | нет GA-релиза Cilium с e2e-поддержкой 1.37 (1.21 pre-release), TopoLVM 0.43.0 заявляет потолок 1.36 | **заблокирован** (см. раздел 3) |
| Gateway API | v1.7.0 от 29.10.2026 | **не берём**: Cilium 1.20.5 поддерживает только v1.6.3 |
| containerd | 2.4.3 от 03.12.2026 (CRI/distribution/AppArmor-фиксы, без «срочных» CVE) | **отложено**: смена рантайма на живом кластере — отдельное окно |
| kube-vip | v1.3.2 от 20.11.2026 | уже последняя |
| TopoLVM | чарт 17.4.0 / app 0.43.0 от 02.12.2026 | уже последняя |
| metrics-server | чарт 3.14.0 — последний; образ 0.9.1 выпущен, чарта с ним нет | **не обновляем** (пин задаёт чарт) |

Вердикт: пины приведены к **1.36.8**, живой кластер не трогали (апгрейд —
по [`upgrade-k8s-patch.md`](upgrade-k8s-patch.md)), 1.37 — после GA Cilium 1.21.

### 2026-12-15 — OIDC-доступ разработчиков (`oidc-dev-namespaces`)

Пины фичи зафиксированы командами (шаг 1.1 `tasks.md`):

```bash
helm repo add cnpg https://cloudnative-pg.github.io/charts && helm repo update
helm search repo cnpg/cloudnative-pg --versions     # 0.30.0 / app 1.31.0
helm search repo codecentric/keycloakx --versions   # 7.4.0 / app 26.8.1
curl -fsSL https://api.github.com/repos/cloudnative-pg/cloudnative-pg/releases/tags/v1.31.0  # 19.0-system-trixie — образ по умолчанию
curl -fsSL "https://api.github.com/repos/int128/kubelogin/releases?per_page=1"           # v1.36.5
crane digest quay.io/keycloak/keycloak:26.8.1                                    # sha256:3f3c5f8e…
crane digest ghcr.io/cloudnative-pg/postgresql:19.0-system-trixie               # sha256:03e8e859…
crane digest ghcr.io/cloudnative-pg/cloudnative-pg:1.31.0                       # sha256:6ed63fb1…
```

Вердикт: чарты и образы фичи закреплены (чарт + `--version`, образ + digest),
образы добавлены в `images/common/images.list`, чарты — в офлайн-набор
(`images/onprem/build.sh`, `images/cloud/build.sh`); `latest` не используется.
Живой кластер на дату проверки — Kubernetes **v1.36.7** (пины репозитория — 1.36.8,
апгрейд отдельным runbook).

Проверено в кластере 15.12.2026: установлены именно эти пины —
оператор `ghcr.io/cloudnative-pg/cloudnative-pg:1.31.0` (чарт 0.30.0),
PostgreSQL `ghcr.io/cloudnative-pg/postgresql:19.0-system-trixie@sha256:03e8e859…`
(3 инстанса `keycloak-db`), Keycloak `quay.io/keycloak/keycloak:26.8.1`
(чарт keycloakx 7.4.0), клиент `kubectl-oidc_login` / `kubelogin` **v1.36.5**
(вход alice → `kubectl get pods -n dev-alice` → ok); плавающих тегов в
`k8s/keycloak/`, `k8s/access/`, `k8s/databases/` нет; в этих каталогах нет
приватных ключей/паролей (ключи — в `~/.homelab-ca/` вне git).

### 2026-12-15 — PostgreSQL 18.7 для кластера IdP

```bash
crane digest ghcr.io/cloudnative-pg/postgresql:18.7-system-trixie   # sha256:aa612272…
crane config ghcr.io/cloudnative-pg/postgresql:18.7-system-trixie | jq -r '.config.Env'  # /usr/lib/postgresql/18/bin
```

### 2026-12-16 — Миграция синхронной репликации на `.spec.postgresql.synchronous`

Оператор CloudNativePG **1.31.0** (чарт 0.30.0) объявил `spec.minSyncReplicas` /
`spec.maxSyncReplicas` deprecated (удаление в 1.33.0) и возвращает admission
warning. Манифест `k8s/keycloak/db-cluster.yaml` переведён на новую секцию
`.spec.postgresql.synchronous` (`method: any`, `number: 2`,
`dataDurability: preferred`) — поведение синхронной репликации сохранено,
пины не менялись.

```bash
kubectl get crd clusters.postgresql.cnpg.io -o json \
  | jq -r '.spec.versions[0].schema.openAPIV3Schema.properties.spec.properties.postgresql.properties.synchronous.properties | keys'  # новая секция есть в CRD 1.31.0
kubectl apply -f k8s/keycloak/db-cluster.yaml   # configured, без warning
kubectl -n keycloak exec keycloak-db-1 -- psql -U postgres -d keycloak -tAc "SHOW synchronous_standby_names"  # ANY 2 ("keycloak-db-2","keycloak-db-3")
```

### 2026-12-17 — Закрытие публичного доступа к `/admin` IdP (`restrict-idp-admin-console`)

Пины не менялись: Keycloak 26.8.1 (чарт keycloakx 7.4.0), Cilium 1.20.5,
Gateway API v1.6.3, новые образы/чарты не добавлялись. В `k8s/keycloak/values.yaml`
в HTTPRoute `keycloak` добавлено правило `/admin` с фильтром `URLRewrite` →
`/__admin_disabled__` (Keycloak отвечает `404`), OIDC-пути идут по правилу `/`.

```bash
kubectl -n keycloak get httproute keycloak -o jsonpath='{.spec.rules[*].matches[*].path.value}{"\n"}'
# /admin и /
ssh 192.168.88.11 'for p in /admin/ /admin/realms/homelab/events /realms/homelab/.well-known/openid-configuration; do curl -sk -o /dev/null -w "%{http_code}\n" --resolve sso.homelab.lan:443:192.168.88.211 "https://sso.homelab.lan$p"; done'
# 404, 404, 200
```

Вердикт: `/admin` и Admin REST API с публичного адреса отдают `404`, discovery
— `200`; внутренний доступ администратора через `kubectl -n keycloak
port-forward svc/keycloak-http 18080:80` сохранён (`401` без токена); поды не
перезапускались.

### 2026-12-17 — `/admin` только из приватных сетей (`idp-admin-console-private-ips`)

Пины не менялись (Keycloak 26.8.1 / чарт keycloakx 7.4.0, Cilium 1.20.5,
Gateway API v1.6.3; новых образов нет). Правило `/admin` с `URLRewrite` убрано из
HTTPRoute `keycloak`; добавлена `CiliumClusterwideNetworkPolicy
keycloak-admin-private-only` на `reserved:ingress`: `/admin` разрешён только из
`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `127.0.0.0/8`, `fc00::/7`,
`fe80::/10`, `::1/128` (и `cluster`/`host`/`ingress` по identity), остальным —
только пути вне `/admin`.

```bash
kubectl apply -f k8s/keycloak/ciliumnetworkpolicy-admin-private.yaml   # Valid: True
kubectl -n keycloak get httproute keycloak -o jsonpath='{.spec.rules[*].matches[*].path.value}{"\n"}'  # /
curl -sk -o /dev/null -w '%{http_code}\n' --resolve sso.homelab.lan:443:192.168.88.211 https://sso.homelab.lan/admin/            # 302 (LAN)
curl -sk -o /dev/null -w '%{http_code}\n' --resolve sso.homelab.lan:443:192.168.88.211 https://sso.homelab.lan/admin/realms/homelab/events  # 401
curl -sk -o /dev/null -w '%{http_code}\n' --resolve sso.homelab.lan:443:192.168.88.211 https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration  # 200
# временно исключить LAN-CIDR из политики: /admin → 403, discovery → 200; затем вернуть финальный манифест
```

Вердикт: из LAN (ноутбук, `nuc1`, `nuc3`) `/admin/` → `302`, Admin REST API →
`401`, discovery/account → `200`; при исключении LAN-CIDR `/admin` → `403`,
discovery → `200`; policy `Valid: True`; поды Keycloak/БД не перезапускались.

### 2026-12-18 — Централизованная наблюдаемость (`centralized-observability`)

Пины фичи зафиксированы командами (шаг 1.1 `tasks.md`):

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts
helm repo add grafana https://grafana.github.io/helm-charts
helm repo update
helm search repo prometheus-community/kube-prometheus-stack --versions | head -3   # 96.8.1 / app v0.96.0
helm search repo open-telemetry/opentelemetry-operator --versions | head -3      # 0.132.0 / app 0.165.0
helm search repo grafana/loki --versions | head -3                              # 7.7.0 / app 3.6.20
helm search repo grafana/tempo --versions | head -3                             # 1.24.4 / app 2.9.0 (deprecated: true)
helm show chart prometheus-community/kube-prometheus-stack --version 96.8.1 | rg kubeVersion   # >=1.25.0-0
```

Вердикт: выбраны последние стабильные версии чартов (pre-release не берутся),
совместимые с Kubernetes 1.36.x: **kube-prometheus-stack 96.8.1**,
**opentelemetry-operator 0.132.0**, **loki 7.7.0**, **tempo 1.24.4**.
Чарт `grafana/tempo` помечен upstream как `deprecated: true` (миграция в
`grafana-community/helm-charts`), но остаётся последним стабильным в
закреплённом design.md репозитории `grafana`; версия `tempo 2.9.0`
используется. Образы — с дайджестами в `images/common/images.list` (шаг 1.5),
чарты — в офлайн-наборе (`images/onprem/build.sh`, `images/cloud/scripts/05-assets.sh`).
`latest` не используется.

Проверено в кластере 18.12.2026: установлены именно эти пины — релизы
`monitoring` (kube-prometheus-stack 96.8.1: Prometheus
`quay.io/prometheus/prometheus:v3.17.0-distroless`,
Alertmanager `v0.35.1-distroless`, Grafana `13.4.0-distroless`, node-exporter
`v1.13.1-distroless`, kube-state-metrics `v2.21.0`, operator `v0.96.0`),
`loki` (7.7.0, `grafana/loki:3.6.20`), `tempo` (1.24.4,
`grafana/tempo:2.9.0`), `opentelemetry-operator` (0.132.0,
оператор `0.165.0`, коллекторы contrib `0.165.0`). Все 15 образов
скопированы в приватный registry `192.168.88.210:5000` с теми же дайджестами.
Проверки: Prometheus `/-/ready` → `Prometheus Server is Ready.`, в `up` есть
job'ы `node-exporter`, `kube-state-metrics`, `metrics-server`, `otel-agent`,
`otel-gateway`; Loki `/ready` → `ready`, логи
`{namespace="monitoring",container="prometheus"}` в Loki есть; Tempo `/ready` →
`ready`, тестовый трейс → `200`; Grafana `https://grafana.homelab.lan/login`
(LB-IP `.212`, сертификат `homelab-ca`) → `200`, datasources
`prometheus`/`loki`/`tempo` — `status: OK`; тестовый `PrometheusRule` доходит
до Alertmanager; плавающих тегов (`:latest`) в `k8s/monitoring/` и
`images/common/images.list` нет.

### 2026-12-19 — Доставка алертов в Telegram через релей Cloudflare (`alert-delivery-telegram`)

Проблема: прямой egress из кластера и LAN на `https://api.telegram.org`
заблокирован провайдером — подсети Telegram (`149.154.0.0/16`, IPv6
`2001:67c:4e8::/48`) не отвечают по TCP 80/443 (timeout с пода и с LAN-хоста
19.12.2026), при этом DNS резолвится, а Cloudflare (`api.cloudflare.com`,
`example.com`) и `platform-api2.max.ru` доступны. Alertmanager в кластере имел
единственный receiver `null` — доставки алертов не было.

Решение: Alertmanager `telegram_configs.api_url` → Cloudflare Worker-релей
`https://tg-relay.rupreht.ru` (custom domain в зоне `rupreht.ru`, TLS
Cloudflare, `workers_dev = false`); Worker проверяет relay-токен из пути
(constant-time), подменяет `chat_id` на `TG_CHAT_ID` и проксирует в
`api.telegram.org` с реальным токеном бота из секретов Worker. В кластере —
только Secret `monitoring/alertmanager-telegram` (`relay-token`, `chat-id = 1`
placeholder), монтируемый через `alertmanagerSpec.secrets`; маршрут `Watchdog`
остаётся в `null`, `inhibit_rules` и интервалы — как в дефолте чарта. Доставка
в MAX отложена до отдельного change.

Пины: `wrangler@4.176.0`, `compatibility_date = "2026-12-18"`, Node
`v26.15.0` / npx `11.21.3` (машина оператора). Worker — внешний компонент
Cloudflare (вне закрытого контура кластера), код/конфиг/тесты — в
`k8s/monitoring/alert-delivery/tg-relay/` (`node --test`: 6/6).

Проверено в репозитории 19.12.2026: `node --check worker.js` без ошибок;
`node --test worker.test.mjs` — `tests 6`, `pass 6`, `fail 0`; `helm template
monitoring /tmp/kube-prometheus-stack-96.8.1.tgz -n monitoring -f
k8s/monitoring/kube-prometheus-stack-values.yaml` рендерит Secret
`alertmanager-monitoring-kube-prometheus-alertmanager` с `telegram_configs:`,
`api_url: https://tg-relay.rupreht.ru`, `inhibit_rules:` и маршрутом `Watchdog`
в `null`-receiver; Alertmanager CR содержит `spec.secrets:
[alertmanager-telegram]`.

Живая проверка 19.12.2026: Worker `tg-relay` задеплоен (`tg-relay.rupreht.ru`,
custom domain; `wrangler@4.176.0`), секреты `RELAY_SECRET`/`TG_BOT_TOKEN`/
`TG_CHAT_ID` заданы, Secret `monitoring/alertmanager-telegram` создан,
`helm upgrade` kube-prometheus-stack 96.8.1 применён. Alertmanager (receiver
`alerts`, `telegram_configs` → `https://tg-relay.rupreht.ru`, `Watchdog` →
`null`, `receivers: ["null"]`) доставил тестовый `ObservabilitySmokeTestAlert`
(firing, счётчик `notifications_total` 7→8) и `RESOLVED` через ~280 с (8→9).
Выявлено и исправлено в процессе: HTTP/2-поток ответа Cloudflare на
`tg-relay.rupreht.ru` не закрывается (тело приходит, клиент висит до таймаута),
из-за чего Alertmanager получал `http2: client connection lost`
(`failed_total{reason="other"}` = 5); в `telegram_configs.http_config` добавлен
`enable_http2: false` (HTTP/1.1, ~0,3 с на запрос), после чего доставка
стабильна без новых ошибок. Откат (шаг 1: `route.receiver: null` +
`helm upgrade`) и возврат доставки проверены; удаление Secret и
`wrangler delete` на живом контуре не выполнялись (чтобы не ломать канал).

### 2026-12-19 — Отключение мониторинга kube-proxy при Cilium kube-proxy replacement (`disable-kube-proxy-alerts`)

Cilium 1.20.5 работает с `kubeProxyReplacement=true`, `kube-proxy` в кластере
нет, но kube-prometheus-stack 96.8.1 по умолчанию создавал ServiceMonitor,
дашборд и правила kube-proxy (`KubeProxyDown`, `KubeProxyInstanceUnreachable`);
`KubeProxyDown` постоянно был `firing` и после подключения доставки в Telegram
приходил в чат дежурного ложным алертом. В
`k8s/monitoring/kube-prometheus-stack-values.yaml` добавлено `kubeProxy:
enabled: false` (штатный переключатель чарта; альтернативы — silence или ручное
удаление — отвергнуты: правило/ServiceMonitor возвращаются при `helm upgrade`).

Проверено 19.12.2026: `helm template` с values не содержит `KubeProxyDown` и
ServiceMonitor kube-proxy; `helm upgrade --install monitoring ... --version
96.8.1` прошёл, удалены PrometheusRule
`monitoring-kube-prometheus-kubernetes-system-kube-proxy`, ServiceMonitor
`monitoring-kube-prometheus-kube-proxy` и ConfigMap
`monitoring-kube-prometheus-proxy` (`NotFound`); Prometheus через ~30 с перестал
загружать `KubeProxyDown`/`KubeProxyInstanceUnreachable` (остальные группы —
`kubernetes-system`, `node-exporter`, `alertmanager.rules` — на месте);
Alertmanager разрешил `KubeProxyDown` за `resolve_timeout` 5m (одно
`RESOLVED`-уведомление в Telegram). Повторный `helm upgrade` идемпотентен
(объекты не вернулись). Откат (вернуть `kubeProxy.enabled: true` +
`helm upgrade`) на живом контуре не выполнялся, чтобы не возвращать ложный
алерт в Telegram.

### 2026-12-19 — Замена Prometheus на VictoriaMetrics, отказоустойчивость алертов (`alerting-fault-tolerance`)

Проблема: Prometheus и Alertmanager были по одной реплике на `nuc1` с
локальными PVC — потеря `nuc1` лишала и оценки правил, и доставки; `Watchdog`
шёл в `null`, о молчании мониторинга никто не сообщал; на `nuc3` в
`vip_interface` был неверный интерфейс. Решение: Prometheus выведен
(`prometheus.enabled: false`), метрики переведены на VictoriaMetrics:
`VMCluster` `metrics` (3× `vmstorage` по 10Gi на `nuc1`/`nuc2`/`nuc3`,
`replicationFactor: 2`, `retentionPeriod: 15d`; 2× `vminsert`/`vmselect` на
`nuc1`/`nuc2`, `dedup.minScrapeInterval: 30s`), `VMAgent` `scraper` ×2
(scrape 30s, `release: monitoring`), `VMAlert` `ruler` ×2 (правила
`PrometheusRule` → `VMRule`, notifier → Alertmanager). `kube-prometheus-stack`
остаётся для Grafana, Alertmanager (2 реплики, PVC 1Gi на реплику, gossip),
CRD/экспортёров/дашбордов/правил; датасорс Grafana и
`otel-gateway.prometheus_remote_write` переведены на `vmselect`/`vminsert`.
Control-plane ServiceMonitor'ы авторизуются токеном `victoriametrics-scrape-token`
(SA/RBAC в `victoriametrics.yaml`). Alertmanager: `Watchdog` → `/heartbeat`
Cloudflare Worker (Durable Object `Heartbeat`, порог 5 минут: тревога и
восстановление в Telegram); Telegram-шаблон `telegram.bounded.message` (до 5
firing + 5 resolved, summary ≤180 символов) — после инцидента с fallback
«message length exceeds Telegram limits» на группе из 11 алертов; `Watchdog`
интервалы `group_interval: 20s`/`repeat_interval: 25s` (heartbeat ~60 с).

Пины: `victoria-metrics-operator` 0.69.0 (оператор v0.76.0), VictoriaMetrics
v1.158.0, 7 образов с дайджестами в `images/common/images.list` (сверены
`crane digest` 19.12.2026), чарт `victoria-metrics-operator-0.69.0.tgz` в
офлайн-наборе (`images/onprem/build.sh`, `images/cloud/scripts/05-assets.sh`);
`wrangler@4.176.0` / `compatibility_date = "2026-12-18"` без изменений.

Проверено 19.12.2026: `node --test worker.test.mjs` — `tests 12`, `pass 12`,
`fail 0`; `helm upgrade --install victoria-metrics-operator ... --version
0.69.0` и `helm upgrade --install monitoring ... --version 96.8.1` применены;
VMCluster pods: `vmstorage` ×3 (`nuc1`/`nuc2`/`nuc3`), `vminsert`/`vmselect`/
`vmagent`/`vmalert` ×2 на `nuc1`/`nuc2`, `alertmanager` ×2 (`nuc1`/`nuc2`);
PVC `vmstorage` 3×10Gi и Alertmanager 2×1Gi `Bound`; конвертация CRD 54 → 60
VM-объектов; VMAlert загрузил 34 группы правил; `up` в VMSelect `success`
(job'ы `node-exporter`, `kube-state-metrics`, `otel-gateway`, `apiserver`,
`kubelet` — `up=1`); OTLP `otel_smoke_metric` → `vminsert` → запрос
`success`; перезапуск `vmstorage-metrics-0` (PVC сохранён, метрика доступна);
Grafana datasource `prometheus` health `OK`; тестовый `ObservabilitySmokeTestAlert`
— ровно одно сообщение в Telegram (суммарный прирост
`notifications_total{integration="telegram"}` = 1, `failed_total` = 0);
длинная группа из 7 алертов доставлена без ошибки длины; heartbeat раз в ~60 с
(`lastSeen`), silence на `Watchdog` → через ~4.5 мин `stale: true`,
`alerted: true` (одна тревога), снятие silence → восстановление (`stale:
false`, `alerted: false`, одно сообщение); отказ `nuc1` (остановка
`kubelet`+`containerd` на ~2.5 мин): `nuc1` `NotReady`, API через VIP
доступен, `vmselect`/`vmalert`/`vmagent`/`alertmanager` на `nuc2` работают,
тестовый алерт доставлен с живого экземпляра Alertmanager (`Notify success`,
`failed_total=0`), heartbeat оставался свежим; после возврата `nuc1` все ноды
`Ready`, поды/PVC вернулись. Идемпотентность `helm upgrade`/`wrangler deploy`
подтверждена; откат маршрута `Watchdog` → `null` и откат Worker на предыдущую
версию проверены; старый PVC Prometheus 15Gi удалился вместе с Prometheus CR (`prometheus.enabled:
false`, ownerRef) — подтверждено отсутствие PVC/сервиса.
Ограничения: откат Worker на версию до миграции Durable Object (`v1`)
невозможен (Cloudflare code 10210) — откатывается только на предыдущую
DO-версию; перед деплоем Worker в аккаунте Cloudflare создан workers.dev
субдомен `rupreht` (code 10063 при `wrangler deploy`); старый PVC Prometheus
удалён при отключении Prometheus (`prometheus.enabled: false`, ownerRef), поэтому
откат на Prometheus возможен только с пустой историей метрик; полный откат
стека на живом контуре не выполнялся (порядок — в README).

### 2026-12-19 — Tempo 3.1.2 из стабильного чарта `grafana-community` (`tempo-stable-upgrade`)

Пины фичи зафиксированы командами (шаг 1.2 `tasks.md`):

```bash
helm repo add grafana-community https://grafana-community.github.io/helm-charts && helm repo update
helm search repo grafana-community/tempo --versions | head -1   # 3.2.2 / app 3.1.2
curl -fsSL https://api.github.com/repos/grafana/tempo/releases/tags/v3.1.2 | jq -r '.tag_name, .prerelease, .published_at'  # v3.1.2, false, 2026-12-10
crane digest docker.io/grafana/tempo:3.1.2                     # sha256:9864b014568ad47fb5e8aab0a7b177c93fd4c0de73d80b2d7375a17cf0b0a731
curl -sSI -L https://github.com/grafana-community/helm-charts/releases/download/tempo-3.2.2/tempo-3.2.2.tgz | rg 'HTTP/|content-length'  # 200, 13889
```

Вердикт: выбран последний стабильный Tempo **3.1.2** (stable) и чарт
`grafana-community/tempo` **3.2.2** (релиз 11.12.2026) — `grafana/tempo`
заморожен на 1.24.4 (`deprecated: true`). Ветка 2.x (2.4.0 / 2.10.8) не
берётся: 3.1.2 содержит исправления CVE и monolithic-миграция 2.x → 3.x
штатная (без Kafka). `latest` не используется; образ — с дайджестом в
`images/common/images.list`; чарт — `tempo-3.2.2.tgz` в офлайн-наборе
(`images/onprem/build.sh`, `images/cloud/build.sh`,
`images/cloud/scripts/05-assets.sh`); пины в
[`../k8s/monitoring/tempo-values.yaml`](../k8s/monitoring/tempo-values.yaml).

Проверено в кластере 19.12.2026: `helm upgrade --install tempo
grafana-community/tempo --version 3.2.2 -n monitoring -f
k8s/monitoring/tempo-values.yaml` → релиз `tempo-3.2.2` / app `3.1.2`
(`deployed`), под `tempo-0` `1/1 Running` на `nuc3`, образ
`docker.io/grafana/tempo:3.1.2`, PVC `storage-tempo-0` 10Gi `Bound` сохранён
(старые блоки vParquet4 на месте); в ConfigMap `tempo` две строки
`block_retention: 168h` (`backend_worker` и `backend_scheduler`),
`memBallastSizeMbs` из values удалён (флаг удалён в Tempo 3.0); `/ready` →
`ready`; тестовый трейс через `otel-gateway` (`:4318`, trace_id
`0123…cdef`) → `GET /api/traces/...` `200`; Grafana datasource `tempo` health
`status: OK`; память пода ~23Mi при лимите 512Mi (OOM нет); повторный
`helm upgrade` идемпотентен (ревизия 4, `deployed`), после удаления пода PVC
переподключён и трейс сохранился. В логах Tempo 3.1.2 — штатные сообщения:
`backendworker ... "error calling scheduler" err="... no jobs found"` раз в
~15 с (нет заданий компакции), `metrics-generator is not configured`
(`metricsGenerator.enabled: false`) и `unowned file entry ignored during wal
replay file=blocks` (старый WAL Tempo 2.9 не используется live-store);
ошибок приёма/чтения трейсов нет. Откат — `helm -n monitoring rollback tempo
<ревизия с tempo-1.24.4>` + revert коммита; ограничение: in-place downgrade
3.x → 2.9 не поддерживается для данных live-store (PVC и старые блоки 2.x
сохраняются) — процедура в `k8s/monitoring/README.md`.

### 2026-12-19 — Патч-апгрейд Kubernetes v1.36.7 → v1.36.8 (`k8s-upgrade-1-36-8`)

Проблема: пины репозитория закрепляли v1.36.8 (ветка 1.36, патч от 09.12.2026),
а живой кластер работал на v1.36.7; на нодах не был настроен apt-репозиторий
`pkgs.k8s.io` (`kubernetes.list`/keyring отсутствовали), а в runbook был
противоречивый порядок нод (шапка `nuc2` → `nuc3` → `nuc1`, процедура — с `nuc1`).

Выполнено: на всех нодах восстановлен apt-репозиторий ветки `v1.36`
(`apt-cache madison kubeadm` → `1.36.8-1.1`), импортированы офлайн-образы
control-plane 1.36.8 из `images/onprem/assets/offline/images/`; снят snapshot
etcd (68 MB, `etcdutl snapshot status`: revision 2000109, 1821 ключ) и дамп
`kubeadm-config`; апгрейд по одной control-plane в порядке **`nuc1`
(`kubeadm upgrade apply v1.36.8`) → `nuc3` → `nuc2`** (`kubeadm upgrade node`;
лидер kube-vip `nuc2` — последним). Runbook
[`upgrade-k8s-patch.md`](upgrade-k8s-patch.md) исправлен (единый порядок,
шаги подготовки, проверки OIDC/аудита/certSAN, откат через etcd snapshot; в
etcd 3.6 `etcdctl snapshot status` удалён — используется `etcdutl snapshot status`).

Проверено 19.12.2026:

```bash
kubectl get nodes -o wide
# nuc1/nuc2/nuc3: Ready control-plane, v1.36.8, containerd://2.4.2
dpkg-query -W -f='${Package} ${Version}\n' kubeadm kubelet kubectl  # 1.36.8-1.1 у всех трёх
apt-mark showhold  # containerd.io cri-tools kubeadm kubectl kubelet kubernetes-cni
kubectl get --raw='/readyz?verbose' | tail -3   # readyz check passed
kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}'
# nuc3 (лидер переизбран после рестарта nuc2; до апгрейда был nuc2)
curl -sk https://192.168.88.2:6443/livez   # ok
kubectl -n kube-system exec etcd-nuc1 -- etcdctl ... member list -w table
# 3 участника (nuc1/nuc2/nuc3) — все started
kubectl -n kube-system get cm kubeadm-config -o jsonpath='{.data.ClusterConfiguration}'
# kubernetesVersion: v1.36.8; authentication-config, audit-log-path, certSANs:
# kube.homelab.rupreht.ru — сохранены
openssl s_client -connect 192.168.88.2:6443 -servername kube.homelab.rupreht.ru ...
# SAN DNS:kube.homelab.rupreht.ru
curl -sk -o /dev/null -w '%{http_code}' --resolve sso.homelab.lan:443:192.168.88.211 \
  https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration  # 200
sudo tail -5 /var/log/kubernetes/audit/audit.log  # новые записи на нодах
# Cilium: 3/3 агента Ok (KubeProxyReplacement True), BGP-пир 192.168.88.1:179 established
kubectl get pvc -A  # все PVC Bound (TopoLVM сохранил данные)
kubectl -n topolvm-system get pods  # lvmd/node/controller — по 3 пода
curl -s -o /dev/null -w '%{http_code}' http://192.168.88.210:5000/v2/_catalog  # 200
curl -sk -o /dev/null -w '%{http_code}' --resolve grafana.homelab.lan:443:192.168.88.212 \
  https://grafana.homelab.lan/login  # 200
kubectl top nodes  # метрики есть
```

Замечания: `gateway-demo` в кластере нет (namespace не развёрнут), поэтому
LB-IP `192.168.88.200` не выделен — проверены реальные LB-IP `.210` (registry),
`.211` (Keycloak) и `.212` (Grafana). После drain `keycloak-*` поды
перезапустились и Keycloak поднялся ~4 мин (init/health) — discovery вернул
`200`; все PVC TopoLVM остались `Bound`. Идемпотентность: повторный
`kubeadm upgrade plan` показывает `Target version: v1.36.8`, повторный
`apt-get install kubeadm=1.36.8-1.1` — `0 newly installed, 0 upgraded`.

### 2026-12-20 — Приватная сеть кластера на `eno1` (`private-cluster-network`)

Пины не менялись: Kubernetes **v1.36.8**, etcd **3.6.8-0**, Cilium **1.20.5**,
kube-vip **v1.3.2**, Debian 13.8; новых образов/чартов/пакетов нет (закрытый
контур). Проблема: весь внутренний трафик кластера (etcd, API, kubelet, overlay)
шёл по Wi-Fi (RTT 2.5–4.4 мс, в логах etcd — `dropped internal Raft message since
sending buffer is full`), а `eno1` стихийно получал DHCP `10.10.100.0/24` с
чужим шлюзом `10.10.100.1` и DNS `1.1.1.1`.

Выполнено (по change `private-cluster-network`, runbook —
[`../k8s/private-network/README.md`](../k8s/private-network/README.md)):

- `eno1` на всех трёх нодах переведён на статическую приватную сеть
  `10.10.200.0/24` (`nuc1` `.11`, `nuc2` `.12`, `nuc3` `.13`):
  `/etc/systemd/network/05-private-net.network` (без DHCP/шлюза/DNS,
  `IPv4Forwarding=no`/`IPv6Forwarding=no`, `RequiredForOnline=no`); устаревший
  `20-static.network` удалён; `/etc/hosts` и `/etc/default/kubelet`
  (`--node-ip`) обновлены; Wi-Fi остался единственным uplink.
- Добавлены `k8s/private-network/migrate-node.sh`,
  `k8s/private-network/patch-kubeadm-config.py`,
  `k8s/cilium/bgp-node-config-overrides.yaml`, `images/onprem/private-net-setup.sh`
  (в образе — `/usr/local/sbin/nuc-private-net`).
- Сертификаты etcd peer/server и kube-apiserver перегенерированы с SAN приватной
  сети (LAN-SAN `192.168.88.11–13`, `192.168.88.2`, `kube.homelab.rupreht.ru`
  сохранены); `kubeadm-config` содержит `apiServer.certSANs` и
  `etcd.local.{server,peer}CertSANs` = 6 IP.
- Внутренние адреса переведены по одной ноде (`nuc1` → `nuc2` → `nuc3`):
  etcd peer/client URL, `kube-apiserver --advertise-address`, `kubelet.conf`,
  Node `InternalIP`; Cilium BGP закреплён override'ами на LAN
  (`routerID`/`localAddress` = `192.168.88.11–13`); cilium-agent перезапущен,
  `CiliumNode` обновлён на приватные `InternalIP`.

Проверено 20.12.2026:

```bash
kubectl get nodes -o wide
# nuc1/nuc2/nuc3 Ready control-plane v1.36.8, INTERNAL-IP 10.10.200.11/12/13
kubectl get endpointslices -n default -l kubernetes.io/service-name=kubernetes -o wide
# ENDPOINTS: 10.10.200.11,10.10.200.12,10.10.200.13
# на каждой ноде:
ip -br addr show eno1            # 10.10.200.11/24 (и .12/.13), адресов 10.10.100.x нет
ip route show default            # default via 192.168.88.1 dev wlp0s20f3 (wlo1 на nuc3)
cat /proc/sys/net/ipv4/conf/eno1/forwarding   # 0
# etcd: member list -> peer URL https://10.10.200.11-13:2380, 3 started;
# endpoint health всех трёх https://10.10.200.1x:2379 is healthy (~12–30 мс)
echo | openssl s_client -connect 192.168.88.11:6443 2>/dev/null | openssl x509 -noout -ext subjectAltName
# IP 10.10.200.11-13, 192.168.88.11-13, 192.168.88.2, 10.96.0.1; DNS kube.homelab.rupreht.ru, kubernetes.default.svc
# etcd peer.crt/server.crt содержат 10.10.200.N (server — также 127.0.0.1)
kubectl get ciliumnodes -o custom-columns='NAME:.metadata.name,IP:.spec.addresses[0].ip'
# nuc1 10.10.200.11; nuc2 10.10.200.12; nuc3 10.10.200.13
# cilium-dbg node list -> все три ноды с приватными IPv4; cilium-dbg status -> Cluster health 3/3
# busybox-поды на nuc1 и nuc3: wget CoreDNS /health через overlay -> OK; nslookup kubernetes.default -> 10.96.0.1
kubectl get ciliumbgpnodeconfigs -o custom-columns='NAME:.metadata.name,STATE:.status.bgpInstances[0].peers[0].peeringState'
# nuc1/nuc2/nuc3 established; cilium-dbg bgp routes advertised -> NextHop 192.168.88.11-13
kubectl get ciliuml2announcementpolicies lab-l2 -o jsonpath='{.spec.interfaces}'   # ["^wl"]
curl -s -o /dev/null -w '%{http_code}' http://192.168.88.210:5000/v2/_catalog    # 200
curl -sk -o /dev/null -w '%{http_code}' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration  # 200
curl -sk --max-time 5 --resolve grafana.homelab.lan:443:192.168.88.212 https://grafana.homelab.lan/login -o /dev/null -w '%{http_code}'  # 200
curl -sk https://192.168.88.2:6443/livez   # ok
```

Замечания: (1) в systemd 257 `IPForward=no` объявлен устаревшим и не применялся
— используется `IPv4Forwarding=no`/`IPv6Forwarding=no`; (2) cilium-agent
записывает `InternalIP` в `CiliumNode` только при старте, поэтому после смены
Node `InternalIP` pod агента пересоздаётся (`migrate-node.sh`); (3) на `nuc2`
kubelet принял временный `etcd.yaml.tmp` в `/etc/kubernetes/manifests` за под —
манифесты переписываются атомарно через временный файл в `/etc/kubernetes/`;
(4) во время миграции `nuc3` apiserver лидера перезапускался, VIP штатно переехал
на `nuc1` (лидер `plndr-cp-lock` — `nuc1`, `renewTime` обновляется); (5) откат:
бэкапы в `/var/backups/private-net-<date>/` на каждой ноде, порядок обратных
шагов — в `k8s/private-network/README.md` (полный откат на живом кластере не
проверялся); идемпотентность `nuc-private-net` и `migrate-node.sh` проверена
повторным запуском на всех трёх нодах.

### 2026-12-20 — Исправление forwarding на `eno1` (`fix-private-network-forwarding`)

Проблема: после миграции приватной сети `IPv4Forwarding=no` на `eno1` отключил
пересылку трафика подов к `InternalIP` других нод: metrics-server не мог
опросить kubelet на `10.10.200.12/13:10250`
(`scraper.go: Failed to scrape node, timeout to access kubelet`), `kubectl top
nodes` показывал `<unknown>` для `nuc2`/`nuc3`; `nc -w 3 -z 10.10.200.12 10250`
из пода на `nuc1` завершался отказом, тогда как до `192.168.88.12:10250` —
успешно. Временное `sysctl -w net.ipv4.conf.eno1.forwarding=1` на `nuc1`
сразу восстановило доступ к `10.10.200.12/13:10250`.

Исправлено: в `images/onprem/private-net-setup.sh` (`nuc-private-net`) и
`/etc/systemd/network/05-private-net.network` на всех трёх нодах
`IPv4Forwarding=yes` (вместо `IPv4Forwarding=no`/`IPv6Forwarding=no`); скрипт
проверяет `net.ipv4.conf.eno1.forwarding=1`. Изоляция сохранена: статика без
DHCP/шлюза/DNS, default route только через Wi-Fi; хостовый firewall не
добавлялся. Пины и версии не менялись.

Проверено 20.12.2026: `cat /proc/sys/net/ipv4/conf/eno1/forwarding` → `1` на
`nuc1`/`nuc2`/`nuc3`; адреса `10.10.200.11–13/24` и единственный default route
через Wi-Fi сохранены; `kubectl top nodes` показывает метрики всех трёх нод
(без `<unknown>`), в логах metrics-server за последнюю минуту ошибок scrape
нет; `nc -w 3 -z 10.10.200.12 10250` и `10.10.200.13 10250` из пода на `nuc1`
— `rc=0`; `Cluster health 3/3` на всех нодах, BGP `established`, LB-IP
`.210`/`.211` → `200`, VIP `.2:6443/livez` → `ok`.

Отдельно (не относится к forwarding): kube-apiserver каждые 30 с пишет
`oidc authenticator: initializing plugin: Get "https://sso.homelab.rupreht.ru/..."`
— на нодах публичный hostname резолвится в WAN-IP `92.54.127.201` (нет
split-horizon DNS `sso.homelab.rupreht.ru → 192.168.88.220`), это незавершённая
раскатка change `enable-public-oidc-login` (ветка `feat/public-oidc-login`).

### 2026-12-20 — LAN-вход Alertmanager на общем LB-IP мониторинга (`alertmanager-lan-gateway`)

Новых пинов нет: используются уже закреплённые Cilium 1.20.5 (Gateway API
v1.6.3, `GatewayClass cilium`) и лабораторный CA `homelab-ca`; новых образов и
чартов не добавлялось. Оба LAN-входа мониторинга — `https://grafana.homelab.lan`
и `https://alertmanager.homelab.lan` — переведены на один Cilium Gateway
`monitoring-gateway` на одном LB-IP `192.168.88.212` (два HTTPS-listener'а на
443, SNI выбирает сертификат `grafana-tls`/`alertmanager-tls`, редирект 80 → 443,
backend'ы `grafana:80` и `monitoring-kube-prometheus-alertmanager:9093`);
прежние `grafana-gateway.yaml` и `alertmanager-gateway.yaml` заменены одним
`k8s/monitoring/monitoring-gateway.yaml`, LB-IP `.213` не используется.

Проверено 20.12.2026:

```bash
kubectl -n monitoring get gateway monitoring-gateway
# NAME                 CLASS    ADDRESS          PROGRAMMED   AGE
# monitoring-gateway   cilium   192.168.88.212   True         ...
for h in grafana.homelab.lan alertmanager.homelab.lan; do
  for u in / /api/v2/status; do
    curl -sk -o /dev/null -w "$h$u -> %{http_code}\n" \
      --resolve $h:443:192.168.88.212 "https://$h$u"
  done
done
# grafana.homelab.lan/ -> 302 (редирект на /login), /api/v2/status -> 401
# alertmanager.homelab.lan/ -> 200, /api/v2/status -> 200
curl -sk -o /dev/null -w '%{http_code}\n' --resolve grafana.homelab.lan:443:192.168.88.212 \
  https://grafana.homelab.lan/login                                   # 200
echo | openssl s_client -connect 192.168.88.212:443 -servername alertmanager.homelab.lan 2>/dev/null \
  | openssl x509 -noout -subject -issuer
# subject=CN=alertmanager.homelab.lan issuer=CN=homelab-ca
echo | openssl s_client -connect 192.168.88.212:443 -servername grafana.homelab.lan 2>/dev/null \
  | openssl x509 -noout -subject -issuer
# subject=CN=grafana.homelab.lan issuer=CN=homelab-ca
for h in grafana.homelab.lan alertmanager.homelab.lan; do
  curl -s -o /dev/null -w "%{http_code} %{redirect_url}\n" \
    --resolve $h:80:192.168.88.212 "http://$h/"
done
# 301 https://grafana.homelab.lan:443/ и 301 https://alertmanager.homelab.lan:443/
curl -sk -o /dev/null -w '%{http_code}\n' --resolve alertmanager.homelab.lan:443:192.168.88.212 \
  https://alertmanager.homelab.lan/ -H 'Host: чужой.example'          # 400 (не 200)
kubectl get svc -A -o json | jq -r '.items[]|select(.status.loadBalancer.ingress[0].ip!=null)|"\(.metadata.namespace)/\(.metadata.name)=\(.status.loadBalancer.ingress[0].ip)"'
# registry/registry=192.168.88.210; keycloak/cilium-gateway-keycloak-gateway=192.168.88.211;
# monitoring/cilium-gateway-monitoring-gateway=192.168.88.212;
# public-gateway/cilium-gateway-public-gateway=192.168.88.220 (сервиса с .213 нет)
```

DNS: A-записи `grafana.homelab.lan → 192.168.88.212` и
`alertmanager.homelab.lan → 192.168.88.212` на MikroTik
(`mikrotik/dns-static-grafana.rsc`, `mikrotik/dns-static-alertmanager.rsc`;
оператор импортирует идемпотентно — повторный импорт «already present»); до
импорта доступ проверяется через `--resolve`. В WAN `.212` не публикуется
(dst-nat на MikroTik отсутствует). Сертификаты:
`k8s/monitoring/tls/issue-cert.sh` (grafana) и
`k8s/monitoring/tls/issue-cert.sh alertmanager.homelab.lan` — оба от
`homelab-ca`, 365 дней, ключи вне git в `~/.homelab-ca/{grafana,alertmanager}/`,
Secret'ы `monitoring/grafana-tls`, `monitoring/alertmanager-tls`.
Идемпотентность: повторный `kubectl apply -f k8s/monitoring/monitoring-gateway.yaml`
— `unchanged`. Откат: `kubectl delete -f k8s/monitoring/monitoring-gateway.yaml`
(LB-IP `.212` возвращается в пул) + удаление A-записи на MikroTik; при
необходимости — восстановить прежние раздельные Gateway из коммита `70489ff`.
Доставка алертов не менялась: тестовый `ObservabilitySmokeTestAlert` виден в
`https://alertmanager.homelab.lan/api/v2/alerts`, `alertmanager_notifications_total
{integration="telegram"}` растёт, `failed_total` отсутствует.

### 2026-12-20 — Синхронность алертов между репликами Alertmanager (`alertmanager-ha-alerts-sync`)

Новых пинов нет: используются закреплённые vmalert v1.158.0 и Alertmanager
v0.35.1. Исправлен рассинхрон реплик Alertmanager: `VMAlert ruler` шёл в
ClusterIP Service `monitoring-kube-prometheus-alertmanager:9093`, и обе
реплики vmalert по keep-alive «прилипли» к pod-0 (pod-0 — 12 активных алертов,
pod-1 — 0). Alertmanager по gossip реплицирует только silences и notification
log, не сами алерты, поэтому `spec.notifiers` теперь перечисляет обе реплики по
стабильным per-pod DNS-именам `<под>.alertmanager-operated:9093` (headless
сервис с `publishNotReadyAddresses: true`). Попутно в `VMAlert` добавлено
`rollingUpdate.maxUnavailable: 1`: при hard anti-affinity (nuc1/nuc2) и
дефолтном `maxSurge: 1` / `maxUnavailable: 0` перевыкат vmalert залипал в
Pending без свободной ноды.

Проверено 20.12.2026:

```bash
kubectl -n monitoring get vmalert ruler -o jsonpath='{.spec.notifiers[*].url}'
# http://alertmanager-monitoring-kube-prometheus-alertmanager-0.alertmanager-operated:9093
# http://alertmanager-monitoring-kube-prometheus-alertmanager-1.alertmanager-operated:9093
kubectl -n monitoring get pod -l app.kubernetes.io/name=vmalert -o wide
# vmalert-ruler-7cf569cd4b-* ×2 — Running 2/2 на nuc1 и nuc2
# args: -notifier.url=http://...-0.alertmanager-operated:9093,http://...-1.alertmanager-operated:9093
for p in 19093 19094; do   # port-forward pod/...-0 и pod/...-1 на 19093/19094
  curl -s http://127.0.0.1:$p/api/v2/alerts | jq -r '.[] | [.labels.alertname, (.labels.namespace // "")] | @tsv' | sort > /tmp/am-$p.txt
done
diff /tmp/am-19093.txt /tmp/am-19094.txt && echo identical
# identical (14 алертов на каждой реплике; до фикса: pod-0 — 12, pod-1 — 0)
# alertmanager_alerts_received_total{status="firing"} растёт у обеих реплик
```

Тестовое правило `ObservabilitySmokeTestAlert` (`expr: vector(1)`, удалено
после проверки): алерт виден в `/api/v2/alerts` обеих реплик, в Telegram
пришло одно сообщение — `alertmanager_notifications_total{integration="telegram"}`
у pod-0 61 → 62, у pod-1 — 0 (nflog gossip), `failed_total` всех reason'ов 0.
Идемпотентность: повторный `kubectl apply -f k8s/monitoring/victoriametrics.yaml`
— `unchanged` (кроме первого apply — `vmalert ruler configured`). Откат:
вернуть в `spec.notifiers` один ClusterIP URL
`http://monitoring-kube-prometheus-alertmanager.monitoring.svc:9093`. Реализация смержена PR #21 (`d3eff0e`),
change заархивирован 21.12.2026
(`openspec/changes/archive/2026-12-21-alertmanager-ha-alerts-sync/`).

### 2026-12-20 — Ссылка Source алертов в Grafana Explore (`vmalert-grafana-alert-source`)

Новых пинов нет: используются закреплённые vmalert v1.158.0 и Grafana 13.4.0.
В `VMAlert ruler` (`k8s/monitoring/victoriametrics.yaml`) добавлены
`spec.extraArgs`: `external.url: https://grafana.homelab.lan` и
`external.alert.source` с шаблоном Grafana Explore из документации vmalert
(«Link to alert source»: `datasource: prometheus` — `uid` датасорса VMSelect,
выражение алерта `{{ .Expr|jsonEscape|queryEscape }}`, `from` =
`{{ .ActiveAt.UnixMilli }}`). До изменения `generatorURL` активных алертов
был локальным `http://vmalert-ruler-<hash>:8080/vmalert/alert?...` и из LAN
не открывался; теперь ссылка «Source» в UI Alertmanager ведёт в Grafana
Explore (только из LAN, сертификат `homelab-ca`). Alertmanager, правила
алертов и доставка в Telegram не менялись.

Проверено 20.12.2026:

```bash
kubectl -n monitoring get vmalert ruler -o jsonpath='{.spec.extraArgs}'
# {"external.alert.source":"explore?left={\"datasource\":\"prometheus\",...","external.url":"https://grafana.homelab.lan"}
kubectl -n monitoring get pod -l app.kubernetes.io/name=vmalert -o wide
# vmalert-ruler-758f459bf8-lkhkf 2/2 Running nuc1; vmalert-ruler-758f459bf8-wdwqd 2/2 Running nuc2
kubectl -n monitoring get pod -l app.kubernetes.io/name=vmalert -o json \
  | jq -r '.items[].spec.containers[0].args[] | select(test("external"))'
# -external.alert.source=explore?left={"datasource":"prometheus",...}
# -external.url=https://grafana.homelab.lan
curl -sk https://alertmanager.homelab.lan/api/v2/alerts | jq -r '.[].generatorURL' \
  | sort -u | head -2
# https://grafana.homelab.lan/explore?left={"datasource":"prometheus","queries":[{"expr":%22...%22,"refId":"A"}],"range":{"from":"1797644280000","to":"now"}}
curl -sk https://alertmanager.homelab.lan/api/v2/alerts \
  | jq -r '.[].generatorURL' | rg -c 'vmalert-ruler|:8080/vmalert/alert' || echo 0
# 0 (все 12 алертов — ссылки на grafana.homelab.lan/explore)
curl -sk -o /dev/null -w '%{http_code} %{redirect_url}\n' \
  --resolve grafana.homelab.lan:443:192.168.88.212 'https://grafana.homelab.lan/explore?orgId=1'
# 302 https://grafana.homelab.lan/login?redirectTo=%2Fexplore%3ForgId%3D1 (маршрут есть, не 404)
kubectl -n monitoring get pod -l app.kubernetes.io/name=alertmanager
# alertmanager-...-0/1 Running 2/2, RESTARTS 0, возраст без изменений (не перезапускались)
```

Перевыкат vmalert — rolling (`maxUnavailable: 1`): 2 пода `Running 2/2`
(`nuc1`/`nuc2`), оценка правил и доставка алертов не прерывались; fingerprint
алертов в Alertmanager считается по меткам, поэтому повторных уведомлений из-за
смены URL не было. Идемпотентность: повторный
`kubectl apply -f k8s/monitoring/victoriametrics.yaml` → `vmalert ... unchanged`,
новые поды не создаются. Откат: удалить `external.url` и
`external.alert.source` из `VMAlert.spec.extraArgs` и применить манифест —
`generatorURL` вернётся к локальному адресу vmalert; остаточных объектов нет.

### 2026-12-20 — Метрики control-plane без ошибок скрейпа (`control-plane-metrics-scraping`)

Новых пинов версий/образов/чартов нет (используются kubeadm/kubelet v1.36.8,
etcd 3.6.8-0, `kube-prometheus-stack` 96.8.1, VictoriaMetrics v1.158.0).

Проблема: 11 активных алертов `kube-system` в Alertmanager (`TargetDown` ×3,
`etcdMembersDown`, `etcdInsufficientMembers`,
`KubeSchedulerInstanceUnreachable` ×3,
`KubeControllerManagerInstanceUnreachable` ×3) из-за `connection refused`:
в kubeadm метрики `kube-scheduler :10259`, `kube-controller-manager :10257` и
`etcd :2381` слушают `127.0.0.1`, а ServiceMonitor'ы скрейпят `InternalIP`
`10.10.200.11–13`. В `kube-system/kubeadm-config` (`ClusterConfiguration`,
v1beta4) добавлены `scheduler.extraArgs`/`controllerManager.extraArgs`
`bind-address: 0.0.0.0` и `etcd.local.extraArgs` `listen-metrics-urls:
http://0.0.0.0:2381` (проверено `kubeadm config validate` → `ok`), живые
static-манифесты пропатчены скриптом `k8s/monitoring/enable-control-plane-metrics.sh`
по одной ноде (`nuc1` → `nuc2` → `nuc3`; бэкапы в
`/var/backups/control-plane-metrics-*`). При рестарте etcd локальный
`kube-apiserver` временно уходил в `CrashLoopBackOff` (нода `NotReady` 2–3 мин,
кворум etcd 2/3 сохранялся, восстановление автоматическое) — на `nuc2`/`nuc3`
20.12.2026; в скрипте staged-порядок и таймаут 360 с.

Проверено 20.12.2026:

```bash
kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481 &
curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up%7Bnamespace%3D%22kube-system%22%2Cjob%3D~%22kube-scheduler%7Ckube-controller-manager%7Ckube-etcd%22%7D' \
  | jq -r '.data.result[] | "\(.metric.job) \(.metric.instance) \(.value[1])"' | sort
# kube-controller-manager 10.10.200.11–13:10257 1
# kube-etcd 10.10.200.11–13:2381 1
# kube-scheduler 10.10.200.11–13:10259 1  (9 строк, все 1)
curl -sk 'https://alertmanager.homelab.lan/api/v2/alerts?active=true&silenced=false&inhibited=false&muted=false&filter=namespace%3D%22kube-system%22' | jq 'length'
# 0
for n in 11 12 13; do ssh 192.168.88.$n "sudo ss -ltn | grep -E ':(10257|10259|2381)\s'"; done
# на всех нодах: *:10257, *:10259, *:2381
curl -sk -o /dev/null -w '%{http_code}\n' https://192.168.88.11:10257/metrics  # 403
curl -sk -o /dev/null -w '%{http_code}\n' https://192.168.88.11:10259/metrics  # 403
curl -s -o /dev/null -w '%{http_code}\n' http://192.168.88.11:2381/metrics    # 200
```

Scheduler/controller-manager `/metrics` без bearer-токена — `403` (delegated
authn/authz сохранены), etcd `/metrics` — `200` (HTTP без аутентификации,
доступен в LAN — принятый риск, зафиксирован в `design.md`). Идемпотентность:
повторный `python3 k8s/monitoring/patch-kubeadm-config-metrics.py` → «уже
обновлён (без изменений)», повторный `enable-control-plane-metrics.sh` на всех
нодах → «уже применено (изменений нет)», static-поды не перезапускаются. Откат
проверен на `nuc3`: `--rollback` вернул `127.0.0.1:10257/10259/2381` и etcd
healthy, затем повторное применение — снова `0.0.0.0` и `up=1`.

### 2026-12-20 — Ресурсы и приоритет kube-vip static pod (`kube-vip-priority-resources`)

Новых пинов версий/образов/чартов нет (kube-vip v1.3.2, образ не меняется).

Проблема: static-поды `kube-vip-nuc1/2/3` в `k8s/kube-vip/kube-vip.yaml` имели
`resources: {}` (QoS `BestEffort`) и не задавали `priorityClassName`
(`spec.priority: 0`), в отличие от остальных control-plane static-подов
(`etcd-*`, `kube-apiserver-*`, `kube-controller-manager-*`, `kube-scheduler-*` —
`system-node-critical`, `2000001000`): при давлении на ноду kube-vip вытеснялся
первым, оставляя кластер без VIP `192.168.88.2:6443`.

Изменено: в `k8s/kube-vip/kube-vip.yaml` добавлены `resources.requests`
(`cpu: 20m`, `memory: 64Mi`) и `resources.limits` (`cpu: 200m`, `memory: 128Mi`),
`priorityClassName: system-node-critical`. Раскатка на ноды: обновлён шаблон
`/opt/offline/kube-vip/kube-vip.yaml` и перегенерирован манифест через
`sudo nuc-kube-vip` — standby (`nuc2`, `nuc3`), затем лидер (`nuc1`, VIP
штатно переехал на `nuc2`); бэкапы прежних манифестов —
`/root/kube-vip.yaml.bak-20261220`. Генератор v1.3.2 эти поля не выводит —
после перегенерации их нужно возвращать вручную (зафиксировано в README).

Проверено 20.12.2026:

```bash
kubectl -n kube-system get pods -o custom-columns='NAME:.metadata.name,REQ:.spec.containers[0].resources.requests,LIM:.spec.containers[0].resources.limits,QOS:.status.qosClass,PRIO:.spec.priorityClassName,PRIORITY:.spec.priority' | grep '^kube-vip-'
# kube-vip-nuc1  map[cpu:20m memory:64Mi]  map[cpu:200m memory:128Mi]  Burstable  system-node-critical  2000001000
# kube-vip-nuc2  map[cpu:20m memory:64Mi]  map[cpu:200m memory:128Mi]  Burstable  system-node-critical  2000001000
# kube-vip-nuc3  map[cpu:20m memory:64Mi]  map[cpu:200m memory:128Mi]  Burstable  system-node-critical  2000001000
curl -k https://192.168.88.2:6443/livez   # ok
kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}{"\n"}'   # nuc2
```

Идемпотентность: повторный `sudo nuc-kube-vip` на `nuc2` → sha256
`/etc/kubernetes/manifests/kube-vip.yaml` до/после совпадает. Откат: вернуть
предыдущий блок `resources`/убрать `priorityClassName` и раскатать тем же
порядком (standby → лидер) либо восстановить `/root/kube-vip.yaml.bak-20261220`;
остаточных объектов нет. Реализация смержена PR #24 (`17c6563`), change
заархивирован 21.12.2026 (`openspec/changes/archive/2026-12-21-kube-vip-priority-resources/`).

### 2026-12-20 — HA `cilium-operator` (`cilium-operator-ha`)

Новых пинов версий/образов/чартов нет: Helm-чарт `cilium/cilium` 1.20.5,
образ `quay.io/cilium/operator-generic:v1.20.5@sha256:c6e7de66…` и
`images/common/images.list` не меняются.

Проблема: `cilium-operator` был в одной реплике (`replicas: 1`), с
`requests 50m/64Mi` · `limits 200m/128Mi` (наблюдаемое потребление 84Mi выше
requests) и без PDB; при недоступности API 20.12.2026 терял leader election и
перезапускался 5 раз, оставляя IPAM/BGP/Gateway API без лидера.

Изменено: в `k8s/cilium/values.yaml` — `operator.replicas: 2`,
`operator.podDisruptionBudget` (`enabled: true`, `minAvailable: 1`,
`maxUnavailable: null`), `operator.resources` → requests `cpu: 100m`,
`memory: 128Mi`, limits `cpu: 500m`, `memory: 256Mi`; применено
`helm upgrade --install cilium cilium/cilium --version 1.20.5 -n kube-system
-f k8s/cilium/values.yaml` (revision 3 → при идемпотентности 4 → откат 5 →
повторное применение 6). README компонента — `k8s/cilium/README.md`.

Проверено 20.12.2026:

```bash
kubectl -n kube-system get deploy cilium-operator -o jsonpath='{.spec.replicas}{"\n"}'  # 2
kubectl -n kube-system get pods -l io.cilium/app=operator -o wide
# два пода cilium-operator-* Running 1/1 на разных нодах (nuc1+nuc3, затем nuc2+nuc3)
kubectl -n kube-system get pdb cilium-operator \
  -o custom-columns='NAME:.metadata.name,MIN:.spec.minAvailable,ALLOWED:.status.disruptionsAllowed'
# cilium-operator   1   1
kubectl -n kube-system get deploy cilium-operator \
  -o jsonpath='{.spec.template.spec.containers[0].resources}{"\n"}'
# {"limits":{"cpu":"500m","memory":"256Mi"},"requests":{"cpu":"100m","memory":"128Mi"}}
cilium bgp peers   # 3/3 established, ipv4/unicast 4 advertised
kubectl get gateway -A   # keycloak/monitoring/public-gateway — PROGRAMMED=True
```

Failover: удалён под `cilium-operator-554c784b68-njmll` (лидер на `nuc1`) →
`kubectl -n kube-system wait --for=condition=Ready pod -l io.cilium/app=operator`
→ оба пода `1/1` (пересозданный на `nuc2`), lease
`cilium-operator-resource-lock` перешёл с `nuc1-5mq4ftdlx2` на
`nuc3-4nmsvs4msw`, `cilium status` → `Operator: OK`.

Идемпотентность: повторный `helm upgrade --install` с теми же values поднял
revision 3 → 4, но поды не перезапускались (creationTimestamp/AGE совпали).
Откат (проверен): `operator.replicas: 1`, `podDisruptionBudget.enabled: false`,
resources `50m/64Mi` · `200m/128Mi` через временный `-f` → `replicas=1`,
PDB `NotFound`, поды 1; затем возвращён целевой values (revision 6) — снова
`replicas=2` и PDB `minAvailable: 1`. Остаточных объектов нет.

### 2026-12-21 — Hubble: relay/UI, метрики и алерты (`hubble-observability`)

Новые пины (дефолты чарта Cilium 1.20.5, сверены с локальным
`images/onprem/assets/offline/charts/cilium-1.20.5.tgz` и `crane digest`
21.12.2026):

| Компонент | Пин | Где |
| --- | --- | --- |
| `hubble-relay` | `v1.20.5` (`sha256:d0b3f5b944adc4a79f82ac51bcdc2d723b734c2c97872d8551626ad48b3c5538`) | `images/common/images.list`, дефолт `k8s/cilium/values.yaml` |
| `hubble-ui` | `v0.13.6` (`sha256:049a80a03585c043d0c3121bdc518c72b0fd42bae07e4bcce0fdb8f1e88041d0`) | `images/common/images.list` |
| `hubble-ui-backend` | `v0.13.6` (`sha256:83b3fc763f3d49948c306bf49b08277383e195904b9ca5c0c0022b2112628787`) | `images/common/images.list` |

Чарт Cilium не менялся (`cilium-1.20.5.tgz` уже в офлайн-наборе), новых
Helm-чартов нет. Проблема: Hubble-сервер был включён дефолтом чарта, но
`hubble.relay`/`hubble.ui`/`hubble.metrics` выключены — оператор не видел
L3–L7-потоки и не мог строить алерты по метрикам Hubble.

Изменено: в `k8s/cilium/values.yaml` добавлен блок `hubble` (relay ×2 на
`nuc1`/`nuc2`, PDB `minAvailable: 1`, requests `50m/64Mi`/limits
`200m/128Mi`; UI ×1, `20m/32Mi`/`100m/64Mi`; метрики
`dns:query;ignoreAAAA drop tcp flow icmp http` на `:9965` и relay на `:9966`;
ServiceMonitor'ы `hubble`/`hubble-relay` с `release: monitoring`; 4 дашборда
Hubble в `monitoring`). Добавлены `k8s/cilium/dns-visibility-policy.yaml`
(`CiliumClusterwideNetworkPolicy` `dns-visibility`: `enableDefaultDeny: false`,
wildcard DNS на `kube-dns:53` — без неё `hubble_dns_*` не эмитится),
`k8s/monitoring/hubble-alerts.yaml` (PrometheusRule, группа `hubble.rules`,
5 алертов `warning`), `k8s/monitoring/hubble-ui-route.yaml` (HTTPRoute
`hubble-http-redirect`/`hubble` + `ReferenceGrant` `kube-system/hubble-ui-monitoring`),
listener'ы `http-hubble`/`https-hubble` в `k8s/monitoring/monitoring-gateway.yaml`,
`mikrotik/dns-static-hubble.rsc`, сертификат/Secret `hubble-tls`, README
Cilium/monitoring, `docs/plan.md`.

Проверено 21.12.2026:

```bash
helm -n kube-system list | rg cilium            # cilium-1.20.5, revision 7
cilium status | rg 'Hubble|Cilium:'             # Cilium: OK, Hubble Relay: OK
kubectl -n kube-system get deploy hubble-relay -o jsonpath='{.spec.replicas}{"\n"}'  # 2
kubectl -n kube-system get pods -l k8s-app=hubble-relay -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase
# hubble-relay-...   nuc1/nuc2   Running
kubectl -n kube-system get pdb hubble-relay -o jsonpath='{.spec.minAvailable}{"\n"}'  # 1
kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481 &
curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up%7Bnamespace%3D%22kube-system%22%2Cservice%3D~%22hubble-metrics%7Chubble-relay-metrics%22%7D' \
  | jq -r '.data.result[] | "\(.metric.service) \(.metric.instance) \(.value[1])"' | sort
# hubble-metrics 10.10.200.11-13:9965 1 (×3); hubble-relay-metrics <pod-ip>:9966 1 (×2)
# серии: hubble_flows_processed_total 31, hubble_drop_total 3, hubble_tcp_flags_total 12,
# hubble_icmp_total 11, hubble_http_requests_total 1, hubble_http_responses_total 2,
# hubble_dns_queries_total/hubble_dns_responses_total 15 каждая (после dns-visibility)
kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080 &
curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[] | select(.name=="hubble.rules") | .rules[].name' | sort
# HubbleDNSFailureRateHigh, HubbleDropRateHigh, HubbleHTTP5xxRateHigh,
# HubbleMetricsAbsent, HubbleMetricsTargetDown
curl -sk --resolve alertmanager.homelab.lan:443:192.168.88.212 https://alertmanager.homelab.lan/api/v2/alerts?active=true \
  | jq -r '.[].labels.alertname' | rg '^Hubble' || echo none   # none
```

Тестовый алерт `HubblePipelineTest` (`expr: sum(hubble_flows_processed_total) * 0 + 1`)
появился в Alertmanager; `alertmanager_notifications_total{integration="telegram"}`
= 70, непустых `failed_total` нет; правило удалено.

LAN-вход: `curl` → `200`, сертификат `CN=hubble.homelab.lan` от `homelab-ca`,
HTTP → `301 https://hubble.homelab.lan:443/`, `getent hosts hubble.homelab.lan` →
`192.168.88.212`; 4 дашборда Hubble видны в Grafana API; `grafana.homelab.lan`
(`/login` 200) и `alertmanager.homelab.lan` (200) не затронуты. Образы Hubble
импортированы в containerd всех трёх нод с digest-алиасами
(`crane pull` по тегам + `ctr images import` + `ctr images tag`); в git только
`images/common/images.list`. Полный откат Cilium (без Hubble) не выполнялся —
порядок в `k8s/monitoring/README.md` и `design.md`; откат конфигурационных
объектов Hubble (правила/маршрут/слушатели Gateway) проверен.

### 2026-12-21 — GitOps-контур Argo CD (`gitops-argocd`)

Новые пины (сверено 21.12.2026):

| Компонент | Пин | Где |
| --- | --- | --- |
| чарт `argo-cd` | `10.20.12` (app `v3.6.6`, sha256 `f97db3ace770f5e137a21fe0faaa4b5b849276991c4062c1e88ace8b6c147d22`) | `images/onprem/build.sh` (`CHART_ARGOCD`), `images/cloud/scripts/05-assets.sh`, `/opt/offline/charts/argo-cd-10.20.12.tgz` |
| `argoproj/argocd` | `v3.6.7` (security-патч; manifest list `sha256:a7a33ec4006a976e962585ba7333777e5c065ba92e7860b4d5f8a91f6e826910`; linux/amd64 `sha256:8072bb32…`) | `k8s/argocd/values.yaml` (`global.image.tag` — переопределение appVersion чарта), `images/common/images.list`, `192.168.88.210:5000/argoproj/argocd` |
| `docker/library/redis` | `8.6.4-alpine` (manifest list `sha256:2cc044fc5a07c9b701f8f1255a309ae9ad7856e694ac03513bf3648c01e40763`; linux/amd64 `sha256:c64af41b…`) | `k8s/argocd/values.yaml` (`redis.image`), `images/common/images.list`, `192.168.88.210:5000/docker/library/redis` |

Источник пинов: `curl -s https://api.github.com/repos/argoproj/argo-cd/releases/latest`
→ `v3.6.7` (15.12.2026); `curl -s https://argoproj.github.io/argo-helm/index.yaml`
→ 979 версий `argo-cd`, последняя `10.20.12` (14.12.2026) с `appVersion: v3.6.6`
(чарта с `v3.6.7` ещё нет — пин парой чарт/app); `Chart.yaml`:
`kubeVersion: '>=1.25.0-0'` (кластер 1.36.8 — совместимо). Дайджесты:
`crane digest quay.io/argoproj/argocd:v3.6.6` → `sha256:f9e5538c…`,
`crane digest --platform linux/amd64` → `sha256:e352a6f0…`; `redis` —
`sha256:2cc044fc…` / `sha256:c64af41b…`. Копии `crane copy --insecure` в
приватный registry `192.168.88.210:5000` — дайджесты сохранились
(`crane digest --insecure 192.168.88.210:5000/argoproj/argocd:v3.6.7` →
`sha256:a7a33ec4…`).

**Образ argocd — v3.6.7, а не v3.6.6 (как в appVersion чарта)**: `v3.6.7`
(15.12.2026) — security-релиз, закрывает critical GHSA-32j2-vqvw-hj3m и
GHSA-43vj-mr2c-f2gw (RCE на repo-server из репозитория/Helm release name,
vulnerable `>=3.6.0, <3.6.7`) и high GHSA-88wr-8qw5-5gwv (stored XSS), которые
открыты в 3.6.6; чарта с `appVersion: v3.6.7` в `argo-helm` ещё нет
(`index.yaml` — 0 версий). Переопределение тега под чартом 10.20.12 проверено:
CRD `manifests/crds/*` v3.6.6 и v3.6.7 побайтно совпадают
(`9fd0da3e…`/`084150a2…`/`98012884…`), шаблоны чарта берут `appVersion` только
как дефолтный тег (`argo-cd.defaultTag`); после `helm upgrade --install` все
5 подов на дайджесте `a7a33ec4…`, `argocd version --client` → `v3.6.7`,
OIDC-редирект 303, Applications `Synced`/`Healthy`. Когда чарт обновится —
патч-change «чарт + дайджест».

Изменено: `k8s/argocd/` — `namespace.yaml`, `values.yaml` (чарт 10.20.12;
`fullnameOverride: argocd`; `dex.enabled=false`, `notifications.enabled=false`,
`redis-ha.enabled=false`, applicationset-контроллер оставлен с `50m/64Mi`
`200m/128Mi` — в чарте 10.20.12 у него нет переключателя `enabled`;
`global.nodeSelector` → `nuc2`, `priorityClassName: medium-priority`,
`networkPolicy.create: false`, `configs.params."server.insecure": true`,
`configs.cm.oidc.config` с `rootCA` = `homelab-ca`, `configs.rbac.policy.csv`
`g, k8s-admins, role:admin`, ресурсы controller/repoServer/server/redis,
ServiceMonitor'ы `release: monitoring`), `argocd-gateway.yaml` (Gateway
`argocd-gateway`, LB-IP `192.168.88.213`, TLS `argocd-tls` от `homelab-ca`,
HTTPRoute `argocd` + редирект 301), `README.md`; `apps/` — `homelab-project.yaml`
(`AppProject homelab`: `sourceRepos` только репозиторий, destinations
`monitoring`/`keycloak`/`registry`/`public-gateway`/`argocd`/`kube-system` (ради
`ReferenceGrant` hubble-ui), `clusterResourceWhitelist` Namespace/ClusterRole/
ClusterRoleBinding/CiliumClusterwideNetworkPolicy/ClusterIssuer/AppProject),
`root/application.yaml` (`homelab-root`, app-of-apps, ручная синхронизация) и
Applications `monitoring-gateway`, `victoriametrics`, `keycloak`,
`public-gateway`, `registry`; `k8s/monitoring/argocd-alerts.yaml` (PrometheusRule,
группа `argocd.rules`: `ArgoCDAppOutOfSync` 30m, `ArgoCDAppUnhealthy` 15m,
`ArgoCDComponentDown` 10m); `k8s/keycloak/realm-homelab.json` — клиент `argocd`
(confidential, redirect `https://argocd.homelab.lan/auth/callback`,
`defaultClientScopes` `profile/email/groups`, мапперы `preferred_username`,
`audience-argocd`); `mikrotik/dns-static-argocd.rsc` (`argocd.homelab.lan →
192.168.88.213`); `images/common/images.list` (+2 образа), `build.sh`/`05-assets.sh`
(+чарт); `docs/plan.md`, `README.md`, `mikrotik/README.md`.

Проверено 21.12.2026:

```bash
kubectl -n argocd get pods -o wide
# argocd-application-controller-0, argocd-applicationset-controller-*, argocd-redis-*,
# argocd-repo-server-*, argocd-server-* — все Running 1/1 на nuc2 (под dex/notifications нет)
kubectl -n argocd get pods -o jsonpath='{range .items[*]}{.spec.containers[*].image}{"\n"}{end}' | rg 'quay.io|ecr-public|ghcr.io' || echo registry-ok
kubectl -n argocd get gateway argocd-gateway -o jsonpath='{.status.addresses[0].value}'   # 192.168.88.213
curl -s -o /dev/null -w '%{http_code}\n' --resolve argocd.homelab.lan:443:192.168.88.213 https://argocd.homelab.lan/      # 200
curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' --resolve argocd.homelab.lan:80:192.168.88.213 http://argocd.homelab.lan/  # 301 https://...
echo | openssl s_client -connect 192.168.88.213:443 -servername argocd.homelab.lan 2>/dev/null | openssl x509 -noout -subject -issuer
# subject=CN=argocd.homelab.lan, issuer=CN=homelab-ca
curl -s -o /dev/null -D - --resolve argocd.homelab.lan:443:192.168.88.213 https://argocd.homelab.lan/auth/login | rg -i '^location'
# 303 → https://sso.homelab.lan/realms/homelab/protocol/openid-connect/auth?client_id=argocd&redirect_uri=https%3A%2F%2Fargocd.homelab.lan%2Fauth%2Fcallback&...scope=openid+profile+email+groups
kubectl -n argocd get cm argocd-rbac-cm -o jsonpath='{.data.policy\.csv}'   # g, k8s-admins, role:admin
argocd app list      # homelab-root + 5 Applications; пилотные — Synced/Healthy (Target feat/gitops-argocd на время проверки ветки; после merge PR — main)
argocd app diff registry   # до sync — только дрейф tracking-id; после sync — пусто
```

Пилот синхронизирован (ручной `argocd app sync`): `registry`,
`monitoring-gateway`, `victoriametrics`, `public-gateway`, `keycloak` —
`Phase: Succeeded`, `Status: Synced/Healthy`; компоненты живы (Gateway `.212` →
`192.168.88.212`, `VMCluster metrics` — `updateStatus: operational`, `Cluster
keycloak-db` — `Cluster in healthy state`, `registry` readyReplicas 1).
`AppProject homelab` при первой попытке sync `monitoring-gateway` отклонил
`ReferenceGrant` в `kube-system` («namespace kube-system is not permitted in
project 'homelab'») — namespace `kube-system` добавлен в `destinations` (только
ради `hubble-ui-monitoring`, см. `apps/homelab-project.yaml`).

Дрейф живого кластера, вскрытый drift-детектом до первой синхронизации
(приведён в git, чтобы sync не сломал публичный вход — design D11):
`k8s/keycloak/deployment.yaml` — live-рев. 2 с `--hostname-strict=false` вместо
`--hostname=https://sso.homelab.lan`; `k8s/public-gateway/httproute-keycloak.yaml`
— фильтр `RequestHeaderModifier` `Forwarded: host=sso.homelab.rupreht.ru;proto=https`.

Drift-проверка: `kubectl -n registry label deploy registry
app.kubernetes.io/part-of=homelab-drift --overwrite` → `argocd app get registry`
`OutOfSync`; `argocd app sync registry` → `Synced`, метка вернулась в `homelab`;
повторный sync идемпотентен (resourceVersion Gateway `monitoring-gateway` не
меняется). Автосинка нет (`syncPolicy` пуст). Наблюдение: **лишние** поля в
живом объекте (метка `drift-check=true`, аннотация, `spec.minReadySeconds`)
Argo CD расхождением не считает (predicted-live) — не дают `OutOfSync` и не
удаляются sync'ом; удаление ресурса
(`servicemonitor victoriametrics-vmagent`) — `OutOfSync: Missing` и
восстанавливается sync'ом. Лишние поля после проверки убраны вручную.

Клиент `argocd` в живом realm `homelab` добавлен через Admin REST (временный
администратор в realm `master` создан/удалён); секрет клиента записан в `argocd-secret`
(`oidc.keycloak.clientSecret`) и в git не попал. `argocd-secret` переживает
`helm upgrade` (шаблон чарта без `data`-секции). OIDC-редирект проверен
(`/auth/login` → 303 на Keycloak с `client_id=argocd`).

Откат проверен 21.12.2026 и повторная раскатка выполнена: Applications удалены
без каскада (`kubectl -n argocd delete applications.argoproj.io --all`) —
пилотные объекты живы; `helm uninstall argo-cd -n argocd` — CRD
`applications/appprojects/applicationsets.argoproj.io` остались (`crds.keep:
true`); namespace `argocd` удалён. Остатки отката (tracking-аннотации
`argocd.argoproj.io/tracking-id` на управлявшихся объектах, PrometheusRule
`argocd-alerts`, A-запись DNS, клиент `argocd` в Keycloak, образы/чарт) описаны
в `k8s/argocd/README.md` («Удаление»). Чистая повторная раскатка по README
(8 шагов) прошла: 5 подов на `nuc2`, `argocd.homelab.lan` 200/301, OIDC-редирект
на Keycloak, все 5 Applications `Synced`/`Healthy`, `count(argocd_app_info)=6`.
Идемпотентность: повторный `helm upgrade --install` — `STATUS: deployed` без
пересоздания подов; повторный `kubectl apply -f k8s/argocd/argocd-gateway.yaml`
— `unchanged`.

Образ обновлён до `v3.6.7` (`helm upgrade --install` с новым `global.image.tag`):
5 подов перекатились на `argoproj/argocd:v3.6.7@sha256:a7a33ec4…`, `argocd
version --client` → v3.6.7, `/` → 200, `/auth/login` → 303 на Keycloak, все 5
Applications `Synced`/`Healthy`; `count(argocd_app_info)` — 6.

PR #27 смержен в `main` (squash, `de8f6aa`); `kubectl apply -f
apps/root/application.yaml` → root на `targetRevision: main`, `argocd app sync
homelab-root` → все 6 Applications `Synced`/`Healthy` на ревизии `de8f6aab…`;
change заархивирован: спека `openspec/specs/cluster/gitops-delivery/spec.md`,
запись — `openspec/changes/archive/2026-12-21-gitops-argocd/`.

### 21.12.2026 — CLI Argo CD через LAN-gateway (change `argocd-grpc-web-gateway`)

Проблема: `argocd login argocd.homelab.lan --grpc-web` через Cilium Gateway
получал `404 page not found` (`POST /session.SessionService/Create`,
`grpc-status: 12`), CLI работал только через `kubectl port-forward`. Причина:
`cilium-envoy` транслирует gRPC-web в gRPC (`content-type: application/grpc`),
а кластер бэкенда — `useDownstreamProtocolConfig`, TLS-листенер без ALPN `h2`
→ до `argocd-server` запрос идёт по HTTP/1.1, где gRPC не работает. Патч
Service `argocd-server` `appProtocol: kubernetes.io/h2c` не помог (Cilium
1.20.5 его игнорирует). Решение: `CiliumGatewayClassConfig` `cilium-homelab`
(`kube-system`) с `httpOptions.grpcWebTranslation.enabled: false` + `GatewayClass
cilium.spec.parametersRef` (манифест
`k8s/cilium/cilium-gateway-class-config.yaml`, чарт `cilium-1.20.5`
`parametersRef` не умеет). Версии не менялись (Cilium 1.20.5, чарт `argo-cd`
10.20.12, CRD Gateway API v1.6.3).

Проверено: фильтры Envoy у `cilium-gateway-argocd-gateway` —
`envoy.filters.http.grpc_stats,envoy.filters.http.router` (без `grpc_web`);
gRPC-web `curl` — `HTTP/1.1 200 OK`, `grpc-status: 13` (`cardinality
violation…`); `argocd login argocd.homelab.lan --grpc-web --skip-test-tls
--username admin --password invalid` — `rpc error: code = Unauthenticated
… Invalid username or password` (не 404); регрессия LAN-входов: Grafana `302`,
Alertmanager `200`, `sso.homelab.lan` `302`, UI Argo CD `200`, REST
`/api/v1/session` — `Invalid username or password`, `/auth/login` → `303` на
Keycloak; `argocd login` без `--skip-test-tls` печатает `WARNING: server is
not configured with TLS` (TLS-проба CLI не проходит — листенер без ALPN `h2`),
поэтому `--skip-test-tls` обязателен. Идемпотентность: повторные `kubectl
apply -f k8s/cilium/cilium-gateway-class-config.yaml` (`unchanged`) и `kubectl
patch gatewayclass cilium …` (`patched (no change)`). Откат проверен: `remove
/spec/parametersRef` → фильтр `grpc_web` возвращается в `CiliumEnvoyConfig`,
gRPC-web снова `404`; повторный `patch` → `200` (Envoy применяет конфиг через
несколько секунд). PR #29 смержен в `main` (squash, `7b38e7b`); change
заархивирован: спека `openspec/specs/cluster/gitops-delivery/spec.md`
дополнена требованием «CLI-доступ к Argo CD через LAN-gateway по gRPC-web»,
запись — `openspec/changes/archive/2026-12-21-argocd-grpc-web-gateway/`.

### 2026-12-21 — Защита памяти nuc3: перенос нагрузок и резервы kubelet (`nuc3-node-memory-resilience`)

Новых пинов версий/образов/чартов нет: Kubernetes 1.36.8, containerd 2.4.2,
VictoriaMetrics v1.158.0 (оператор 0.76.0), Tempo 3.2.2 / 3.1.2, registry
2.8.3, CNPG 0.30.0 / PostgreSQL 18.7-system-trixie, Keycloak 26.8.1, TopoLVM
0.43.0.

Проблема: `nuc3` — 4 CPU / ~3.85 GiB RAM (`3946636Ki`), при этом на ней
работали `vmstorage-metrics-2`, `tempo-0`, `registry`, `keycloak-db-3`; у
kubelet не было `systemReserved`/`kubeReserved` и стоял дефолтный
`evictionHard` (`memory.available: 100Mi`), `kubepods.slice/memory.max` был
равен всей памяти ноды. 21.12.2026 это дало memory reclaim storm
(`memory.events max = 194349`, ~1 млн major page faults, iowait ~73%),
`etcd-nuc3` — `slow fdatasync` до 8.2 с и `NodeNotReady`. До изменений
`kubectl top node nuc3` — `2790Mi` (`74%` от allocatable `3946636Ki`).

Изменено (манифесты/скрипты — change `nuc3-node-memory-resilience`):

- `k8s/monitoring/victoriametrics.yaml`: `vmstorage.replicaCount` 3 → 2,
  `nodeAffinity` `nuc1`/`nuc2` (RF2 и PVC 10Gi без изменений); `vminsert` —
  `rollingUpdate.maxUnavailable: 1` (без него hard anti-affinity на
  `nuc1`/`nuc2` + дефолтные 25%/25% дают дедлок выката при смене шаблона —
  `Pending` вместо замены реплик).
- `k8s/monitoring/tempo-values.yaml`: `nodeSelector` `nuc2`.
- `k8s/registry/registry.yaml`: `nodeSelector` `nuc1`.
- `k8s/keycloak/db-cluster.yaml`: `instances` 3 → 2, `synchronous.number`
  2 → 1, `nodeAffinity` `nuc1`/`nuc2`; `deployment.yaml`/`values.yaml`:
  `limits cpu "4"`/`memory 2Gi`, `startupProbe` 30/15/5/3 (бюджет 75 с),
  `readinessProbe.timeoutSeconds: 5`, `nodeAffinity` `nuc1`/`nuc2`.
- `k8s/kubelet-resources/`: `patch-kubelet-config.py` (`kube-system/kubelet-config`:
  `systemReserved 250m/512Mi/1Gi`, `kubeReserved 500m/512Mi/1Gi`,
  `evictionHard memory.available: 300Mi`, `evictionSoft memory.available: 500Mi`
  grace `1m`, `evictionPressureTransitionPeriod: 30s`);
  `apply-node-config.sh` (пер-нодовый конфиг, бэкап, `--rollback`),
  `README.md`.

Выполнено в кластере 21.12.2026 (PR #36 — манифесты/скрипты, PR #37 —
архивация kube-vip/alertmanager changes):

- Tempo `nuc3` → `nuc2`: tar `/var/tempo/traces` (524K, 282 записи) снят и
  восстановлен; старый PVC удалён, новый PV/PVC `storage-tempo-0` `Bound` на
  `nuc2`; `tempo-0` `1/1 Running` на `nuc2`; `/ready` → `ready`, трейс
  `123456789abcdef0123456789abcdef` → `200`. Старый PV/LV на `nuc3` удалены.
- registry `nuc3` → `nuc1`: tar `/var/lib/registry` (5.4G) перенесён с `nuc3`
  на `nuc1` по приватной сети (`http.server` на `10.10.200.13:18080` +
  `curl` на `nuc1`, `sha256` архива совпал — `aa54699b…`), распакован в PVC
  helper-подом на `nuc1` (2019 файлов, `5.4G`); каталог совпадает с
  зафиксированным до переноса: `sha256sum` `475a322c0a2c03073490129e87e5c0122f24c25cc29213b445c26dfc9ef94766`;
  `/v2/` → `200`; `crictl pull 192.168.88.210:5000/alpine:latest` на `nuc1` —
  образ получен от registry. Старый PV/LV на `nuc3` удалены, tar-бэкап на
  нодах удалён после проверки.
- CNPG `keycloak-db` 3 → 2 (`argocd app sync keycloak --prune=false`):
  `instances=2 ready=2 phase="Cluster in healthy state"`, primary
  `keycloak-db-2` (`nuc1`), поды `nuc1`/`nuc2`; Keycloak под на `nuc1`,
  `deployment rolled out`, `sso.homelab.lan` discovery → `200`.
- VMCluster `vmstorage` 3 → 2 (`argocd app sync victoriametrics`, затем
  `kubectl apply -f k8s/monitoring/victoriametrics.yaml` с
  `vminsert.rollingUpdate`): 2 пода `vmstorage` `Running` на `nuc1`/`nuc2`
  (`nodeAffinity`), `vmselect`/`vminsert` ×2 на `nuc1`/`nuc2`,
  `updateStatus=operational`, `replicationFactor=2`, на `nuc3` vmstorage нет;
  `vmselect` `query=up` → `success` (57 серий).
- Резервы kubelet: `patch-kubelet-config.py` (бэкап
  `/tmp/kubelet-config-20261221-151848.yaml`; повторный запуск — «уже
  обновлён»), `apply-node-config.sh` по одной ноде `nuc1` → `nuc2` → `nuc3`
  (бэкапы `/var/backups/kubelet-resources-20261221-1318xx`). До/после:
  `nuc3` allocatable `3946636Ki` → `2590856Ki` (ёмкость после ребута
  `3946632Ki` − 1Gi резервов − 300Mi eviction; требование «не более
  `2590860Ki`» выполнено), `kubepods.slice/memory.max` `2967609344` байт
  (≤ `2967613440`); `nuc1` allocatable `10792104Ki` / memory.max
  `11365687296`; `nuc2` allocatable `14888388Ki` / memory.max `15560282112`.
- Проверка под нагрузкой: два замера `kubepods.slice/memory.events max` на
  `nuc3` с интервалом >5 мин — `1747` → `1747` (не растёт), `MemAvailable`
  `1073–1244 MiB` (≥500), `kubelet active`, все 3 ноды `Ready`, etcd 3/3
  healthy. `kubectl top node nuc3` после резервов показывает
  `MEMORY 94–97%` (`2401–2468Mi`): metrics-server считает процент от
  нового allocatable `2590856Ki`, а не от ёмкости; абсолютное потребление
  снизилось `2790Mi` → `~2400Mi`, а критерии спеки (`memory.events max` не
  растёт, `MemAvailable ≥ 500 MiB`) выполнены.
- Идемпотентность/откат: повторный `apply-node-config.sh` на `nuc3` — «уже
  актуально», sha256 конфига и `uptime -s` не изменились; на `nuc1`
  `--rollback /var/backups/kubelet-resources-20261221-131854` вернул конфиг
  без `kubeReserved` (kubelet `active`), повторное применение — снова
  `kubeReserved`, allocatable `10792104Ki`, memory.max `11365687296`.
- Очистка: удалены старые PV/PVC и локальные LV на `nuc3` (tempo 10Gi,
  registry 20Gi, vmstorage-metrics-2 10Gi, keycloak-db-3 1Gi); на `nuc3`
  `lvs` — только `containerd`/`logs`/`root`/`topolvm_thinpool` (`0,00`),
  `kubectl get pv` без PV на `nuc3`, все PVC `Bound`.
- Итог: PR #38 смержен в `main` (`c9ebfdb`); `argocd` Applications
  `keycloak`/`victoriametrics`/`registry` — `Synced`/`Healthy`; change
  заархивирован 21.12.2026
  (`openspec/changes/archive/2026-12-21-nuc3-node-memory-resilience/`,
  спека `cluster/node-memory-resilience` и обновления `observability/*`).

### 2026-12-21 — Loopback-kubeconfig control-plane и SAN apiserver (`127.0.0.1`, без `kube.homelab.rupreht.ru`)

Новых пинов нет. Причина инцидента: `kube-scheduler-nuc3` и
`kube-controller-manager-nuc3` не стартовали с
`x509: certificate is valid for ... not 127.0.0.1`, потому что их kubeconfig
указывал на `https://127.0.0.1:6443`, а `apiserver.crt` (перегенерированный
при миграции на приватную сеть) не содержал IP SAN `127.0.0.1`; на `nuc1`/
`nuc2` kubeconfig'и указывали на LAN/приватные IP и работали.

Изменено 21.12.2026 (бэкапы — `/var/backups/cp-loopback-20261221-0549xx` на
нодах и `/var/backups/kubeadm-config-20261221-054906.yaml` на `nuc1`):

- `kube-system/kubeadm-config`: в `apiServer.certSANs` удалён
  `kube.homelab.rupreht.ru`, добавлен `127.0.0.1` (внешнего доступа к
  `apiServer` больше нет — MikroTik dst-nat и DNS-запись выведены).
- `apiserver.crt`/`apiserver.key` на всех трёх нодах перегенерированы
  (`kubeadm init phase certs apiserver --apiserver-advertise-address=10.10.200.x
  --control-plane-endpoint=192.168.88.2:6443
  --apiserver-cert-extra-sans=192.168.88.11,192.168.88.12,192.168.88.13,10.10.200.11,10.10.200.12,10.10.200.13,192.168.88.2,127.0.0.1
  --service-cidr=10.96.0.0/12 --service-dns-domain=cluster.local
  --kubernetes-version=v1.36.8`): SAN = `10.96.0.1`, `192.168.88.2`,
  `192.168.88.11–13`, `10.10.200.11–13`, `127.0.0.1` и DNS `kubernetes*`/`nucX`
  без `kube.homelab.rupreht.ru`; apiserver подхватил сертификат динамически
  (`readyz` по `https://127.0.0.1:6443` с проверкой CA — `ok`).
- `kubelet.conf`, `scheduler.conf`, `controller-manager.conf` на всех трёх
  нодах переведены на `server: https://127.0.0.1:6443`; kubelet перезапущен,
  static-поды scheduler/controller-manager перезапущены (`crictl stop
  --timeout 10`). Проверено: nuc1/nuc2/nuc3 `Ready`, `kube-apiserver-*`,
  `kube-scheduler-*`, `kube-controller-manager-*`, `etcd-*` — `1/1 Running`,
  x509-ошибок в логах нет, лидер-лизы выбираются, etcd 3/3 `started` и
  healthy.

### 2026-12-23 — Самообслуживание Valkey (`valkey-cache-operator`)

Пины новой фичи (таблица «Пины» выше) сверены 23.12.2026:

- чарт `valkey-operator` **0.6.0** (app `v0.6.0`) — релиз
  `hyperspike/valkey-operator v0.6.0` от 22.12.2026, asset
  `valkey-operator-0.6.0.tgz` `sha256:0b22a3ad…`; OCI-чарт
  `oci://ghcr.io/hyperspike/charts/valkey-operator` той же версии;
- образы: `hyperspike/valkey-operator:v0.6.0`
  (`sha256:409fd56d…`), `hyperspike/valkey:9.2.1` (`sha256:5c008379…` — дефолт
  `VALKEY_VERSION ?= 9.2.1` в Makefile `v0.6.0`), `hyperspike/valkey-sidecar:v0.0.51`
  (`sha256:54bf27d1…` — дефолт `config.exporterImage` чарта). Дайджесты —
  manifest list (GHCR registry API 23.12.2026), копии в `192.168.88.210:5000`
  (`crane copy` без `--platform` сохраняет дайджест manifest list; с
  `--platform linux/amd64` дайджест меняется — так копировать нельзя).

Установлено 23.12.2026 (проверено на живом кластере): оператор в
`valkey-operator-system` (cluster-wide), `ClusterRole valkey-editor`
(aggregate-to-edit: `valkeys`/`valkeyusers`), `ClusterRoleBinding`
`valkey-operator-metrics-reader` → `monitoring/vmagent-scraper`; пример
`k8s/valkey/examples/valkey.yaml` проверен в временном `dev-demo`
(`k8s/access/tenant.sh demo`): `Ready=true`, под `2/2` на `nuc2`, PVC
`1Gi` `topolvm-thin-retain` `Bound`, `appendonly yes`, переживает удаление пода;
из чужого namespace (`keycloak`) порт 6379 недоступен (`nc` rc=1); `ValkeyUser`
`app-user` — `Ready`, `SET app:1` → `OK`, `SET other:1` → `NOPERM`; метрики
`valkey_cluster_ready{namespace="dev-demo",name="valkey"}=1`, `up` оператора и
экспортёра `=1`, правила `valkey-operator.valkeys`/`.operator` в VMAlert;
повторный `helm upgrade --install` и `kubectl apply` не перекатывают поды;
после `helm uninstall` CRD и `Valkey` CR живы, данные читаются; после
`kubectl delete valkey` PVC остаётся `Bound` (`Retain`). Демо-объекты удалены
(PVC/PV и ns `dev-demo`; LV `pvc-<uuid>` на ноде — вручную, если остался).

Замечания по ходу: `spec.extraConfig` — строка `valkey.conf` (юниты памяти
Valkey `mb`, а не `Mi`: `maxmemory 384mb`); в контейнере выставлен
`REDISCLI_AUTH`, для проверки `NOAUTH` его снимают (`env -u REDISCLI_AUTH`, иначе `PONG`).

### 2026-12-23 — Закрытие публичного WAN-входа (`close-public-ingress`)

Новых пинов нет. По решению оператора внешний доступ к IdP (`sso.homelab.rupreht.ru`,
WAN:443 → `192.168.88.220:443`) и Kubernetes API (`kube.homelab.rupreht.ru:6443`,
WAN:6443 → `192.168.88.2:6443`) закрыт на MikroTik; кластерные объекты
`public-gateway` и настройки apiserver оставлены. На момент проверки на MikroTik
всё ещё был 4 правила публичного входа (`public ingress 443 -> gateway .220`,
`public ingress forward 443`, `kube api 6443 -> vip .2`, `kube api forward 6443`) —
удалены 23.12.2026; create-скрипты `mikrotik/public-ingress.rsc` и
`mikrotik/kube-api-public-ingress.rsc` удалены из git, вместо них добавлен
идемпотентный `mikrotik/close-public-ingress.rsc` (удаление по comment, без
`wanIp`; повторный импорт — `Already absent` ×4). DNS-записи Cloudflare
(`sso`/`kube` → WAN-IP) оставлены, порты с WAN закрыты.

Проверено 23.12.2026:

```bash
# MikroTik: правил публичного входа нет
ssh 192.168.88.1 '/ip/firewall/nat/print where comment~"public ingress" or comment~"kube api"; /ip/firewall/filter/print where comment~"public ingress" or comment~"kube api"'
# -> пусто; в /ip/firewall/nat остались только redirect dns-query и defconf: masquerade

# Внешний хост (h31.netangels.ru, не LAN): оба входа недоступны
curl -m 5 -o /dev/null -w '%{http_code}\n' https://sso.homelab.rupreht.ru/              # -> 000 (timeout, curl 28)
curl -m 5 -o /dev/null -w '%{http_code}\n' https://kube.homelab.rupreht.ru:6443/livez   # -> 000 (timeout, curl 28)

# LAN-доступы не затронуты
curl -sk -o /dev/null -w '%{http_code}\n' --resolve sso.homelab.lan:443:192.168.88.211 https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration  # 200
curl -sk -o /dev/null -w '%{http_code}\n' --resolve argocd.homelab.lan:443:192.168.88.213 https://argocd.homelab.lan/                                       # 200
curl -s -o /dev/null -w '%{http_code}\n' --resolve grafana.homelab.lan:443:192.168.88.212 https://grafana.homelab.lan/                                        # 302
curl -sk https://192.168.88.2:6443/livez                                                 # ok
kubectl get nodes --no-headers                                                           # nuc1..nuc3 Ready

# Кластерные объекты public-gateway сохранены
kubectl -n public-gateway get gateway public-gateway,httproute keycloak-public,certificate sso-homelab-rupreht-ru  # Programmed=True .220, Accepted=True, Ready=True
argocd app get public-gateway                                                            # Synced/Healthy
```

Откат (если понадобится): вернуть create-скрипты из истории git, заполнить
`wanIp` в локальной копии и импортировать — кластерные объекты и Certificate уже
на месте.

### 2026-12-23 — Удаление публичного входа Keycloak (`retire-public-gateway`)

Новых пинов нет. По решению оператора удалены `keycloak-public` и всё связанное
(кластер, git, Argo CD, Cloudflare DNS); cert-manager и его Secret'ы
(`cloudflare-api-token`, ACME-ключи) оставлены установленными. Keycloak возвращён
к фиксированному `--hostname=https://sso.homelab.lan` (был `--hostname-strict=false`
для двух входов).

Удалено 23.12.2026 (живой кластер): Argo CD Application `public-gateway`;
namespace `public-gateway` (каскадом: Gateway `public-gateway` + Service
`cilium-gateway-public-gateway`, HTTPRoute `keycloak-public`, Certificate/Secret
`sso-homelab-rupreht-ru`); ReferenceGrant `keycloak-http-public-gateway` (ns
`keycloak`; `keycloak-tls` остался); ClusterIssuer'ы `letsencrypt-prod` и
`letsencrypt-staging`. Из репозитория удалены `k8s/public-gateway/`,
`apps/public-gateway/`, `public-gateway` убран из `apps/homelab-project.yaml`;
`mikrotik/close-public-ingress.rsc` упрощён до правил kube-api 6443. В Cloudflare
удалена A-запись `sso.homelab.rupreht.ru` (TXT `_acme-challenge` не было).
`k8s/keycloak/deployment.yaml`: `--hostname-strict=false` →
`--hostname=https://sso.homelab.lan`, применено `kubectl apply -f
k8s/keycloak/deployment.yaml` (один рестарт пода `keycloak`, новый под
`keycloak-56c7c88667-6bcj9` 1/1 Running).

Проверено 23.12.2026:

```bash
kubectl get ns public-gateway                          # NotFound
kubectl get gateway,httproute -A | rg 'public-gateway|keycloak-public'   # пусто
kubectl get clusterissuer,certificate -A               # No resources found
kubectl -n keycloak get referencegrant                 # только keycloak-tls
kubectl get svc -A | rg '192.168.88.220'               # пусто (LB-IP .220 свободен)
kubectl -n argocd get application public-gateway       # NotFound
kubectl -n argocd get applications                     # homelab-root, keycloak, monitoring-gateway, registry, victoriametrics
kubectl -n cert-manager get pods                       # 3 пода Running (cert-manager оставлен)
dig +short @1.1.1.1 sso.homelab.rupreht.ru             # пусто (Cloudflare API: records [])
kubectl -n keycloak get deploy keycloak -o jsonpath='{.spec.template.spec.containers[0].args}'  # --hostname=https://sso.homelab.lan, без --hostname-strict=false
kubectl -n keycloak rollout status deploy/keycloak     # successfully rolled out
curl -sk https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration | jq -r .issuer  # https://sso.homelab.lan/realms/homelab
curl -sk -o /dev/null -w '%{http_code}\n' https://sso.homelab.lan/admin/   # 302 (LAN)
curl -s -o /dev/null -D - --resolve argocd.homelab.lan:443:192.168.88.213 https://argocd.homelab.lan/auth/login | rg -i '^location'
# 303 -> https://sso.homelab.lan/realms/homelab/protocol/openid-connect/auth?...client_id=argocd...
curl -sk -o /dev/null -w '%{http_code}\n' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration  # 200
curl -sk -o /dev/null -w '%{http_code}\n' https://192.168.88.2:6443/livez   # 200
kubectl get nodes --no-headers | wc -l                 # 3 (все Ready)
```

Примечание: `homelab-root` в Argo CD остаётся `OutOfSync`, пока удаление
`apps/public-gateway/` не попадёт в `main` (Argo CD читает remote-репозиторий);
после merge PR — `Synced`.

### 2026-12-23 — Toleration TopoLVM на taint `dedicated` (`topolvm-nuc3-taint-toleration`)

Новых пинов нет (чарт `topolvm` 17.4.0 / образ `topolvm-with-sidecar:0.43.0`
не менялись). Причина алерта `KubeDaemonSetMisScheduled [topolvm-system]`:
на `nuc3` стоит taint `dedicated=blocked:NoSchedule`, а DaemonSet'ы
`topolvm-lvmd-0` и `topolvm-node` имели toleration только на
`node-role.kubernetes.io/control-plane`, поэтому
`desiredNumberScheduled` был `2` при живых подах на всех трёх нодах
(`numberMisscheduled: 1`).

`k8s/storage/topolvm/values.yaml`: в `lvmd.tolerations` и `node.tolerations`
добавлена toleration `key: dedicated`, `operator: Exists`,
`effect: NoSchedule`; `controller.replicaCount` приведён к `2` (фактически
контроллер с 21.12.2026 работал в 2 репликах на `nuc1`/`nuc2`, helm-манифест
при этом рендерил `replicas: 3`). Применено 23.12.2026:
`helm upgrade --install topolvm /tmp/topo/topolvm-17.4.0.tgz --namespace
topolvm-system --version 17.4.0 -f k8s/storage/topolvm/values.yaml`
(REVISION 2 → 4: ревизия 3 — раскатка, ревизия 4 — проверка идемпотентности,
UID подов `lvmd`/`node` не изменились). Rolling update DaemonSet'ов прошёл
по одному поду (`maxUnavailable: 1`); при старте `topolvm-node` на `nuc3`
дважды упал с `dial unix /run/topolvm/lvmd.sock: no such file or directory`,
пока перезапускался `lvmd`, затем перезапустился сам и вышел в `3/3 Running`.
Taint на `nuc3` и PVC/LV/StorageClass не менялись.

Проверено 23.12.2026:

```bash
kubectl -n topolvm-system get ds -o custom-columns='NAME:.metadata.name,DESIRED:.status.desiredNumberScheduled,CURRENT:.status.currentNumberScheduled,READY:.status.numberReady,MISSCHED:.status.numberMisscheduled'
# topolvm-lvmd-0 3 3 3 0; topolvm-node 3 3 3 0
kubectl -n topolvm-system get pods -o wide
# topolvm-controller ×2 на nuc1/nuc2; lvmd и node — по поду на nuc1/nuc2/nuc3 (Running)
kubectl get node nuc3 -o jsonpath='{.spec.taints}'
# [{"effect":"NoSchedule","key":"dedicated","value":"blocked"}]
kubectl get node nuc3 -o jsonpath='{.status.conditions[?(@.type=="MemoryPressure")].status}'
# False
kubectl get pvc -A | rg -v Bound   # пусто (все PVC Bound)
curl -s --resolve alertmanager.homelab.lan:443:192.168.88.212 'https://alertmanager.homelab.lan/api/v2/alerts?active=true' | jq -r '.[].labels.alertname'
# InfoInhibitor, Watchdog (алертов по topolvm-system нет)
```

### 2026-12-24 — Актуализация реестра и сокращение колонки версий

Проблема: колонка «Версия в репозитории» разрослась тегами с дайджестами
(`@sha256:…`) и путями приватного registry — таблица не читается; дата проверки
в шапке (21.12.2026) отставала от журнала (записи до 23.12.2026), а upstream и
живой кластер с 21.12.2026 не сверялись.

Сделано: в колонке «Версия в репозитории» оставлена одна версия на компонент
(у чартов — версия чарта; дайджесты, теги образов и app-версии — в
`images/common/images.list`, values, чартах и журнале); колонки приведены к
единому виду: «Где закреплено» — ссылки на файлы и переменные кодом,
«Источник» — только ссылки с краткими пометками; дата проверки,
блок «Пины совпадают» и матрица совместимости приведены к 24.12.2026; записи
журнала 10.12–23.12.2026 не менялись.

Проверено 24.12.2026:

```bash
kubectl get nodes -o wide          # nuc1/nuc2/nuc3: v1.36.8, containerd://2.4.2, Debian 13.8
helm list -A                       # 13 релизов: чарты и app-версии = таблица «Пины»
kubectl get pods -A -o json | jq -r '.items[] | .spec.containers[].image' | sort -u
# теги и дайджесты совпадают с images/common/images.list
ssh 192.168.88.11 'dpkg-query -W kubeadm kubelet kubectl cri-tools kubernetes-cni containerd.io base-files'
# 1.36.8-1.1 / 1.36.8-1.1 / 1.36.8-1.1 / 1.36.0-1.1 / 1.9.1-1.1 / 2.4.2-4~debian.13~trixie / 13.8+deb13u8 (все три ноды)
ssh 192.168.88.1 '/system/resource/print'          # version: 7.25.3, build-time 2026-12-07, hAP ac
ssh 192.168.88.1 '/system/package/update/check-for-updates; :delay 10s; /system/package/update/print'
# installed-version: 7.25.3, latest-version: 7.25.3, status: System is already up to date (channel stable)
curl -s https://dl.k8s.io/release/stable.txt        # v1.38.0
curl -s https://dl.k8s.io/release/stable-1.36.txt   # v1.36.8
helm repo update && helm search repo <chart> --versions | head -3
curl -s https://api.github.com/repos/<org>/<repo>/releases?per_page=5
```

| Что | Пин (репозиторий = кластер) | Upstream 24.12.2026 | Решение |
| --- | --- | --- | --- |
| Kubernetes | v1.36.8 | 1.38.0 (16.12.2026) — stable; 1.36.8 — последний патч ветки 1.36 (1.36.9 — 12.01.2027) | не апгрейдим: 1.37/1.38 вне e2e Cilium 1.20 и TopoLVM 0.43 |
| Cilium | 1.20.5 | 1.20.6 (17.12.2026); 1.21 — только pre.5 | патч доступен, взять отдельным change (новые образы + офлайн-набор) |
| Gateway API | v1.6.3 | v1.7.1 (18.12.2026) | не берём: Cilium 1.20 объявляет v1.6.3 |
| TopoLVM | чарт 17.4.0 / 0.43.0 | без изменений | — |
| Argo CD | чарт 10.20.12 + образ v3.6.7 (override тега) | чарт 10.20.14 (24.12.2026) и 10.20.13 (22.12.2026) с appVersion v3.6.7 | не апгрейдим; после апгрейда override тега снимается (отдельный change) |
| cert-manager | v1.21.3 | v1.22.0 и v1.21.4 | кандидат на отдельное окно |
| Keycloak | keycloakx 7.4.0 / 26.8.1 | keycloakx 7.4.1 / 26.8.3 | кандидат (rolling-апгрейд IdP) |
| kube-prometheus-stack | 96.8.1 | 96.9.5 | кандидат (Grafana/Alertmanager/CRD; Prometheus отключён) |
| Loki | 7.7.0 / 3.6.20 | 7.8.0 / 3.6.21 | кандидат |
| Tempo | 3.2.2 / 3.1.2 | без изменений | — |
| VictoriaMetrics | 0.69.0 / v0.76.0 / v1.158.0 | без изменений | — |
| metrics-server | 3.14.0 / 0.9.0 | без изменений | — |
| CloudNativePG | 0.30.0 / 1.31.0 | без изменений | — |
| valkey-operator | 0.7.0 | v0.7.0 (24.12.2026) — последняя | апгрейд 0.6.0 → 0.7.0 выполнен в change `valkey-ha-standalone-replicas` (standalone replicas + operator failover, 2 реплики оператора) |
| kube-vip | v1.3.2 | v1.3.3 (21.12.2026) | кандидат (не в одном окне с k8s) |
| containerd | 2.4.2-4~debian.13~trixie | 2.4.4 (22.12.2026); также 2.3.9 / 2.0.15 | кандидат, отдельным окном |
| helm | v3.22.1 | v3.22.2 (06.12.2026), v4.3.3 | v4 (мажор) не берём; v3.22.2 — при следующей пересборке |
| kubelogin | v1.36.5 | v1.36.5 — последняя | — |
| MikroTik RouterOS | 7.25.3 | на роутере: installed 7.25.3, latest 7.25.3, `System is already up to date` (channel stable) | пин актуален, апгрейд не нужен (`/system/resource/print` → 7.25.3, build 2026-12-07, hAP ac, uptime 1w5h) |
| OpenSpec CLI | 2.4.1 | 2.4.2 | dev-инструмент, не на нодах; вне пинов кластера |

Вердикт: пины и живой кластер совпадают (таблица «Пины» = `helm list -A` =
образы подов = `images/common/images.list`; дайджесты подов не изменились);
апгрейдов не выполняли, новые версии зафиксированы здесь как кандидаты на
отдельные change (правило 6 из раздела 3). Проверка репозитория:
`git grep -n '1\.36\.7' -- ':!cache' ':!openspec'` — совпадения только в
исторических разделах docs и runbook (`plan.md`, `upgrade-k8s-patch.md`, «было →
стало»), пинов со старыми версиями нет. Живой кластер: Argo CD приложения
`homelab-root` и `keycloak` — `OutOfSync` при `Healthy` (расхождение манифестов,
не версий: образы подов совпадают с пинами).

### 2026-12-24 — CVE-проверка пакетов и зависимостей перед плановым обновлением

Инструменты: `trivy` 0.77.0 (DB от 24.12.2026, severity CRITICAL/HIGH),
GitHub Security Advisories (`gh api advisories`), Debian security-tracker
(`security-tracker.debian.org/tracker/data/json`, 24.12.2026), release notes
upstream. Просканированы 40 образов (все работающие + `images/common/images.list`;
`trivy image` remote и локально из OCI-выгрузки containerd), rootfs нод по
`dpkg` (все три ноды), project-level advisories по Go-модулям. Не сканировались
из-за медленной сети (оценка — по advisories/release notes): `cilium/cilium`
(осн. образ), `cilium-envoy`, `argocd`, `keycloak`, `postgresql`, `topolvm`,
`otel-collector-contrib`.

**Ноды (Debian 13.8; trivy rootfs + Debian tracker):**

| Нода | CRIT/HIGH | no-DSA (Debian не фиксит) | fix pending | доступно исправление |
| --- | --- | --- | --- | --- |
| `nuc1` | 218 (7 CRIT) | 171 | 47 | 0 — обновлён 24.12.2026: `sudo` `1.9.16p2-3+deb13u9`, CVE-2026-150135 закрыт |
| `nuc2` | 216 (7 CRIT) | 169 | 47 | 0 — обновлён 24.12.2026: `sudo` `+deb13u9` |
| `nuc3` | 216 (7 CRIT) | 169 | 47 | 0 — обновлён 24.12.2026: `sudo` `+deb13u9` |

- Действие по CVE на нодах выполнено 24.12.2026 на всех трёх нодах
  (`apt-get update && apt-get upgrade`: `sudo` → `1.9.16p2-3+deb13u9`; на
  `nuc1` было `+deb13u5`, HIGH CVE-2026-150135 закрыт, на `nuc2`/`nuc3` было
  `+deb13u8`). Изменился только `sudo` — пины не тронуты: `containerd.io`
  `2.4.2-4~debian.13~trixie`, kube* `1.36.8-1.1`, ядро `6.12.122-1`, `base-files`
  `13.8+deb13u8`. Повторный trivy по новому `dpkg`: `nuc1` 218 CRIT/HIGH,
  `nuc2`/`nuc3` 216, **0 с доступным фиксом**, 7 CRIT (все no-DSA), `fix pending`
  47/47/47 (Debian фикса ещё не выпустил).
- Все 7 CRITICAL — no-DSA («Minor issue»): `liblmdb0`
  (CVE-2019-16224/16225/16227), `libxml2` CVE-2026-6653, `openssh-client`/
  `-server`/`-sftp-server` CVE-2026-60002. 47 «fix pending» — `grub2` (25),
  `krb5` (15), `expat` (3), `vim` (2), `wpa` (1), `xfsprogs` (1): фикса от
  Debian ещё нет — мониторить.
- Ядро `linux-image-6.12.122+deb13-amd64` = `trixie-security` `6.12.122-1`
  (актуально), `base-files` `13.8+deb13u8` (13.8).

**Компоненты (project-level advisories + сканы образов):**

| Компонент | Пин | Что нашлось | Действие |
| --- | --- | --- | --- |
| containerd | 2.4.2 | security-релизы 2.4.3/2.4.4: GHSA-mg9q-2m7w-vv47 high (CVE-2026-156993 — host binary exec при checkpoint restore), GHSA-pg7v-24wh-2qrv medium (CVE-2026-156994), GHSA-f8w3-6xjc-xvf6 low (CVE-2026-53490), runc CVE-2026-133553 (→ runc v1.6.1); в 2.4.3 — go-jose 4.1.7, x/net 0.60.0, runc 1.5.3 | обновить `containerd.io` до **2.4.4** отдельным окном (снять pin hold, пересобрать офлайн-набор) |
| helm | 3.22.1 | 3.22.2 — security-релиз: 7 GHSA (1 high GHSA-7jrj-346p-74mh, 6 medium: 2hw7, 93vf, pc4m, 57p9, h9jf, qjw6), все `<= 3.22.1` | обновить до **v3.22.2** (пересборка ISO/образов) |
| Cilium | 1.20.5 | 1.20.6: security-бампы зависимостей (x/net 0.64.0, semver 3.1.3, go-openapi/swag/yamlutils 0.27.1); chart 1.20.6 поднимает hubble-relay 1.20.6, hubble-ui/backend **0.13.7** (в 0.13.6 — CRIT CVE-2026-37236 в grpc-gateway v1.16 без фикса в v1), certgen 0.4.15 | обновить до **1.20.6** (чарт + образы; e2e по-прежнему 1.33–1.36) |
| Keycloak | 26.8.1 | 26.8.3/26.8.4 — security-релизы: 26.8.3 — CVE-2026-18967, 97176, 105302, 107604, 109082, 114438, 116470, 116468; 26.8.4 — CVE-2026-118425, undertow CVE-2026-28367/68/69, CVE-2026-125652, 133221, 133220, 133228, 133224, 133225, 133537, 133536, 136703, 137602 | keycloakx **7.4.1** (app 26.8.3) + образ **26.8.4** (тег) — rolling-апгрейд IdP |
| kube-prometheus-stack | 96.8.1 | 96.9.5 поднимает grafana **13.4.0 → 13.4.1** (13.4.1: 7 CVE — 110329, 111006, 119063, 130388, 130389, 130404, 142621), k8s-sidecar 2.18.0 → 2.18.1, kube-webhook-certgen 1.11.2 → 1.11.3 | обновить до **96.9.5** |
| Grafana / Loki / Tempo / k8s-sidecar | 13.4.0 / 3.6.20 / 3.1.2 / 2.5.0+2.18.0 | grafana 13.4.0 — 8 HIGH Go deps (github.com/grafana/tempo, x/net, stdlib); loki 3.6.20 — 6 HIGH; tempo 3.1.2 — 8 HIGH; sidecar 2.5.0 — **3 CRIT + 62 HIGH** (Alpine 3.5.4 OpenSSL CVE-2026-31789, certifi CVE-2026-144304, Go 1.20.8 stdlib CVE-2024-24790/CVE-2025-68121), sidecar 2.18.0 — 4 HIGH. Loki 3.6.21/22/24 — security-бампы (x/crypto 0.59.0, otel sdk/log, go-openapi/swag HIGH, x/net 0.64.0). **chart loki 7.8.0 всё ещё тянет sidecar 2.5.0** | Loki **7.8.0** + образ **3.6.24** + `sidecar.image.tag: 2.18.1`; KPS 96.9.5 закрывает grafana/sidecar/certgen; tempo 3.1.2 — последний |
| Valkey | 9.2.1 | 9.2.2 (09.12.2026) — SECURITY: CVE-2026-125939, 125940, 125941; образ `hyperspike/valkey:9.2.1` — 3 HIGH (Alpine), `valkey-sidecar:v0.0.51` — 1 CRIT + 31 HIGH (Go 1.23.4 stdlib CVE-2025-68121) | поднять `VALKEY_VERSION` до **9.2.2** (нужен образ hyperspike 9.2.2) |
| registry | 2.8.3 | образ: **2 CRIT** + 33 HIGH (Go 1.20.8 stdlib CVE-2024-24790, CVE-2025-68121; grpc-gateway v1.16 CVE-2026-37236 без фикса) | отдельный change на **distribution v3.1.5** (21.12.2026) — не в этом окне |
| Kubernetes | 1.36.8 | kube-apiserver/scheduler: CRIT CVE-2026-37236 (grpc-gateway → 2.29.0), HIGH CVE-2026-39883 (otel sdk RCE → 1.43.0), grpc (CVE-2026-84304/84445), x/net (CVE-2026-97044), stdlib Go 1.26.11 → 1.26.12 (CVE-2026-97044/97048/97049/97053); bundled CoreDNS **v1.14.2** — 2 CRIT + 69 HIGH: 7 HIGH-адвизори (vp29/qhmp/h8mm/63cw/2wpx → **1.14.3**; 9gm5/mrg3 → **1.14.7**); bundled etcd **3.6.8-0** — 2 CRIT + 54 HIGH: 6 адвизори etcd (q8m4 high → 3.6.9, rfx7 low → 3.6.9, x35m low → 3.6.11, 3wh4 medium → 3.6.13, 6vch + xg4h high → 3.6.14) | ждать **1.36.9** (12.01.2027 — обычно поднимает etcd/CoreDNS/Go); если раньше — только осознанное переопределение образов CoreDNS/etcd вне kubeadm-дефолта |
| cert-manager | v1.21.3 | advisories пин не затрагивают (GHSA-8rvj-mm4h-c258 high — только < 1.19.6 / < 1.20.3); образы — 7–8 HIGH Go deps (фиксы в новых сборках) | планово **v1.21.4** / **v1.22.0** |
| Argo CD | chart 10.20.12 / v3.6.7 | по advisories v3.6.7 не затронут (GHSA-fmxq-cgp8-87wp critical и GHSA-j6cw-g6p4-7hch high фиксят ≤ 3.5.x и 3.6.0-rc1); chart 10.20.14 = тот же образ v3.6.7 | не CVE-срочно; апгрейд чарта — планово |
| OTel operator | 0.132.0 / 0.165.0 | GHSA-cxh2-4639-vmc5 high (< 0.152) не затронут; образ — 6 HIGH Go deps | планово (пересборка upstream) |
| kube-vip | v1.3.2 | v1.3.3 — «bump libraries to accommodate CVE patches», Alpine 3.24.3 → 3.24.4; образ — 6 HIGH Go deps | обновить до **v1.3.3** |
| CNPG / metrics-server / TopoLVM / valkey-operator / KSM / prometheus-operator / alertmanager / node-exporter / busybox | — | CNPG GHSA-423p-g724-fr39 critical (< 1.28.3 / < 1.29.1) не затронут, образ — 1 HIGH; metrics-server — 28 HIGH Go deps; valkey-operator, KSM, prometheus-operator, prometheus-config-reloader, busybox — 0 находок; alertmanager 7 HIGH, node-exporter 6 HIGH; TopoLVM не сканировался | metrics-server/alertmanager/node-exporter — по мере пересборки upstream |

**Вердикт — приоритеты для планового обновления:**

1. **Сейчас (есть CVE с фиксом):** `containerd.io` 2.4.2 → **2.4.4**;
   `helm` v3.22.1 → **v3.22.2**; Cilium 1.20.5 → **1.20.6** (заодно
   hubble-ui 0.13.7); Keycloak 26.8.1 → **26.8.4** (чарт keycloakx 7.4.1);
   kube-prometheus-stack 96.8.1 → **96.9.5** (Grafana 13.4.1, sidecar 2.18.1,
   certgen 1.11.3); Loki 7.7.0 → **7.8.0** + образ **3.6.24** +
   `sidecar.image.tag: 2.18.1`; kube-vip v1.3.2 → **v1.3.3**; Valkey 9.2.1 →
   **9.2.2**; на нодах `apt-get update && apt-get upgrade` (`sudo`) выполнен
   24.12.2026 на всех трёх нодах (`sudo` `+deb13u9`, CVE-2026-150135 закрыт).
2. **Отдельным change / ждать:** Kubernetes **1.36.9** (12.01.2027 — Go
   stdlib/grpc в control-plane, CoreDNS 1.14.3+/etcd 3.6.9+ в бандле);
   registry 2.8.3 → **3.1.5** (мажорный апгрейд).
3. **Планово, не CVE-срочно:** cert-manager v1.21.4/v1.22.0, Argo CD chart
   10.20.14 (тот же образ v3.6.7), OTel operator, metrics-server,
   alertmanager, node-exporter (HIGH только в Go-зависимостях, закрываются
   пересборкой upstream), PostgreSQL 18.7 — уже последний минор (12.11.2026),
   Tempo 3.1.2 — последний.
4. **Ограничения проверки:** не сканировались 7 образов (cilium/cilium, envoy,
   argocd, keycloak, postgresql, topolvm, otel-collector-contrib) — по ним
   выводы из advisories/release notes; 171/169 no-DSA находок Debian — принятый
   риск stable, не действие.

### 2026-12-24 — TLS Let's Encrypt для raspisatr (`raspisatr-letsencrypt-tls`)

Новых пинов нет (cert-manager v1.21.3 уже установлен). Сертификат
`raspisatr.homelab.rupreht.ru` переведён с `homelab-ca` на Let's Encrypt (prod)
без публичного входа:

```bash
kubectl apply -f k8s/raspisatr/tls/letsencrypt.yaml
kubectl get clusterissuer letsencrypt-prod          # READY=True (ACME-аккаунт зарегистрирован)
kubectl -n gateway-system wait certificate/raspisatr-tls --for=condition=Ready --timeout=5m
kubectl -n gateway-system get certificate raspisatr-tls -o jsonpath='{.spec.duration}{" "}{.spec.renewBefore}'   # 2160h 720h
echo | openssl s_client -connect 192.168.88.214:443 -servername raspisatr.homelab.rupreht.ru 2>/dev/null | openssl x509 -noout -issuer -dates -ext subjectAltName
curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login   # 200 0
```

Проверено 24.12.2026: `issuer=C=US, O=Let's Encrypt, CN=YR1`,
`subject=CN=raspisatr.homelab.rupreht.ru`, `notBefore=Dec 24 11:02:04 2026 GMT`,
`notAfter=Mar 24 11:02:03 2027 GMT`, SAN `DNS:raspisatr.homelab.rupreht.ru`;
`curl` без `-k` — `200 0`; TXT `_acme-challenge.raspisatr.homelab.rupreht.ru`
удалён solver'ом; WAN-правила не менялись, публичная A-запись в Cloudflare не
трогалась. DNS-01 через Cloudflare (Secret `cert-manager/cloudflare-api-token`),
ACME-ключ `letsencrypt-prod-account-key` переиспользован, email `git@rupreht.ru`.

### 2026-12-24 — публичный WAN-вход raspisatr и wildcard `*.homelab.rupreht.ru` (`raspisatr-public-ingress`)

Новых пинов нет: используются Cilium 1.20.5 (Gateway API, LB IPAM, BGP),
cert-manager v1.21.3, Gateway API CRD v1.6.3, MikroTik RouterOS 7.25.3 — как в
разделе 1. Изменены только манифесты Gateway/TLS, скрипт MikroTik, DNS и
документация.

Кластер (DNS-01 Cloudflare, `ClusterIssuer letsencrypt-prod`):

```bash
kubectl -n gateway-system get certificate raspisatr-tls -o jsonpath='{.status.conditions[?(@.type=="Ready")].status} {.spec.dnsNames} {.spec.duration} {.spec.renewBefore}'
# -> True ["*.homelab.rupreht.ru"] 2160h 720h
kubectl -n gateway-system get gateway raspisatr-gateway -o jsonpath='{.status.addresses[0].value} {.status.conditions[?(@.type=="Programmed")].status}'
# -> 192.168.88.214 True
kubectl -n dev-raspisatr get httproute
# -> raspisatr-api, raspisatr-http-redirect, raspisatr-webui — все Accepted=True ResolvedRefs=True
echo | openssl s_client -connect 192.168.88.214:443 -servername raspisatr.homelab.rupreht.ru 2>/dev/null | openssl x509 -noout -issuer -dates -ext subjectAltName
# -> issuer=C=US, O=Let's Encrypt, CN=YR2; notBefore=Dec 24 12:28:30 2026 GMT;
#    notAfter=Mar 24 12:28:29 2027 GMT; DNS:*.homelab.rupreht.ru
dig +short @1.1.1.1 TXT _acme-challenge.homelab.rupreht.ru        # пусто
kubectl -n cert-manager get challenges.acme.cert-manager.io        # No resources found
```

Выявлено и исправлено при выпуске: сначала в `dnsNames` было два имени
(`raspisatr.homelab.rupreht.ru` и `*.homelab.rupreht.ru`) — Let's Encrypt
отклонил заказ `400 urn:ietf:params:acme:error:malformed: Domain name
"raspisatr.homelab.rupreht.ru" is redundant with a wildcard domain in the same
request`. Оставлен только wildcard SAN (он покрывает и `raspisatr.*`); после
ошибки сертификат ушёл в backoff на 2 часа — удалены failed CR/order (`raspisatr-tls-2`),
перезапущен `deploy/cert-manager`, сброшены `status.failedIssuanceAttempts` и
`status.lastFailureTime` → перевыпуск прошёл (`NotAfter` 24.03.2027).

MikroTik (ssh 192.168.88.1, `mikrotik/public-ingress-raspisatr.rsc`, `wanIp` —
фактический WAN-IP, в git placeholder):

```text
/ip/firewall/nat/print detail where comment~"public ingress"
# -> 2 dst-nat: 80 и 443 → to-addresses=192.168.88.214, in-interface=ether1, dst-address=92.54.127.201
/ip/firewall/filter/print detail where comment~"public ingress"
# -> 2 accept: dst-address=192.168.88.214, dst-port=80/443, in-interface=ether1, connection-state=new
```

Повторный импорт — `dst-nat 80/443: already present`, `forward accept 80/443:
already present` (идемпотентно, дублей нет).

Cloudflare DNS (зона `rupreht.ru`, scoped-токен из Secret
`cert-manager/cloudflare-api-token`):

```text
created: True *.homelab.rupreht.ru 92.54.127.201 proxied= False
dig +short @1.1.1.1 foo.homelab.rupreht.ru         # 92.54.127.201
dig +short @1.1.1.1 raspisatr.homelab.rupreht.ru    # 92.54.127.201
```

Проверка из LAN (`--resolve ...:192.168.88.214`): `/app/login` → `200 0`,
`/` → `404 0`, `foo` https → `404 0`, `foo` http → `301
https://foo.homelab.rupreht.ru:443/x` (Envoy добавляет `:443`), `/internal/health`,
`/healthz`, `/metrics` → `404`. Из LAN хайрпин на WAN-IP не работает (dst-nat
требует `in-interface=ether1`), поэтому внешние проверки — через внешние узлы
(`check-host.net`):

```text
https://raspisatr.homelab.rupreht.ru/app/login  -> 200 OK (ru2/ru5, 92.54.127.201)
http://raspisatr.homelab.rupreht.ru/app/login   -> 301 Moved Permanently (il2/vn1)
https://foo.homelab.rupreht.ru/                 -> 404 Not Found (bg1/us3, TLS валиден)
92.54.127.201:6443 (check-tcp)                  -> Connection timed out (nl2/us3)
```

Runbook — [`../k8s/raspisatr/README.md`](../k8s/raspisatr/README.md),
[`../mikrotik/README.md`](../mikrotik/README.md).

### 2026-12-24 — Вход Grafana через Keycloak (`grafana-sso-keycloak`)

Новых пинов нет: чарт `kube-prometheus-stack` **96.8.1** (subchart `grafana`
15.4.1, Grafana **13.4.0-distroless** — дайджест из
`images/common/images.list`) и образы мониторинга не менялись; `generic_oauth` —
встроенный провайдер Grafana (плагины не ставятся, закрытый контур не
затронут).

Проверено 24.12.2026 на живом кластере:

- Keycloak realm `homelab` (живой, через Admin REST; временный админ `master`
  создан `kc.sh bootstrap-admin user` и удалён): группа `grafana-users`,
  клиент `grafana` (`publicClient: false`, redirect
  `https://grafana.homelab.lan/login/generic_oauth`, scopes
  `profile,email,groups`, мапперы `preferred_username`/`audience-grafana`); в
  id_token/userinfo — claim `groups` (`["grafana-users"]`); `realm-homelab.json`
  обновлён (без `secret`).
- `monitoring`: ConfigMap `grafana-oauth-ca` (публичный `homelab-ca.crt`, 1789
  байт), Secret `grafana-oauth` (`GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET`);
  `helm upgrade` (ревизия 23, чарт 96.8.1) с `server.root_url`,
  `auth.generic_oauth` (issuer `https://sso.homelab.lan/realms/homelab`,
  `client_id: grafana`, `role_attribute_path`, `role_attribute_strict: true`,
  `allow_sign_up: true`, `tls_client_ca: /etc/grafana/certs/homelab-ca.crt`,
  `signout_redirect_url`), `envFromSecret`, `extraConfigmapMounts`;
  `kubectl -n monitoring get sts grafana` → `1/1`; повторный `helm upgrade` не
  менял generation/revision пода.
- Вход (Authorization Code через форму Keycloak, curl с cookie-jar):
  `gv-test` (`grafana-users`) → `login=gv-test`, `role=Viewer`; `ga-test`
  (`k8s-admins`, затем обе группы) → `role=Admin`, `isGrafanaAdmin=false`;
  `gn-test` (без групп) → callback `302 /login`, `/api/user` `401`, в
  `/api/org/users` записи нет; повторный вход `gv-test` не дублирует запись;
  `/login/generic_oauth` → `302` на Keycloak с `redirect_uri`
  `https://grafana.homelab.lan/login/generic_oauth`; break-glass `admin`
  (basic auth) → `/api/user` `200`, `login=admin`, `isGrafanaAdmin=true`; logout
  → `302` на `https://sso.homelab.lan/realms/homelab/protocol/openid-connect/logout?...post_logout_redirect_uri=https%3A%2F%2Fgrafana.homelab.lan%2Flogin`.
- Откат (values без SSO + удаление Secret/ConfigMap) → `/login/generic_oauth`
  `302 /login`, `admin` `200`; возврат SSO проверен. Временные пользователи
  (`gv-test`/`ga-test`/`gn-test` и их записи Grafana) и временный админ удалены.
- Runbook: `k8s/monitoring/README.md`, `k8s/keycloak/README.md`,
  `docs/plan.md`; change `openspec/changes/grafana-sso-keycloak/`.

### 2026-12-24 — Публичный доступ к Grafana и IdP, Gateway переименован в public-gateway (`open-external-grafana-sso`)

Новых пинов нет: переиспользованы Gateway API v1.6.3 / Cilium 1.20.5,
cert-manager v1.21.3 (`ClusterIssuer letsencrypt-prod`), Keycloak 26.8.1,
kube-prometheus-stack 96.8.1 (Grafana 13.4.0), argo-cd 10.20.12; в git добавлен
публичный корневой сертификат ISRG Root X1 (`k8s/keycloak/tls/letsencrypt-root-x1.crt`,
источник — `/etc/ssl/certs/ISRG_Root_X1.pem` ноды, SHA-256
`96:BC:EC:06:...:08:C6`). Новых образов/чартов/загрузок в кластер нет.

Проверено 24.12.2026 на живом кластере:

- MikroTik static DNS (`dns-static-sso.rsc`, `dns-static-grafana-public.rsc`):
  `sso.homelab.rupreht.ru` и `grafana.homelab.rupreht.ru` → `192.168.88.214`
  (существовавшая запись `sso.homelab.rupreht.ru` → `.220` исправлена на
  `.214`); повторный импорт — `already present`; `getent hosts` на ноде →
  `192.168.88.214`; WAN-правила MikroTik не менялись (2 dst-nat + 2 forward
  accept только для `.214:80/:443`).
- Gateway: `raspisatr-gateway` удалён, `public-gateway` (`k8s/gateway-api/public-gateway.yaml`,
  Application `gateway-api`) создан → `192.168.88.214 True`; `cilium-gateway-public-gateway`
  получил EXTERNAL-IP `.214`; HTTPRoute `public-http-redirect` (ns
  `gateway-system`), `raspisatr-webui`, `raspisatr-api`, `keycloak-public`,
  `grafana-external` — все `Accepted=True ResolvedRefs=True`; старый
  `raspisatr-http-redirect` удалён; TLS `raspisatr-tls` — `Ready=True`,
  перевыпуска не было (`issuer=Let's Encrypt`, SAN `DNS:*.homelab.rupreht.ru`).
- Keycloak: `--hostname=https://sso.homelab.rupreht.ru` (под перезапущен,
  `rollout status` успешен); discovery на `sso.homelab.rupreht.ru` и на
  LAN-алиасе `sso.homelab.lan` → `200`, `issuer=https://sso.homelab.rupreht.ru/realms/homelab`;
  `sso.homelab.lan/admin/` → `302`, `/admin/realms/homelab/events` → `401`.
- Realm `homelab`: `bruteForceProtected=true` (живой + `realm-homelab.json`),
  клиент `grafana`: `redirectUris` += `https://grafana.homelab.rupreht.ru/login/generic_oauth`,
  `post.logout.redirect.uris` = `https://grafana.homelab.rupreht.ru/*##https://grafana.homelab.lan/*`,
  `baseUrl` публичный; живая политика паролей сильнее гита (`length(16) and ...`)
  — не понижалась.
- API-сервер: `authentication-config.yaml` разложен на 3 ноды (бэкап
  `/etc/kubernetes/authentication-config.yaml.bak-open-external-20261224`),
  apiserver'ы перезапущены по одной ноде (`nuc2` → `nuc3` → `nuc1`), `readyz`
  `ok`, 3 ноды `Ready`; токен `oeg-test` (issuer публичный, `aud=kubernetes`,
  группы `k8s-admins`) принят: `kubectl auth whoami` → `username: oidc:oeg-test`,
  `auth can-i create namespaces` → `yes`. Временный пользователь `oeg-test` и
  временный админ `master` удалены.
- Argo CD: `helm upgrade` (ревизия 5, чарт 10.20.12, values: issuer публичный,
  `rootCA` ISRG Root X1) + rollout restart `argocd-server`; `/auth/login` → `303`
  на `https://sso.homelab.rupreht.ru/realms/homelab/protocol/openid-connect/auth?...client_id=argocd`.
- Grafana: ConfigMap `grafana-oauth-ca` (ключ `letsencrypt-root-x1.crt` +
  `homelab-ca.crt`), `helm upgrade` (чарт 96.8.1; `root_url
  https://grafana.homelab.rupreht.ru/`, OIDC URL публичные, `tls_client_ca
  /etc/grafana/certs/letsencrypt-root-x1.crt`); `/login/generic_oauth` → `302` с
  `redirect_uri=https%3A%2F%2Fgrafana.homelab.rupreht.ru%2Flogin%2Fgeneric_oauth`;
  вход `oeg-test` (Authorization Code) → `/api/user` `login=oeg-test`,
  `isGrafanaAdmin=false`, `/api/org/users` `role=Admin`; break-glass `admin`
  basic auth → `200`, `login=admin`, `isGrafanaAdmin=true`; logout → `302` на
  публичный logout с `post_logout_redirect_uri=https%3A%2F%2Fgrafana.homelab.rupreht.ru%2Flogin`.
- Из интернета (внешний хост `h31`, не LAN): discovery IdP `200` (TLS без `-k`
  валиден, `ssl_verify_result=0`); `/admin/` IdP → `403`; Grafana `/` → `302`,
  `/admin/users` → `403`; `raspisatr /app/login` → `200`; неизвестный хост
  `foo.homelab.rupreht.ru` → `404`; `alertmanager`/`argocd` хосты → `404`;
  WAN `92.54.127.201:6443` и `:8091`, `:8443` → `000` (закрыто). HTTP :80 с
  внешнего хоста `h31` вернул `426` от сети хостинга (не Envoy); из LAN через
  `.214` `http://grafana.homelab.rupreht.ru/` → `301
  https://grafana.homelab.rupreht.ru:443/`.
- Runbook: `k8s/gateway-api/README.md`, `k8s/keycloak/README.md`,
  `k8s/monitoring/README.md`, `k8s/access/README.md`, `k8s/argocd/README.md`,
  `k8s/raspisatr/README.md`, `mikrotik/README.md`, `docs/plan.md`; change
  `openspec/changes/open-external-grafana-sso/`.


### 2026-12-24 — HA Valkey без шардирования и прокси (`valkey-ha-standalone-replicas`)

Пины новой фичи (таблица «Пины» выше) сверены 24.12.2026:

- чарт `valkey-operator` **0.7.0** (app `v0.7.0`) — релиз
  `hyperspike/valkey-operator v0.7.0` от 24.12.2026 (PR #554 «standalone
  replicas with operator-driven failover, no Sentinel»), asset
  `valkey-operator-0.7.0.tgz` `sha256:e12ef4dbaff164930be1b01a385d9fee3a1f493b0fdb95f4b038c4e7ba87075d`;
- образ `hyperspike/valkey-operator:v0.7.0`
  (`sha256:9112049da88337ec61d45dc4aca4a4076e10e903af21017ce5d3c69085546817`,
  manifest list по `crane digest` 24.12.2026); копия в
  `192.168.88.210:5000/hyperspike/valkey-operator:v0.7.0` через `crane copy`
  без `--platform` (дайджест сохранён);
- `hyperspike/valkey:9.2.1` (`sha256:5c008379…`) и
  `hyperspike/valkey-sidecar:v0.0.51` (`sha256:54bf27d1…`) — без изменений
  (`Dockerfile.valkey` `VALKEY_VERSION ?= 9.2.1`, `config.exporterImage` чарта
  0.7.0); HAProxy-образ не нужен — режим `standalone` + `replicas` работает
  без `sentinel`/HAProxy.

Применено и проверено на живом кластере 24.12.2026: CRD из `crds/` чарта
обновлены вручную (`kubectl apply -f valkey-operator/crds/`); `helm upgrade` до
0.7.0 с `controllerManager.replicas: 2` и `topologySpreadConstraints`
(`maxSkew: 1`, `hostname`, `DoNotSchedule`, `nodeTaintsPolicy: Honor` — без
`Honor` третий под в rollout висел `Pending`: `nuc3` под taint считался доменом
с 0 подами); два пода оператора на `nuc1`/`nuc2`, Lease
`4ca2c877.hyperspike.io`; удаление пода-лидера → перехват за ≤5 с
(`LeaderElectionReleaseOnCancel`), новый лидер продолжил failover Valkey.

HA-пример `k8s/valkey/examples/valkey-ha.yaml` в `dev-demo`: поды `valkey-0`
(`primary`, `nuc2`) и `valkey-1` (`replica`, `nuc1`), PVC
`valkey-data-valkey-0/-1` `Bound` 1Gi `topolvm-thin-retain`, метки
`hyperspike.io/role=primary|replica`, `Service valkey:6379` селектит primary,
`valkey-replicas:6379` — реплики, CNP: `6379`/`16379` свой namespace и оператор,
`9121` — только `monitoring`; из `keycloak` `nc -z valkey.dev-demo.svc 6379` →
`foreign_rc=1`. Плановый failover (`delete pod` primary): переключение за 9 с,
`WAIT 1 5000`-подтверждённое значение сохранено, `valkey_failovers_total{reason="stopping_primary"}=1`,
вернувшийся под — `replica`. Аварийный failover (имитация потери primary:
`kubectl cordon nuc1` + `kubectl delete pod valkey-1 --grace-period=0 --force`):
событие `Failover` «Promoting valkey-0: the primary valkey-1 was missing for
12s; valkey-0 has the most data», `valkey_failovers_total{reason="lost_primary"}=1`,
после `uncordon` вернувшийся `valkey-1` стартовал репликой (`master_link_status:up`),
данные целы. Пересоздание CR (`delete valkey` + `apply`): UID PVC
`valkey-data-valkey-0` сохранён, данные (`persist:probe`) читаются; повторный
`kubectl apply` UID подов не меняет. Метрики: `up{namespace="dev-demo"}==1` по
`valkey-0`/`valkey-1` (экспортёры `9121`), `valkey_cluster_ready=1`. Демо
удалено: PVC/PV удалены, LV на нодах вычищены TopoLVM (`lvs` — `no-pvc-lv`).

`dev-raspisatr` пересоздан 24.12.2026: `kubectl delete valkey` + `apply
-f k8s/raspisatr/valkey.yaml`; PVC `valkey-data-valkey-0` (UID `1450574a…`)
сохранён, данные (`migration:probe`) целы; `valkey-0` `primary` (`nuc1`),
`valkey-1` `replica` (`nuc2`), поды `api`/`dialog-service` `Ready`; failover
удалением пода primary — 9 с, данные целы; повторный `apply` UID не меняет;
`up` по обоим подам, `valkey_cluster_ready{namespace="dev-raspisatr",name="valkey"}=1`.
Откат проверен: `delete valkey` + standalone-манифест из `main` (`replicas: 0`)
→ `PING`/`PONG`, данные целы, затем `valkey-data-valkey-1` (PVC/PV/LV) удалён и
возвращён HA-манифест → `Ready=true`, поды `primary`/`replica` на `nuc1`/`nuc2`,
данные целы.

Замечания по ходу: `replicas` у `standalone` неизменяем `0 ↔ >0` (CEL «a
standalone Valkey cannot go between 0 replicas and some after creation») —
перевод только пересозданием CR с `Retain` PVC; аварийный promote ждёт, пока
реплика не потеряет «живой линк» к primary (в тесте — ~12 с, потому что под
исчез сразу); `kill -STOP 1` внутри контейнера не имитирует потерю сервера
(PID 1 в PID-namespace игнорирует `SIGSTOP`).

### 2026-12-25 — Аппаратный мониторинг нод NUC8 (`monitor-nuc-hardware-metrics`)

Пин новой фичи (таблица «Пины» выше) сверен 25.12.2026:

- образ `prometheuscommunity/smartctl-exporter:v0.15.0`
  (`sha256:4b2b5c9912c95899ad4720b3ada368e7b0d46f4c2fd6dc7d174922c325ef9855`
  linux/amd64, `crane digest --platform linux/amd64` 25.12.2026); копия в
  `192.168.88.210:5000/prometheuscommunity/smartctl-exporter:v0.15.0` через
  `crane copy --insecure` (дайджест сохранён);
- `prom/node-exporter v1.13.1-distroless` — уже в кластере (DaemonSet чарта
  `kube-prometheus-stack` 96.8.1), изменений нет; temperatures CPU
  (`node_hwmon_temp_celsius{chip="platform_coretemp_0"}`), термозоны
  (`node_thermal_zone_temp{type="x86_pkg_temp"}`) и частоты
  (`node_cpu_scaling_frequency_hertz`) он уже отдаёт.

Применено и проверено на живом кластере 25.12.2026: DaemonSet
`smartctl-exporter` ×3 (`nuc1`/`nuc2`/`nuc3`, по `1/1 Running`), Service +
ServiceMonitor `smartctl-exporter` (метка `release=monitoring`, порт `9633`);
`PrometheusRule` `hw-monitoring.rules` → `VMRule` `operational`, все 12 правил
`health: ok`. Метки S.M.A.R.T. в VictoriaMetrics: `smartctl_device_temperature`
(`sda` nuc1 52°C / nuc2 30°C, `nvme0` nuc3 30°C, `temperature_type="current"`),
`smartctl_device_smart_status=1` (PASSED) на всех трёх дисках,
`smartctl_device_available_spare=100` / `percentage_used=2` (nvme0),
`up{job="smartctl-exporter"}=1` ×3.

Ограничения, зафиксированные по ходу (см. `k8s/hw-monitoring/README.md`):
- fan RPM на NUC8 отсутствует (`node_hwmon_fan1_rpm` = 0 серий — нет драйвера
  вентилятора); правило `NucFanStopped` молчит, индикатор отказа охлаждения —
  рост температуры CPU;
- `smartctl-exporter` в образе задан `USER nobody`, а `/dev/sda` и `/dev/nvme0`
  — `root:disk 660`: без `runAsUser: 0` в `securityContext` smartctl получает
  `Permission denied` (исправлено в манифесте);
- `nuc3` имеет taint `dedicated=blocked:NoSchedule` — для调度нения DaemonSet
  добавлена толерация `operator: Exists` (как у `monitoring-prometheus-node-exporter`);
- `smartctl_device_temperature` имеет label `temperature_type` (`current`,
  `critical_limit_max`, `op_limit_max`) — в алертах фильтруется
  `temperature_type="current"`; `smartctl_device_smart_status` =
  `smart_status.passed` (1 = PASSED/OK, 0 = FAILED) — правило
  `SmartStatusFailed` срабатывает на `== 0`.

### 2026-12-25 — CPU-лимит `smartctl-exporter` (`fix-smartctl-exporter-throttling`)

Пины не менялись: `prometheuscommunity/smartctl-exporter:v0.15.0` (см. запись
выше) — правка только поля `resources.limits.cpu` DaemonSet'а в
`k8s/hw-monitoring/smartctl-exporter.yaml` (`200m → 1000m`, `requests.cpu`
остаётся `50m`).

Замер до/после (25.12.2026, VMSelect `svc/vmselect-metrics:8481`, PromQL
`100 * sum(rate(container_cpu_cfs_throttled_periods_total{namespace="monitoring",container="smartctl-exporter"}[5m])) by (pod) / sum(rate(container_cpu_cfs_periods_total{namespace="monitoring",container="smartctl-exporter"}[5m])) by (pod)`):

| Под (нода) | до (`limits.cpu: 200m`) | после (`limits.cpu: 1000m`) |
| --- | --- | --- |
| `smartctl-exporter-l52ls` (`nuc1`) | 61.02% | `smartctl-exporter-6mb45` — 0% |
| `smartctl-exporter-zh7nr` (`nuc2`) | 64.29% | `smartctl-exporter-ssbv8` — 0% |
| `smartctl-exporter-74zd6` (`nuc3`) | 73.81% | `smartctl-exporter-pv4wv` — 0% |

Применено 25.12.2026 19:30 UTC (`kubectl apply -f
k8s/hw-monitoring/smartctl-exporter.yaml`, перекат DaemonSet
`maxUnavailable: 1`); замер 19:42 UTC: throttling 0% по всем трём подам,
`ALERTS{alertname="CPUThrottlingHigh",namespace="monitoring",container="smartctl-exporter",alertstate="firing"}`
пуст (алерты погасли, в Alertmanager остались только `Watchdog` и
`InfoInhibitor`), `up{job="smartctl-exporter"}=1` ×3,
`smartctl_device_temperature{temperature_type="current"}` и
`smartctl_device_smart_status=1` по-прежнему отдаются для `sda` (`nuc1`,
`nuc2`) и `nvme0` (`nuc3`). Среднее потребление CPU 3–6m, память 15–29Mi.

### 2026-12-26 — Снятие sidecar-прокси в `dev-raspisatr` (`remove-raspisatr-sidecar-proxy`)

**Пины:** образы `raspisatr/*` — тег `v0.9.0-26-g20ee5dd` (registry
`192.168.88.210:5000`, = HEAD `raspisatr` `20ee5dd`, включает change
`86-cluster-runtime` / коммит `9de7511`: проверка «только с петли» снята,
`X-Real-IP` принимается с любого адреса, `/livez` у всех бинарей,
`/healthz` у `dialog-service`); `library/nginx-unprivileged:1.29-alpine`
(`sha256:805970…`) остался только для sidecar'а `webui`.

**Что сделано** (вариант A design D-4 — выбор оператора 26.12.2026):

- `k8s/raspisatr/api.yaml`: контейнер `proxy`/том `proxy-conf`/порт `18085`
  удалены, `TRANSPORT_ADDR: ":8085"` (pod-IP), `containerPort: 8085`,
  Service `internal` `8085 → 8085`, пробы `httpGet /healthz:8080` (readiness)
  и `/livez:8080` (liveness), `timeoutSeconds: 12`;
- `k8s/raspisatr/dialog-service.yaml`: без `proxy`, `DIALOG_HTTP_ADDR:
  ":8086"`, пробы `httpGet /healthz:8086` / `/livez:8086` вместо
  `tcpSocket` на прокси, Service `8086 → 8086`;
- `k8s/raspisatr/ops.yaml`: liveness `/livez:8090`, readiness
  `/healthz:8090`, `timeoutSeconds: 12`;
- `k8s/raspisatr/configmaps.yaml`: из `raspisatr-proxy` остался только
  `webui.conf`; `webui` со своим sidecar (`18091 → 8091`) не тронут — без
  него теряется `X-Real-IP` (Gateway ставит только `X-Forwarded-For`, а
  `CiliumGatewayClassConfig` заголовки менять не умеет); снятие — после
  app-change в `raspisatr`;
- новый `k8s/raspisatr/network-policy.yaml`: 4 `CiliumNetworkPolicy`
  (источники — `raspisatr/docs/services.md`): `api:8085` — только
  периферия namespace (`webui`, `ops`, `dialog-service`, `bot-telegram`,
  `bot-max`, `billing-driver-yookassa`), `dialog-service:8086` — только
  `api`, `api:8080` — Gateway (`reserved:ingress`) + скрейп `monitoring` +
  пробы `host`, `webui:18091`/`8091` — Gateway + пробы `host`, `ops:8090`
  — только пробы `host`.

**Проверено** (26.12.2026, живой кластер): `kubectl apply -f
k8s/raspisatr/network-policy.yaml` → 4 политики `VALID=True`; `kubectl apply
-f /tmp/raspisatr.yaml` (рендер `kubectl kustomize k8s/raspisatr`) —
`api`/`dialog-service`/`ops` перекатились (`maxUnavailable: 1`), поды
`1/1`, по одному контейнеру (`api=api`, `dialog-service=dialog-service`,
`webui=webui,proxy`); `kubectl -n dev-raspisatr get cm raspisatr-proxy
-o jsonpath='{.data}'` → только `webui.conf`; Service'ы
`api=8080->8080,8085->8085`, `dialog-service=8086->8086`; пробы
`/healthz`/`/livez` на портах юнитов (логи `api`/`ops`/`webui` — `200`);
периметр (временные busybox-поды с метками периферии): webui→`api:8085`
`200 {"status":"ok"}`, webui→`dialog:8086` и `api:8080` — timeout; api→
`dialog:8086` — `200`; `monitoring`→`api:8085`/`dialog:8086` — timeout;
скрейп `api:8080/metrics` из `monitoring` — `200`, `up{namespace="dev-raspisatr",service="api"}`
= `1` для обоих подов; публичный вход `https://raspisatr.homelab.rupreht.ru/app/login`
— `200`, POST логина — `200`; повторный `kubectl apply -f /tmp/raspisatr.yaml`
— `unchanged` (кроме hook-Job'ов `raspisatr-migrate`/`-crm`, пересозданных
под новый тег: `kubectl delete job` + apply, оба `Complete`).

### 2026-12-27 — Статика raspisatr отдаётся самим webui (`raspisatr-webui-own-static-headers`)

**Пины:** образы `raspisatr/*` — тег `v0.9.0-26-g20ee5dd` →
`v0.9.0-29-g9ae3535` (registry `192.168.88.210:5000`, = ветка `raspisatr`
`feat/webui-static-delivery`, коммиты `bd1803a` и `9ae3535`, change
`webui-static-delivery`: статика без Bulma — `auth.css` 3 593 B
инлайном в `<head>`, `internal/webui/static.go` отдаёт gzip/ETag/
`Cache-Control`; `git describe` → `v0.9.0-29-g9ae3535`, `make images-push`
27.12.2026, теги сверены `tags/list`). `library/nginx-unprivileged:1.29-alpine`
(`sha256:805970…`) без изменений.

**Что сделано:**

- `k8s/raspisatr/kustomization.yaml`: `newTag` у девяти образов
  `raspisatr/*` → `v0.9.0-29-g9ae3535`;
- `k8s/raspisatr/configmaps.yaml` (`raspisatr-proxy`/`webui.conf`): удалён
  `location /static/` с `add_header Cache-Control "public, max-age=3600"`
  (webui отдаёт `Cache-Control`/`ETag` сам; два заголовка конфликтовали);
  `gzip` на уровне `server` остался — жмёт `text/html` документов
  (`/app/login` 5 017 B → 1 927 B gzip).

**Проверено** (27.12.2026, живой кластер): `kubectl apply -f
/tmp/raspisatr-v2.yaml` (рендер `kubectl kustomize k8s/raspisatr`) —
`webui`/`api`/`dialog-service`/`ops` перекатились на новый тег (поды
`1/1`, `api` — 2 реплики `nuc1`/`nuc2`, `dialog-service` — 2, `webui`
`webui,proxy`), hook-Job'ы `raspisatr-migrate`/`raspisatr-migrate-crm`
пересозданы — оба `Complete 1/1`;
`/static/ui.css?v=v0.9.0-29-g9ae3535` → `cache-control: public,
max-age=31536000, immutable`, `content-encoding: gzip`, `vary:
Accept-Encoding`, `etag: "126c1b37d561ee30"`, `size=13213` (несжатый
60 814); без `?v=` → ровно один `cache-control: public, max-age=3600`;
`If-None-Match` → `304`; `Accept-Encoding:` (identity) → без
`content-encoding`, `size=60814`; `/static/logo-100.webp` →
`image/webp` без `content-encoding`; `/static/bulma.min.css`,
`/static/app.css`, `/static/LICENSE.bulma` → `404`; `/app/login` → `200`,
`content-encoding: gzip`, в документе один `<style>` и ноль
`rel="stylesheet"`, `POST /app/login` (неверные креды) → `200`;
`/app/register` и `/app/forgot` → `200`; `wget` из контейнера `proxy`
на `http://127.0.0.1:18091/healthz` → `200 {"status":"ok"}`; `get cnp`
— 5 политик `VALID=True`; `kubectl diff -f /tmp/raspisatr-v2.yaml` пуст
(повторный `kubectl apply` генерацию Deployment'ов не меняет), логи
`api`/`webui` без ошибок.

### 2026-12-27 — Запас CPU мониторингу при штатных интервалах 30s (`fix-monitoring-load-and-cpu-limits`)

**Пины:** без изменений (VictoriaMetrics v1.158.0, kube-prometheus-stack
96.8.1, busybox 1.38.0 — см. выше).

**Что сделано:**

- `k8s/monitoring/victoriametrics.yaml`: `vmselect` CPU `requests 100m → 200m`,
  `limits 500m → 2000m` (2 CPU → `GOMAXPROCS=2`, дефолтный
  `-search.maxConcurrentRequests=4`); `VMAlert ruler` CPU `requests 50m → 100m`,
  `limits 500m → 1000m`; интервалы оставлены штатными: `scrapeInterval: 30s`,
  `evaluationInterval: 30s`, `dedup.minScrapeInterval: 30s` у
  `vmstorage`/`vmselect`;
- `k8s/monitoring/kube-prometheus-stack-values.yaml`: sidecar
  `textfile-collector` `limits.cpu: 100m → 1000m` (`requests 10m` без
  изменений); Grafana `defaultDatasourceScrapeInterval: 30s` без изменений.

**Проверено** (27.12.2026, живой кластер): в 22:52 UTC сначала применили
экспериментальные интервалы 60s и CPU-лимиты; по решению оператора в
23:16 UTC интервалы возвращены на 30s (`kubectl apply -f
k8s/monitoring/node-textfile-collector.yaml`, `kubectl apply -f
k8s/monitoring/victoriametrics.yaml`, `helm upgrade --install monitoring
prometheus-community/kube-prometheus-stack --version 96.8.1 -n monitoring -f
k8s/monitoring/kube-prometheus-stack-values.yaml` → revision `31`
`deployed`, `kubectl -n monitoring rollout restart
daemonset/monitoring-prometheus-node-exporter` для подхвата `INTERVAL=30`).
CPU-лимиты сохранены: поды `vmselect-metrics-{0,1}` → `200m/2`,
`vmalert-ruler-*` → `100m/1`, `monitoring-prometheus-node-exporter-*`
(`textfile-collector`) → `limits.cpu: 1`, все `Running`. Интервалы:
`vmagent scraper` `scrapeInterval` → `30s`, `vmalert ruler`
`evaluationInterval` → `30s` (логи групп `interval=30s`),
`dedup.minScrapeInterval` → `30s 30s`, Grafana datasource ConfigMap
`monitoring-kube-prometheus-grafana-datasource` → `timeInterval: 30s`,
`vmagent` (secret `vmagent-scraper`) `global.scrape_interval: 30s`,
`node-exporter-textfile-scripts` `INTERVAL="${INTERVAL:-30}"`. Метрики
`vmselect`: `process_cpu_cores_available=2`,
`vm_concurrent_select_capacity=4` (было 1 и 2); в логах
`vmalert`/`vmselect` за 15 минут после переката ошибок
`429`/`maxConcurrentRequests` нет (slow query за 10 минут — 0). Throttling
`textfile-collector` (5m): `9.1%` на `nuc1` (стартовый всплеск), `0%` на
остальных подах (все < 25%); `ALERTS{alertname="CPUThrottlingHigh",
namespace="monitoring",container="textfile-collector",alertstate="firing"}`
пуст, старые info-алерты по удалённым подам погасли. Повторный
`helm upgrade` поды не перекатил (`kubectl diff` пуст);
`openspec validate fix-monitoring-load-and-cpu-limits --strict` →
`Change ... is valid`.

### 2026-12-29 — Grafana под Grafana Operator (`grafana-operator`)

**Пины:** новый — Grafana Operator **5.26.0** (чарт `grafana/grafana-operator`
5.26.0 / app v5.26.0, `helm search repo grafana/grafana-operator --versions` —
верхняя строка; релиз 16.11.2026 «improved compatibility with Grafana 13+»);
образ `ghcr.io/grafana/grafana-operator:v5.26.0` manifest list
`sha256:f7051c56e3e0d3581455c2755d3493d0c308e555e1b8604ce77bf6db7ed6c5df`
(GHCR registry API, 29.12.2026) — `images/common/images.list`, `crane pull
--platform linux/amd64` + `ctr -n k8s.io images import` на `nuc1`/`nuc2`/`nuc3`
с алиасами дайджеста. Чарт — `images/onprem/build.sh`
(`CHART_GRAFANA_OPERATOR`), `images/cloud/scripts/05-assets.sh`. Grafana без
изменений: `docker.io/grafana/grafana:13.4.0-distroless` по прежнему дайджесту
`sha256:c8375d4b…`; `kube-prometheus-stack` 96.8.1 без изменений
(`grafana.enabled: false` + `grafana.operator.*` — есть в values чарта).

**Что сделано:**

- `k8s/monitoring/grafana-operator-values.yaml`: оператор в `monitoring`,
  `namespaceScope: false`, `watchNamespaces: "monitoring,dev-raspisatr"`
  (в `dev-raspisatr` — `GrafanaDashboard` CR дашбордов raspisatr с
  `allowCrossNamespaceImport: true`, манифесты живут в репозитории raspisatr
  `deploy/k8s`), CRD из `crds/` (immutable), ServiceMonitor `release:
  monitoring`, requests 50m/96Mi, limits 200m/256Mi;
- `k8s/monitoring/grafana.yaml`: `Grafana` CR `monitoring/grafana` — образ по
  дайджесту, `config` (`server.root_url`, `auth.generic_oauth` — перенос 1:1
  OIDC Keycloak: клиент `grafana`, `role_attribute_strict`, `tls_client_ca`
  `ISRG Root X1`, `signout_redirect_url`), PVC 1Gi `topolvm-thin-retain`,
  том `grafana-data` переопределён на PVC `grafana-pvc` (дефолт оператора —
  `emptyDir`; strategic merge `$retainKeys` убирает `emptyDir`), `securityContext`
  472:472 (`disableDefaultSecurityContext: All` — дефолт оператора 10001 не
  подходит distroless-образу и PVC), `nodeSelector` `nuc2`, `envFrom` Secret
  `grafana-oauth`, CA в `/etc/grafana/certs`, requests 100m/256Mi;
- `k8s/monitoring/kube-prometheus-stack-values.yaml`: `grafana.enabled: false`,
  `forceDeployDashboards`/`forceDeployDatasources: true`,
  `grafana.operator.{dashboardsConfigMapRefEnabled,datasourcesEnabled}: true`,
  `matchLabels: {dashboards: grafana}`, `folder: General`,
  `sidecar.datasources.alertmanager.enabled: false` (плагина alertmanager в
  Grafana 13 нет); блоки `admin/envFromSecret/extraConfigmapMounts/grafana.ini/
  persistence/nodeSelector/resources/ingress` убраны (переехали в `Grafana` CR);
- `k8s/monitoring/grafana-dashboards/{hubble,custom}.yaml`: 4 `GrafanaDashboard`
  CR Hubble (`configMapRef` на ConfigMap'ы чарта Cilium) и 3 кастомных CR с
  инлайн JSON (`nuc8-bgp`, `nuc8-network-health`, `nuc8-hardware-health`);
- удалены `k8s/monitoring/import-dashboard.sh`, `k8s/hw-monitoring/
  import-dashboard.sh`, `k8s/monitoring/{bgp,network}-dashboard.json`,
  `k8s/hw-monitoring/hw-dashboard.json` (импорт через HTTP API под
  admin-паролем больше не используется);
- маршруты: `k8s/monitoring/monitoring-gateway.yaml` (HTTPRoute `grafana`) и
  `k8s/monitoring/grafana-external-route.yaml` → `grafana-service:3000`
  (было `grafana:80`); DNS/LB-IP/TLS не менялись;
- `apps/grafana/application.yaml` — Argo CD Application `grafana`
  (`k8s/monitoring`, include `grafana.yaml,grafana-dashboards/*.yaml`,
  синхронизация ручная).

**Проверено** (29.12.2026, живой кластер): `helm upgrade --install
grafana-operator … 5.26.0` → revision 1 `deployed`, под
`grafana-operator-…` `1/1 Running`, образ с дайджестом, 14 CRD
`grafana.integreatly.org/v1beta1`; Secret `grafana-admin-credentials` создан из
`grafana-admin` (хеши пароля совпадают); `kubectl apply -f
k8s/monitoring/grafana.yaml` → PVC `grafana-pvc` `1Gi topolvm-thin-retain
Bound`, Deployment `grafana-deployment` `1/1` на `nuc2` (том `grafana-data` →
`grafana-pvc`, без `emptyDir`), Service `grafana-service:3000`, ConfigMap
`grafana-ini` с `[auth.generic_oauth]` (`enabled = true`, `client_id =
grafana`, `role_attribute_strict = true`, `tls_client_ca =
/etc/grafana/certs/letsencrypt-root-x1.crt`), `Grafana` CR
`GrafanaReady=True`, `status.version 13.4.0` (первый reconcile упал на
`connection refused` до готовности пода, следующий — успешен); break-glass
вход `admin:<пароль>` через port-forward `svc/grafana-service 3000` → `/api/user`
`200`, `login=admin`, `isGrafanaAdmin=true`. `helm upgrade monitoring` (revision
33) → StatefulSet `grafana` и Service `grafana` удалены, 3 `GrafanaDatasource`
(`loki`, `prometheus`, `tempo`; `alertmanager` отсутствует) и 28
`GrafanaDashboard` созданы; health datasource'ов `prometheus`/`loki`/`tempo` —
`{"status":"OK"}`; после `kubectl apply -f k8s/monitoring/grafana-dashboards/`
— 35 CR дашбордов, все `DashboardSynchronized=True`, в Grafana 35 дашбордов
(4 Hubble, `nuc8-bgp`, `nuc8-network-health`, `nuc8-hardware-health`).
Маршруты: `grafana.homelab.lan/login` → `200` (сертификат `homelab-ca`),
`/login/generic_oauth` → `302` на Keycloak с `client_id=grafana` и
`redirect_uri=https://grafana.homelab.rupreht.ru/login/generic_oauth`,
публичный `grafana.homelab.rupreht.ru/login` → `200`, `/api/user` без сессии →
`401`, `/admin/users` из LAN → `302` (политика `keycloak-admin-private-only`
не менялась), `/explore?orgId=1` → `302` (не 404). VMAlert: 48 групп, 314
правил, все `health=ok`; `vmrule` 40 `operational`; ServiceMonitor
`grafana-operator` (`release: monitoring`) → `VMServiceScrape`. Старый PVC
`storage-grafana-0` остаётся `Bound` (точка отката). Дашборды `dev-raspisatr`
(`raspisatr-overview`, `raspisatr-webui`) до их перевода на `GrafanaDashboard`
CR в репозитории raspisatr в Grafana отсутствуют (sidecar'а больше нет);
`openspec validate grafana-operator --strict` → `Change ... is valid`.

### 2026-12-29 — Удаление Telegram-доставки алертов (`remove-alertmanager-telegram`)

**Пины:** новых нет; из реестра убран пин Cloudflare Worker `tg-relay`
(`wrangler@4.176.0`, `compatibility_date = "2026-12-18"`, Durable Object
`Heartbeat`) — вместе с каталогом `k8s/monitoring/alert-delivery/` и
custom domain `tg-relay.rupreht.ru`. Чарт `kube-prometheus-stack` 96.8.1 и
образы наблюдаемости не менялись; исторические записи журнала (`2026-12-19`,
`2026-12-21`) остаются как история решений.

**Что сделано:**

- удалён каталог `k8s/monitoring/alert-delivery/` целиком (`tg-relay/worker.js`,
  `worker.test.mjs`, `wrangler.toml`, `README.md`);
- `k8s/monitoring/kube-prometheus-stack-values.yaml`: из `alertmanager.config`
  убраны `telegram_configs`, receiver `heartbeat` (webhook `/heartbeat`,
  Bearer `relay-token`), маршрут `Watchdog` → `heartbeat` и
  `templateFiles.telegram.tmpl`; из `alertmanagerSpec` убран `secrets`
  (`alertmanager-telegram`); конфиг приведён к дефолту чарта 96.8.1 —
  `receiver: "null"`, `Watchdog` → `null`, `receivers: - name: "null"` без
  интеграций, `inhibit_rules`, `group_by`, интервалы и `templates` штатные;
- спеки: из `observability/centralized-telemetry` и
  `observability/alerting-resilience` удалены требования Telegram-доставки,
  маршрутизации в Telegram, секретов канала, пинов релея, внешнего
  dead-man switch и защиты heartbeat-эндпоинта; требования к живучести
  оценки правил/реплик Alertmanager и маршрутизации переформулированы без
  Telegram (receiver-заглушка `null`, алерты видны в UI/API); `## Purpose`
  канона `observability/{node-health-alerts,network-health-alerts,bgp-monitoring}`
  и дельты незаархивированных changes (`alertmanager-lan-gateway`,
  `fix-valkey-exporter-throttling-and-alert-pod`, `monitor-nuc-hardware-metrics`)
  очищены от Telegram;
- `k8s/monitoring/README.md` (файлы, схема, предварительные требования,
  установка, проверка, полезные параметры, диагностика, удаление),
  `docs/plan.md` и комментарии шапок правил
  (`k8s/monitoring/*-alerts.yaml`, `k8s/hw-monitoring/hw-alerts.yaml`) —
  упоминания Telegram-доставки убраны.

**Проверено 29.12.2026:**

- `helm template monitoring images/onprem/assets/offline/charts/kube-prometheus-stack-96.8.1.tgz
  -n monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml` —
  `telegram|tg-relay|heartbeat` не встречаются, сгенерированный
  `alertmanager.yaml` содержит `receiver: "null"`, `receivers: - name: "null"`,
  маршрут `Watchdog` → `null`; в CR `Alertmanager` поле `spec.secrets` пусто;
- `helm -n monitoring upgrade --install monitoring … --version 96.8.1 -f
  k8s/monitoring/kube-prometheus-stack-values.yaml` → ревизия **35**,
  `deployed`; `kubectl -n monitoring rollout status
  sts/alertmanager-monitoring-kube-prometheus-alertmanager` → `partitioned roll
  out complete: 2 new pods have been updated`, оба пода `2/2 Running`
  (`nuc1`/`nuc2`); в секрете `...-alertmanager` только ключ
  `alertmanager.yaml` (ключа `telegram.tmpl` нет), в `...-generated` —
  `receiver: "null"`;
- `kubectl -n monitoring delete secret alertmanager-telegram` → `deleted`;
  `kubectl -n monitoring get secret alertmanager-telegram` → `NotFound`;
  `curl -sk https://alertmanager.homelab.lan/api/v2/status` → `200`,
  `/api/v2/alerts` → 8 активных алертов;
- Cloudflare: `npx wrangler@4.176.0 delete tg-relay --force` →
  `Successfully deleted tg-relay`; `GET /accounts/{id}/workers/scripts` и
  `GET /accounts/{id}/workers/domains` пусты; `dig @1.1.1.1
  tg-relay.rupreht.ru A` → записей нет (SOA зоны `rupreht.ru`);
- `rg -n 'alertmanager-telegram|tg-relay|telegram\.tmpl|telegram_configs|alert-delivery'
  k8s/ docs/plan.md openspec/specs/ openspec/changes --glob
  '!openspec/changes/archive/**'` — совпадения только в этом change'е
  (`remove-alertmanager-telegram`) и исторических записях `docs/versions.md`;
- `openspec validate remove-alertmanager-telegram --strict` →
  `Change 'remove-alertmanager-telegram' is valid`; `openspec validate --all
  --strict` → `0 failed`.

### 2026-12-29 — Доставка алертов Alertmanager в Telegram через под-выход tg-egress (`alertmanager-telegram-tg-egress`)

Доставка алертов в Telegram возвращена после удаления Cloudflare-релея
(`remove-alertmanager-telegram`), но уже через под-выход `tg-egress`
(namespace `tg-egress`, репозиторий raspisatr; change `92-tg-egress`,
`93-tg-egress-namespace`). Новых пинов версий нет: чарт
`kube-prometheus-stack` 96.8.1, Alertmanager v0.35.1-distroless, образы
`tg-egress`/`tg-egress-refresh` — прежние.

- `k8s/monitoring/kube-prometheus-stack-values.yaml`:
  `alertmanager.templateFiles.telegram.tmpl` (`telegram.bounded.message`),
  receiver `alerts` с `telegram_configs`: `api_url: https://api.telegram.org`,
  `http_config: {enable_http2: false, proxy_url:
  http://tg-egress.tg-egress.svc.cluster.local:1080}`,
  `bot_token_file`/`chat_id_file` — ключи `bot-token`/`chat-id` Secret'а
  `alertmanager-telegram`; маршрут по умолчанию → `alerts`, `Watchdog` →
  `null`; `alertmanagerSpec.secrets: [alertmanager-telegram]`;
- Secret `monitoring/alertmanager-telegram` (`bot-token`, `chat-id`) создан
  вручную вне git (ADR-0018);
- `helm -n monitoring upgrade --install monitoring
  images/onprem/assets/offline/charts/kube-prometheus-stack-96.8.1.tgz
  --version 96.8.1 --namespace monitoring -f
  k8s/monitoring/kube-prometheus-stack-values.yaml` → ревизия **36**,
  `deployed`; `kubectl -n monitoring rollout status
  sts/alertmanager-monitoring-kube-prometheus-alertmanager` → `partitioned roll
  out complete: 2 new pods have been updated`, поды `2/2 Running`
  (`nuc1`/`nuc2`);
- сгенерированный конфиг `...-generated`: `receiver: alerts`, `telegram_configs`
  с `api_url: https://api.telegram.org` и `proxy_url:
  http://tg-egress.tg-egress.svc.cluster.local:1080`, маршрут `Watchdog` →
  `null`, `spec.secrets: [alertmanager-telegram]`;
- тестовое правило `ObservabilitySmokeTestAlert` (`expr: vector(1)`):
  алерт дошёл до Alertmanager, метрики на pod-0 —
  `alertmanager_notifications_total{integration="telegram"} 1`,
  `alertmanager_notification_latency_seconds_count{integration="telegram"} 1`
  (0.42 с), `alertmanager_notification_requests_failed_total{integration="telegram"} 0`,
  все `alertmanager_notifications_failed_total{integration="telegram",reason=...} 0`,
  `net_conntrack_dialer_conn_established_total{dialer_name="telegram"} 1`;
  правило после проверки удалено;
- `kubectl -n tg-egress get pods,endpoints` — под `tg-egress` `1/1 Running`,
  `10.42.1.180:1080`; прокси из `tg-egress` отдаёт `302` на
  `https://api.telegram.org/` (проверено port-forward);
- `openspec validate --all --strict` → `0 failed`.

### 2027-01-01 — Бэкапы кластера keycloak-db в MinIO (`keycloak-db-backup-s3`)

**Пины:** MinIO **RELEASE.2026-08-04T00-00-00Z** — community fork
`docker.io/pgsty/minio` (официальные образы MinIO недоступны: `quay.io/minio/minio`
→ `401`, `docker.io/minio/minio` → `not found`), manifest list
`sha256:b6bfe7239bfc83fb90d31612d9704d86039dd714f7904b3f1ad68f211e602372`
(linux/amd64 — `sha256:2b36182f3479c58b5cba920f20479738ee85ce218de0596a244f9a1368268db9`);
образ добавлен в `images/common/images.list` и `docs/versions.md` (таблица
«Пины»), копия в приватном registry
`192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z` и tar в
`/opt/offline/images/minio-RELEASE.2026-08-04T00-00-00Z.tar` на `nuc1`/`nuc2`/`nuc3`.
MinIO Client на рабочей машине (в кластер не ставится) — официальный релиз
`mc` **RELEASE.2025-08-13T08-35-41Z** (`mc.darwin-arm64`, sha256
`a877fd0c183409da9f20f9d6e1811987298bbbca1aa03428eebdffba79fb9445`).

**Факт CRD:** в CNPG 1.31.0 `spec.backup` содержит только `barmanObjectStore`,
`retentionPolicy`, `target`, `volumeSnapshot` — поля `spec.backup.schedule`
нет (`kubectl apply --dry-run=server` → `unknown field "spec.backup.schedule"`).
Расписание вынесено в `ScheduledBackup keycloak-db-daily`
(`postgresql.cnpg.io/v1`, `schedule: "0 0 0 * * *"` — 6-польный robfig cron
с секундами, ежедневно 00:00, `method: barmanObjectStore`,
`backupOwnerReference: cluster`). Оператор CNPG 1.31.0 возвращает warning:
нативная поддержка `barmanObjectStore` deprecated и удаляется в CNPG 1.32.0
(миграция на `plugin-barman-cloud` — отдельный change).

```bash
crane digest docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z
# sha256:b6bfe7239bfc83fb90d31612d9704d86039dd714f7904b3f1ad68f211e602372
crane copy --insecure docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z \
  192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z
crane digest --insecure 192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z
# sha256:b6bfe7239bfc83fb90d31612d9704d86039dd714f7904b3f1ad68f211e602372
crane pull --platform linux/amd64 docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z \
  /tmp/minio-RELEASE.2026-08-04T00-00-00Z.tar   # 54 526 464 Б
for ip in 11 12 13; do ssh 192.168.88.$ip 'ls -l /opt/offline/images/minio-RELEASE.2026-08-04T00-00-00Z.tar && sudo -n ctr -n k8s.io images ls -q | grep minio'; done
# docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z на всех трёх нодах
kubectl apply -f k8s/backup/minio.yaml          # повторно: все объекты unchanged
kubectl -n backup get pods -o wide              # minio-9859bcd68-nw6s8 1/1 Running на nuc2
kubectl -n backup get svc minio -o jsonpath='{.status.loadBalancer.ingress[0].ip}'
# 192.168.88.215
curl -s -o /dev/null -w '%{http_code}\n' http://192.168.88.215:9000/minio/health/live  # 200
mc --config-dir /tmp/mc-minio mb --ignore-existing local/keycloak-db  # Bucket created successfully
kubectl apply --dry-run=server -f k8s/keycloak/db-cluster.yaml
# cluster.postgresql.cnpg.io/keycloak-db configured; scheduledbackup.postgresql.cnpg.io/keycloak-db-daily created
kubectl apply -f k8s/keycloak/db-cluster.yaml
kubectl -n keycloak get backups
# keycloak-db-test-1 completed; keycloak-db-test-2 completed; keycloak-db-test-bad failed (exit status 1)
kubectl -n keycloak get cluster keycloak-db -o jsonpath='{range .status.conditions[*]}{.type}={.status}{"\n"}{end}'
# Ready=True, ContinuousArchiving=True, LastBackupSucceeded=True
kubectl -n keycloak exec keycloak-db-2 -c postgres -- psql -U postgres -d keycloak -tAc "SELECT pg_switch_wal();"
# 11/F0000880
mc --config-dir /tmp/mc-minio ls --recursive local/keycloak-db
# keycloak-db/base/20270101T015332/backup.info (1.4KiB), data.tar (40MiB),
# keycloak-db/wals/0000000900000011/0000000900000011000000F0 (16MiB)
```

**Проверено 01.01.2027 (живой кластер):** MinIO развёрнут (`minio-9859bcd68-nw6s8`
`1/1 Running` на `nuc2`, PVC `minio-data` 10Gi `topolvm-thin` `Bound`,
LB-IP `192.168.88.215`, health `200`); секреты `backup/minio-root`
(`MINIO_ROOT_USER`/`MINIO_ROOT_PASSWORD`) и `keycloak/keycloak-db-backup`
(`ACCESS_KEY`/`SECRET_KEY`) созданы, значения — только в shell-переменных и
кластере (git grep по сгенерированным значениям пуст); бакет `keycloak-db`
есть. `Cluster keycloak-db` применён с `spec.backup` и `ScheduledBackup
keycloak-db-daily` (`status.lastCheckTime: 2027-01-01T01:53:09Z`); поды
`keycloak-db-1`/`keycloak-db-2` не перезапускались (`restarts=0`, `startTime`
`2026-12-26T19:41:35Z`/`2026-12-26T18:00:07Z`), `currentPrimary=keycloak-db-2`;
тестовый `Backup keycloak-db-test-1` → `phase: completed` (`backupId:
20270101T015332`); `pg_switch_wal()` → `11/F0000880`, WAL-сегмент
`0000000900000011000000F0` (16MiB) архивирован в бакет; при временно испорченном
`SECRET_KEY` `Backup keycloak-db-test-bad` → `phase: failed`, `error: exit status
1`, условие `LastBackupSucceeded=False (LastBackupFailed: exit status 1)`; после
восстановления секрета `keycloak-db-test-2` → `completed`,
`LastBackupSucceeded=True`; БД и IdP работают (поды `Running`, `restarts=0`,
`pg_stat_replication` — `streaming/quorum`, логи Keycloak за 10 мин без ошибок
соединений). Плановый запуск по расписанию ещё не наступал: оператор CNPG
запланировал первый — `next: 2027-01-02T00:00:00Z` (`kubectl -n cnpg-system logs
deploy/cnpg-cloudnative-pg | grep 'Next backup schedule'`); логи оператора
CNPG за период проверки (`--since=30m | grep -iE 'error|fail|warn'`) — пусто.

**Повторные проверки по ревью (01.01.2027, 02:05 UTC):** окно сбоя повторено с
временно испорченным `SECRET_KEY`: во время окна IdP отвечал
(`curl -sk -o /dev/null -w '%{http_code}' --resolve
sso.homelab.lan:443:192.168.88.211
https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration` →
`200`), поды `keycloak-*`/`keycloak-db-*` `Running`, `restarts=0`, `startTime`
те же, `currentPrimary=keycloak-db-2`, `SELECT 1` → `1`;
`Backup keycloak-db-test-outage` → `phase: failed`, `error: exit status 1`,
`LastBackupSucceeded=False`; после восстановления секрета
`Backup keycloak-db-test-3` → `completed`, `LastBackupSucceeded=True`;
данные `minio-root` не изменились (sha256/resourceVersion те же), данные
`keycloak-db-backup` восстановлены побайтово (sha256 совпадает). Шаблон
манифеста восстановления `keycloak-db-restore` (`k8s/backup/README.md`) проверен
`kubectl apply --dry-run=server -f -` → `cluster.postgresql.cnpg.io/keycloak-db-restore
created (server dry run)`. Runbook, восстановление (в т.ч. потеря кворума нод)
и риски — [`../k8s/backup/README.md`](../k8s/backup/README.md).

### 2027-01-01 — Бэкапы keycloak-db через CNPG-I плагин Barman Cloud (`keycloak-db-backup-plugin`)

**Пины:** чарт `cnpg/plugin-barman-cloud` **0.9.0** / app **v0.16.0**
(`helm pull cnpg/plugin-barman-cloud --version 0.9.0`, sha256
`7fb78e89f25c18737e5649ae3c5e840065052f89757d541eaf310a1706ebd7dd`; URL
релиза `plugin-barman-cloud-v0.9.0/plugin-barman-cloud-0.9.0.tgz` — 302 → 200);
образы manifest list (crane digest 01.01.2027):
`ghcr.io/cloudnative-pg/plugin-barman-cloud:v0.16.0@sha256:6404a416718bd7aad943c67a25a7bb20d0558b43edfeab0bf167f013ca435882`,
`ghcr.io/cloudnative-pg/plugin-barman-cloud-sidecar:v0.16.0@sha256:c669259e20ed1e11fad821f735c396c19d929985aa05b9544b13ecc8b5a386d0`.
Образы скопированы `crane copy --insecure` в приватный registry
`192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud{,-sidecar}:v0.16.0`
(дайджесты совпадают), добавлены в `images/common/images.list`; чарт — в
`/opt/offline/charts/plugin-barman-cloud-0.9.0.tgz` на `nuc1`/`nuc2`/`nuc3`
(`chmod 0444`, sha256 совпадает); в `images/onprem/build.sh` —
`CHART_PLUGIN_BARMAN_CLOUD` и скачивание в `ASSETS/charts/`, в
`images/cloud/scripts/05-assets.sh` — `plugin-barman-cloud-0.9.0.tgz` в `CHARTS`
и памятка `/opt/offline/README.md`. CNPG 1.32.0 на 01.01.2027 не выпущен
(последний релиз v1.31.0, чарт 0.30.0) — апгрейд оператора отдельным change.

**Факт CRD/плагина:** webhook плагина v0.16.0 отклоняет
`ObjectStore.spec.configuration.serverName` (`Forbidden: use the 'serverName'
plugin parameter in the Cluster resource`), поэтому `serverName: keycloak-db`
перенесён в `Cluster.spec.plugins[0].parameters` рядом с
`barmanObjectName: keycloak-db-s3`; `destinationPath: s3://keycloak-db/`,
`retentionPolicy: 30d`, compression не задан (без сжатия) — каталог
`keycloak-db/{base,wals}/…` сохранён.

```bash
crane digest ghcr.io/cloudnative-pg/plugin-barman-cloud:v0.16.0
# sha256:6404a416718bd7aad943c67a25a7bb20d0558b43edfeab0bf167f013ca435882
crane digest ghcr.io/cloudnative-pg/plugin-barman-cloud-sidecar:v0.16.0
# sha256:c669259e20ed1e11fad821f735c396c19d929985aa05b9544b13ecc8b5a386d0
helm template plugin-barman-cloud cnpg/plugin-barman-cloud --version 0.9.0 \
  -n cnpg-system -f k8s/databases/plugin-barman-cloud/values.yaml | grep -n 'image:\|SIDECAR_IMAGE'
# 192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud:v0.16.0@sha256:6404a416…
# 192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud-sidecar:v0.16.0@sha256:c669259e…
helm upgrade --install plugin-barman-cloud cnpg/plugin-barman-cloud \
  --namespace cnpg-system --version 0.9.0 -f k8s/databases/plugin-barman-cloud/values.yaml
kubectl -n cnpg-system get deploy plugin-barman-cloud \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
kubectl -n cnpg-system get cm plugin-barman-cloud-config \
  -o jsonpath='{.data.SIDECAR_IMAGE}{"\n"}'
kubectl apply --dry-run=server -f k8s/keycloak/db-cluster.yaml
kubectl apply -f k8s/keycloak/db-cluster.yaml
kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.spec.plugins[0].name}{" "}{.spec.plugins[0].isWALArchiver}{" "}{.spec.plugins[0].parameters.barmanObjectName}{" "}{.spec.plugins[0].parameters.serverName}{"\n"}[{.spec.backup}]{"\n"}'
# barman-cloud.cloudnative-pg.io true keycloak-db-s3 keycloak-db
# []
kubectl -n keycloak get objectstore keycloak-db-s3 -o jsonpath='{.spec.configuration.destinationPath}{" "}{.spec.retentionPolicy}{"\n"}'
# s3://keycloak-db/ 30d
kubectl -n keycloak get backup keycloak-db-plugin-test -o jsonpath='{.status.phase}{" "}{.status.method}{" "}{.status.backupId}{"\n"}'
# completed plugin 20270101T032648
mc --config-dir /tmp/mc-minio ls --recursive local/keycloak-db | grep -E '20270101T032648|wals/0000000900000012'
# keycloak-db/base/20270101T032648/{backup.info,data.tar}; keycloak-db/wals/0000000900000012/000000090000001200000003, …0004
```

**Проверено 01.01.2027 (живой кластер):** helm-релиз `plugin-barman-cloud`
обновлён до ревизии 2 (чарт `plugin-barman-cloud-0.9.0` / app `v0.16.0`), под
`plugin-barman-cloud-846679f6c8-8gjpm` `1/1 Running` на `nuc2`; образ
контроллера — `192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud:v0.16.0@sha256:6404a416…`,
`SIDECAR_IMAGE` — `192.168.88.210:5000/cloudnative-pg/plugin-barman-cloud-sidecar:v0.16.0@sha256:c669259e…`;
смена sidecar-образа пересоздала поды `dev-raspisatr/raspisatr-db`
(роллаут завершился, `Cluster in healthy state`, оба пода `2/2 Running`).
`kubectl apply -f k8s/keycloak/db-cluster.yaml` → `ObjectStore keycloak-db-s3
created`, `Cluster keycloak-db configured`, `ScheduledBackup keycloak-db-daily
configured`; поды `keycloak-db-1`/`keycloak-db-2` пересозданы с
init-контейнером/сайдкаром `plugin-barman-cloud` (образ из приватного registry),
оба `2/2 Running`, `restarts=0`, `currentPrimary=keycloak-db-2` (оператор
пересоздал primary in-place: `Primary is missing the WAL-archiver sidecar;
recreating it in place instead of switching over`); условия `Ready=True`,
`ContinuousArchiving=True`, `LastBackupSucceeded=True`; `ScheduledBackup` —
`0 0 0 * * * plugin barman-cloud.cloudnative-pg.io`.
`Backup keycloak-db-plugin-test` (`method: plugin`) → `phase: completed`
(`backupId: 20270101T032648`); в бакете — `keycloak-db/base/20270101T032648/
{backup.info,data.tar}` (в том же префиксе `keycloak-db/`, старые объекты на
месте) и WAL `keycloak-db/wals/0000000900000012/000000090000001200000003`
(архивирован сайдкаром); `pg_switch_wal()` на primary → `12/40030D0`, архивирован
`…0004`; логи CNPG/плагина без ошибок бэкапа/архива; IdP discovery — `200`,
`SELECT count(*) FROM user_entity` → `2`. Шаблон манифеста восстановления
`keycloak-db-restore` (`externalClusters[].plugin` — `barmanObjectName:
keycloak-db-s3`, `serverName: keycloak-db`; `spec.plugins` — `serverName:
keycloak-db-restore`) проверен `kubectl apply --dry-run=server -f -` →
`cluster.postgresql.cnpg.io/keycloak-db-restore created (server dry run)`.
Идемпотентность: повторный `kubectl apply` — `unchanged`/`configured`, повторный
`helm upgrade` (ревизия 3) — поды плагина и `keycloak-db-*` не пересоздавались
(`restarts=0`, `startTime` те же).

**Негативный/позитивный тест режима плагина (01.01.2027):** в Secret
`keycloak-db-backup` временно испорчен `SECRET_KEY` (исходные значения — в
shell-переменных/файлах с `umask 077`, не печатались), создан `Backup
keycloak-db-plugin-bad` (`method: plugin`, `pluginConfiguration.name:
barman-cloud.cloudnative-pg.io`) → `status.phase: failed`, `status.error: rpc
error: code = Unknown desc = exit status 1` (jsonpath `{.status.phase}{" "}
{.status.error}` → `failed rpc error: code = Unknown desc = exit status 1`),
условие кластера `LastBackupSucceeded` → `False LastBackupFailed`; в
`kubectl -n keycloak get backups` — строка `keycloak-db-plugin-bad` `plugin`
`failed`; Secret восстановлен побайтово: sha256 значений `ACCESS_KEY`/
`SECRET_KEY` до/после совпадают, `cmp` идентичен,
`resourceVersion` `12258097` → `12321453` (испорчен) → `12321670` (восстановлен).
После восстановления `Backup keycloak-db-plugin-ok` (`method: plugin`) →
`phase: completed`, `backupId: 20270101T033655`, `error` пуст, условие
`LastBackupSucceeded` → `True LastBackupSucceeded`;
`kubectl -n cnpg-system logs deploy/cnpg-cloudnative-pg --since=10m | grep -iE
'Backup failed|backup.*(error|fail)'` — пусто (окно `24h` содержит намеренные
негативные тесты `keycloak-db-plugin-bad` и старые `keycloak-db-test-bad`/
`keycloak-db-test-outage`, поэтому спека проверяет окно `10m` после успешного
бэкапа). Шаблон восстановления перепроверен `kubectl apply --dry-run=server`:
`cluster.postgresql.cnpg.io/keycloak-db-restore created (server dry run)`. Runbook —
[`../k8s/databases/README.md`](../k8s/databases/README.md),
[`../k8s/backup/README.md`](../k8s/backup/README.md),
[`../k8s/keycloak/README.md`](../k8s/keycloak/README.md).

### 2027-01-01 — Бэкапы keycloak-db во внешнем S3 (`keycloak-db-backup-external-s3`)

Новые пины не требуются: изменение места хранения бэкапов (тот же бакет и креды,
что у `dev-raspisatr/raspisatr-db`), версии чартов/образов прежние (CNPG 1.31.0 /
чарт 0.30.0, `plugin-barman-cloud` 0.9.0 / v0.16.0, PostgreSQL 18.7-system-trixie).
`ObjectStore keycloak-db-s3` (`k8s/keycloak/db-cluster.yaml`) переведён на
`endpointURL: ${ENDPOINT_URL}`,
`destinationPath: ${DESTINATION_PATH}` (placeholders; значения — в Secret
`keycloak/keycloak-db-backup-s3`, ключи
`DESTINATION_PATH`/`ENDPOINT_URL`, подставляются скриптом
`k8s/keycloak/apply-db-cluster.sh`),
`s3AddressingStyle: path`, `data`/`wal` compression `gzip`, `retentionPolicy:
"30d"`; креды — Secret `keycloak/keycloak-db-backup-s3`
(`ACCESS_KEY_ID`/`ACCESS_SECRET_KEY`/`REGION` — те же значения, что
`dev-raspisatr/raspisatr-db-backup-s3`, вне git). `serverName: keycloak-db`
остаётся в `Cluster.spec.plugins[0].parameters` → объекты ложатся в
`backups/keycloak-db/{base,wals}/…` (с `backups/raspisatr-db/…` не пересекается).
MinIO (`k8s/backup/minio.yaml`) остаётся развёрнутым — в нём старые копии до
`20270101T033655` и резерв для отката.

Проверка (факт 01.01.2027):

```bash
kubectl -n keycloak get secret keycloak-db-backup-s3 \
  -o go-template='{{range $k,$v := .data}}{{$k}} {{end}}{{"\n"}}'
# ACCESS_KEY_ID ACCESS_SECRET_KEY REGION DESTINATION_PATH ENDPOINT_URL (sha256 кредов совпадает с dev-raspisatr/raspisatr-db-backup-s3)
DP="$(kubectl -n keycloak get secret keycloak-db-backup-s3 -o jsonpath='{.data.DESTINATION_PATH}' | base64 -d)"
EP="$(kubectl -n keycloak get secret keycloak-db-backup-s3 -o jsonpath='{.data.ENDPOINT_URL}' | base64 -d)"
test "$(kubectl -n keycloak get objectstore keycloak-db-s3 -o jsonpath='{.spec.configuration.destinationPath}{" "}{.spec.configuration.endpointURL}{" "}{.spec.configuration.s3AddressingStyle}{" "}{.spec.retentionPolicy}')" = "$DP $EP path 30d" && echo ok
# ok
kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.spec.plugins[0].name}{" "}{.spec.plugins[0].isWALArchiver}{" "}{.spec.plugins[0].parameters.barmanObjectName}{" "}{.spec.plugins[0].parameters.serverName}{"\n"}'
# barman-cloud.cloudnative-pg.io true keycloak-db-s3 keycloak-db
k8s/keycloak/apply-db-cluster.sh --dry-run=server   # configured ×3 (исторически: kubectl apply --dry-run=server -f k8s/keycloak/db-cluster.yaml)
k8s/keycloak/apply-db-cluster.sh                    # configured ×3
MC=/tmp/mc-minio-bin/mc.darwin-arm64.RELEASE.2025-08-13T08-35-41Z
BUCKET="$(printf '%s' "$DP" | sed -E 's#^s3://([^/]+)/.*#\1#')"
EP_HOST="${EP#https://}"
AK="$(kubectl -n keycloak get secret keycloak-db-backup-s3 -o jsonpath='{.data.ACCESS_KEY_ID}' | base64 -d)"
SK="$(kubectl -n keycloak get secret keycloak-db-backup-s3 -o jsonpath='{.data.ACCESS_SECRET_KEY}' | base64 -d)"
MC_HOST_clo="https://${AK}:${SK}@${EP_HOST}" $MC ls --recursive clo/${BUCKET}/backups/keycloak-db
# base/20270101T035304/{backup.info,data.tar.gz}, base/20270101T035501/{backup.info,data.tar.gz}, wals/0000000900000012/00000009000000120000000A.gz
unset AK SK DP EP BUCKET EP_HOST
```

**Проверено 01.01.2027 (живой кластер):** Secret `keycloak-db-backup-s3`
создан create-if-missing копированием из `dev-raspisatr/raspisatr-db-backup-s3`
(ключи `ACCESS_KEY_ID ACCESS_SECRET_KEY REGION`, sha256 значений совпадает,
`git grep -F` по значениям пуст). `kubectl apply` → все три объекта `configured`;
`ObjectStore keycloak-db-s3` → `${DESTINATION_PATH} ${ENDPOINT_URL} path 30d`
(значения совпадают с ключами Secret `DESTINATION_PATH`/`ENDPOINT_URL`;
`s3Credentials` —
`keycloak-db-backup-s3/{ACCESS_KEY_ID,ACCESS_SECRET_KEY,REGION}`, `data=gzip
wal=gzip`); `spec.plugins[0]` — `barman-cloud.cloudnative-pg.io true
keycloak-db-s3 keycloak-db`; `ScheduledBackup` — `0 0 0 * * * plugin
barman-cloud.cloudnative-pg.io`. Поды `keycloak-db-1`/`keycloak-db-2` не
пересоздавались (`2/2 Running`, `restarts=0`, `startTime`
`2027-01-01T03:25:22Z`/`2027-01-01T03:25:55Z` те же; `keycloak-67fb9fd967-dz47l`
`2026-12-26T19:37:33Z`), `currentPrimary=keycloak-db-2`, условия `Ready=True`,
`ContinuousArchiving=True`, `LastBackupSucceeded=True`, IdP discovery — `200`,
`SELECT count(*) FROM user_entity` → `2`.
`Backup keycloak-db-s3-test` (`method: plugin`) → `phase: completed`
(`backupId: 20270101T035304`); во внешнем S3 —
`backups/keycloak-db/base/20270101T035304/{backup.info,data.tar.gz}`
(1.4KiB/4.5MiB), объекты `backups/raspisatr-db/` не тронуты (последний base
`raspisatr-db/base/20270101T030001/` на месте, ни один из 53 базовых объектов
в бакете не исчез), старые объекты в MinIO на месте (в MinIO после смены
конфигурации добавился один WAL-сегмент `…0009`, заархивированный в момент
переключения). `pg_switch_wal()` на primary → `12/A000880`, во внешнем S3 —
`backups/keycloak-db/wals/0000000900000012/00000009000000120000000A.gz`
(17KiB); `ContinuousArchiving=True`, логи CNPG/сайдкара без ошибок
бэкапа/архива. Негативный тест: временно испорчен `ACCESS_SECRET_KEY` в
`keycloak-db-backup-s3` → `Backup keycloak-db-s3-bad` → `phase: failed`,
`status.error: rpc error: code = Unknown desc = exit status 1` (jsonpath
`{.status.phase}{" "}{.status.error}` → `failed rpc error: code = Unknown desc =
exit status 1`), условие `LastBackupSucceeded` → `False LastBackupFailed`;
во время окна IdP discovery — `200`, поды `keycloak-*`/`keycloak-db-*`
`Running`, `RESTARTS 0`; секрет восстановлен побайтово (sha256 значений
совпадают), `Backup keycloak-db-s3-ok` → `phase: completed` (`backupId:
20270101T035501`), `LastBackupSucceeded=True`. Шаблон восстановления
`keycloak-db-restore` из `k8s/backup/README.md` перепроверен `kubectl apply
--dry-run=server -f -` → `cluster.postgresql.cnpg.io/keycloak-db-restore created
(server dry run)`. Откат на MinIO (revert `ObjectStore` из истории change
`keycloak-db-backup-plugin` + `kubectl apply`) не выполнялся: MinIO и
`keycloak-db-backup` остаются развёрнутыми, старые копии на месте.
`openspec validate --all --strict` → `Totals: 23 passed, 0 failed`. Runbook —
[`../k8s/keycloak/README.md`](../k8s/keycloak/README.md),
[`../k8s/backup/README.md`](../k8s/backup/README.md).

Факт 01.01.2027 (change `fix-keycloak-db-objectstore-storage`): после ручного
`argocd app sync keycloak` (ревизия `d592baf`) в живой
`ObjectStore keycloak-db-s3` попали placeholder'ы `${DESTINATION_PATH}`/
`${ENDPOINT_URL}` → `ContinuousArchiving=False` (`Invalid s3 URL address:
${DESTINATION_PATH}`), на бывшем primary `keycloak-db-2` накопилось 58
WAL-сегментов, PVC 1Gi переполнился (`pg_wal` 929M, `pg_rewind`: `FATAL: could
not write to file "pg_wal/xlogtemp.162": No space left on device`). Лечение:
`k8s/keycloak/apply-db-cluster.sh` (после выноса ObjectStore в
`k8s/keycloak/db-objectstore.yaml` вне include Argo CD) вернул фактические
endpoint/бакет из Secret; `Cluster.spec.storage.size: 5Gi`, PVC
`keycloak-db-2`/`keycloak-db-1` расширены online до `5Gi` (`df` → `5.0G`,
занято ~14%; на `nuc2` освобождён orphan LogicalVolume
`pvc-45052334-4542-4bb1-b5c8-8e2f67cf51e4` 1Gi, capacity `nuc2` 3.8G→4.9G),
`pg_rewind` завершился, `keycloak-db-2` — `streaming`/`quorum`-реплика,
`currentPrimary=keycloak-db-1`, условия `Ready=True`,
`ContinuousArchiving=True`, `LastBackupSucceeded=True`; восстановление из
бэкапа `20270101T035501` не выполнялось (данные не терялись). Манифесты:
`db-objectstore.yaml` (шаблон), `db-cluster.yaml` (Cluster/ScheduledBackup,
storage 5Gi), `apply-db-cluster.sh`, `apps/keycloak/application.yaml` (include
без ObjectStore), документация `k8s/keycloak/README.md`,
`k8s/databases/README.md`, `k8s/backup/README.md`, `docs/plan.md`.

## 5. Как проверить самому

Upstream — версии и их существование:

```bash
curl -s https://dl.k8s.io/release/stable.txt          # последний минор k8s
curl -s https://dl.k8s.io/release/stable-1.36.txt     # последний патч ветки 1.36
# 302 (редирект на CDN) = пакет есть; 404 = пина не существует
curl -fsI "https://pkgs.k8s.io/core:/stable:/v1.36/deb/amd64/kubelet_1.36.8-1.1_amd64.deb"
crane digest registry.k8s.io/kube-apiserver:v1.36.8   # тег образа существует
crane digest quay.io/cilium/cilium:v1.20.5            # сверка digest с images.list
helm repo add cilium https://helm.cilium.io/ && helm repo update
helm search repo cilium/cilium --versions | head -3   # верхняя строка — последний чарт
helm repo add cnpg https://cloudnative-pg.github.io/charts
helm search repo cnpg/cloudnative-pg --versions | head -3
helm repo add codecentric https://codecentric.github.io/helm-charts
helm search repo codecentric/keycloakx --versions | head -3
```

Матрицы совместимости (читать перед любым minor-апгрейдом):
[compatibility Cilium](https://docs.cilium.io/en/stable/network/kubernetes/compatibility/),
[releases TopoLVM](https://github.com/topolvm/topolvm/releases),
[releases Gateway API](https://github.com/kubernetes-sigs/gateway-api/releases),
[история релизов Kubernetes](https://kubernetes.io/releases/).

Консистентность репозитория (DoD после правок версий):

```bash
# Ожидаемо: только «было -> стало» и факты — раздел «Текущее состояние» в
# docs/plan.md, этот файл и runbook апгрейда. Пинов (build.sh, images.list,
# bootstrap-nodes.md, README компонентов) со старой версией быть не должно.
git grep -n '1\.36\.7' -- ':!cache'

# Ожидаемо: одинаковый набор тегов в трёх местах
git grep -n 'v1\.36' -- images/common/images.list images/onprem/build.sh \
  images/cloud/scripts/03-kubernetes.sh
```

Ожидаемо: список `.deb` в `images/onprem/build.sh` (`K8S_DEBS`) совпадает по
версии с `kubelet`/`kubeadm`/`kubectl` в [`bootstrap-nodes.md`](bootstrap-nodes.md),
а теги образов в `images/common/images.list` — с этими же пакетами.

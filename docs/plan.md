# План: Kubernetes-лаборатория на 3× Intel NUC + MikroTik (Cilium + BGP + LB)

## Архитектура

```
                     ┌──────────────────────────────┐
      LAN-клиенты ──▶│  MikroTik RouterOS 7.25.3    │
                     │  ASN 64512  192.168.88.1     │
                     │  BGP eBGP-пиры к нодам       │
                     │  (сейчас 3, по числу нод)    │
                     │  ECMP → распределение LB-IP  │
                     └───┬───---───┬─────--───-─┬───┘
                         │BGP      │BGP         │BGP
               ┌─────────▼───┐ ┌───▼───────┐ ┌──▼────────┐
               │ NUC-1       │ │ NUC-2     │ │ NUC-3     │
               │ .11 control │ │ .12 ctrl  │ │ .13 ctrl  │
               │ + worker    │ │ + worker  │ │ + worker  │
               └─────────────┘ └───────────┘ └───────────┘
                 VIP API server: 192.168.88.2 (kube-vip)
                 Pods 10.42.0.0/16 | Services 10.96.0.0/12
                 LB-IP pool: 192.168.88.200–240
                 Приватная сеть 10.10.200.0/24 (eno1): nuc1 .11 | nuc2 .12 | nuc3 .13
```

> Схема соответствует текущему состоянию: все три ноды в кластере (проверено
> 20.12.2026). kube-vip static pod развёрнут на всех трёх нодах, `vip_interface`
> на `nuc3` исправлен на `wlo1` (дефект снят 19.12.2026). Внутренний трафик
> кластера идёт по проводной приватной сети `10.10.200.0/24` (`eno1`), LAN/VIP/
> BGP/LB-IP — по Wi-Fi (миграция 20.12.2026, change `private-cluster-network`).

## Текущее состояние (на 20.12.2026)

| Нода | LAN-адрес (Wi-Fi) | Приватная сеть (`eno1`) | Состояние |
| --- | --- | --- | --- |
| `nuc1` | `192.168.88.11` (`wlp0s20f3`) | `10.10.200.11/24` | Debian 13.8, `Ready control-plane`, Kubernetes `v1.36.8` |
| `nuc2` | `192.168.88.12` (`wlp0s20f3`) | `10.10.200.12/24` | Debian 13.8, `Ready control-plane`, Kubernetes `v1.36.8` |
| `nuc3` | `192.168.88.13` (`wlo1`) | `10.10.200.13/24` | Debian 13.8, `Ready control-plane`, Kubernetes `v1.36.8` |

> Железо нод (модель NUC, CPU, RAM, диски, сеть, BIOS) — [`hardware.md`](hardware.md):
> `nuc1` — NUC8i5BEK (i5-8259U, 12 GiB), `nuc2` — NUC8i5BEH (i5-8259U, 16 GiB),
> `nuc3` — NUC8i3CYS (i3-8121U, 4 GiB). Общие runbook'и написаны для NUC8i5BEK2 —
> это только `nuc1`.
>
> Первые две ноды при установке получили адреса `.103`/`.105` из динамического пула;
> они переведены на статические резервации `.11`/`.12` (порядок смены — в
> [`../mikrotik/README.md`](../mikrotik/README.md), раздел «Смена IP уже установленной ноды»).
>
> Control-plane три: etcd-кворум **2 из 3**, потеря одной ноды кластер не роняет.
> `kubeadm join --control-plane` на `nuc3` выполнен 02.12.2026 (runbook —
> [`add-nodes.md`](add-nodes.md)).
>
> **Патч-апгрейд выполнен (19.12.2026).** Живой кластер переведён с v1.36.7
> на **v1.36.8** по [`upgrade-k8s-patch.md`](upgrade-k8s-patch.md) (по одной
> control-plane: `nuc1` → `nuc3` → `nuc2`); пины репозитория
> (`bootstrap-nodes.md`, `images/*/build.sh`, `images/common/images.list`) и
> ноды совпадают — Kubernetes v1.36.8. Полная таблица версий и матрица
> совместимости — [`versions.md`](versions.md).
>
> **Приватная сеть кластера (20.12.2026):** внутренний трафик кластера (etcd,
> kube-apiserver, kubelet, overlay Cilium) переведён на проводную сеть
> `10.10.200.0/24` (`eno1`, статика без DHCP/шлюза/DNS,
> `IPv4Forwarding=yes` — трафик подов к `InternalIP` других нод): `nuc1` `.11`, `nuc2` `.12`, `nuc3`
> `.13`; Wi-Fi остался единственным uplink (LAN, VIP `192.168.88.2`, BGP с
> MikroTik, LB-IP `192.168.88.200–240`, L2-анонсы `^wl`). Cilium BGP закреплён
> на LAN-адресах через `CiliumBGPNodeConfigOverride`
> (`k8s/cilium/bgp-node-config-overrides.yaml`), next-hop анонсируемых `/32` —
> `192.168.88.11–13`. Миграция выполнена по одной ноде (`nuc1` → `nuc2` →
> `nuc3`), без потери кворума etcd; во время миграции `nuc3` VIP штатно
> переехал на `nuc1` (failover kube-vip), сейчас лидер `nuc1`. Runbook —
> [`../k8s/private-network/README.md`](../k8s/private-network/README.md), change
> `private-cluster-network`.
>
> **Наблюдаемость (18.12.2026):** развёрнут централизованный контур
> (OpenTelemetry + Grafana-стек: kube-prometheus-stack, Loki, Tempo, OTel
> Collector) в namespace `monitoring`; Grafana — `https://grafana.homelab.lan`
> на LB-IP `192.168.88.212` (только LAN). Дублирующий стек Lens (`lens-metrics`,
> Prometheus 20Gi на `nuc2`) удалён перед установкой. Runbook —
> [`../k8s/monitoring/README.md`](../k8s/monitoring/README.md), change
> `centralized-observability`.
>
> **Замена Prometheus на VictoriaMetrics и отказоустойчивость алертов
> (19.12.2026):** Prometheus выведен (`prometheus.enabled: false` в
> kube-prometheus-stack); метрики — VictoriaMetrics Operator 0.76.0 / чарт
> 0.69.0, VictoriaMetrics v1.158.0: `VMCluster` `metrics` (2× vmstorage по
> 10Gi на `nuc1`/`nuc2` — change `nuc3-node-memory-resilience`,
> `replicationFactor: 2`, retention 15d; 2×
> vminsert/vmselect), `VMAgent` ×2 (`scraper`), `VMAlert` ×2 (`ruler`, правила
> `PrometheusRule` конвертируются в `VMRule`); Grafana datasource и OTLP
> `remote_write` — на `vmselect`/`vminsert`. Alertmanager — 2 реплики
> (`nuc1`/`nuc2`, PVC 1Gi на реплику), доставка алертов в Telegram через
> под-выход `tg-egress` (namespace `tg-egress`, `telegram_configs` +
> `http_config.proxy_url: http://tg-egress.tg-egress.svc.cluster.local:1080`,
> receiver `alerts`, `Watchdog` → `null`; change
> `alertmanager-telegram-tg-egress`; секрет `monitoring/alertmanager-telegram` —
> `bot-token` и `chat-id` — вне git). Change `alerting-fault-tolerance`,
> runbook —
> [`../k8s/monitoring/README.md`](../k8s/monitoring/README.md).
>
> **Доступ разработчиков (15.12.2026; issuer обновлён 24.12.2026):** кластер
> аутентифицирует разработчиков по OIDC-токену IdP лаборатории
> (`https://sso.homelab.rupreht.ru`, realm `homelab`, клиент `kubernetes` —
> public + PKCE; change `open-external-grafana-sso`, LAN-алиас
> `sso.homelab.lan`); RBAC — только по группам IdP
> (`k8s-admins` → `cluster-admin`, `k8s-dev-<логин>` → `edit` в `dev-<логин>`);
> тенант заводится `k8s/access/tenant.sh <логин>`; аудит API-сервера — `Metadata`
> в `/var/log/kubernetes/audit/audit.log` на каждой ноде; сертификатная админская
> учётка остаётся как break-glass. Консоль администратора IdP и Admin REST API
> `https://sso.homelab.rupreht.ru/admin/` (и `sso.homelab.lan`) доступны только из приватных сетей
> (RFC1918/loopback + IPv6 ULA/link-local/loopback); публичным источникам — `403`
> (`CiliumClusterwideNetworkPolicy`), change `idp-admin-console-private-ips`.
> Runbook — [`../k8s/access/README.md`](../k8s/access/README.md),
> IdP — [`../k8s/keycloak/README.md`](../k8s/keycloak/README.md).

> **LAN-вход Alertmanager на общем LB-IP мониторинга (20.12.2026):** интерфейс
> и API Alertmanager доступны из LAN по `https://alertmanager.homelab.lan` на том
> же LB-IP `192.168.88.212`, что и Grafana: один Cilium Gateway
> `monitoring-gateway` (пул `.200–240`, `bgp: advertise`) с маршрутизацией по
> hostname/SNI (`grafana.homelab.lan` и `alertmanager.homelab.lan`), раздельные
> TLS-сертификаты от `homelab-ca` (Secret'ы `grafana-tls`, `alertmanager-tls`),
> редирект HTTP 80 → HTTPS 301; backend'ы — `grafana-service:3000` (Service
> Grafana Operator, с 29.12.2026; раньше `grafana:80`) и
> `monitoring-kube-prometheus-alertmanager:9093`. В WAN не публикуется (dst-nat
> для `.212` нет), отдельные LB-IP не выделяются (`.213` с 21.12.2026 закреплён
> за Gateway `argocd-gateway`, change `gitops-argocd`; своего LB-IP у Alertmanager
> нет); DNS —
> A-записи на MikroTik (`mikrotik/dns-static-grafana.rsc`,
> `mikrotik/dns-static-alertmanager.rsc`), change `alertmanager-lan-gateway`,
> runbook — [`../k8s/monitoring/README.md`](../k8s/monitoring/README.md).

> **Hubble: потоковая видимость, метрики и алерты (21.12.2026):** в релизе
> Cilium 1.20.5 включены `hubble-relay` ×2 (`nuc1`/`nuc2`, PDB
> `minAvailable: 1`), `hubble-ui` ×1, метрики `dns:query;ignoreAAAA drop tcp
> flow icmp http` на агентах (`:9965`) и relay (`:9966`); ServiceMonitor'ы
> `kube-system/hubble` и `kube-system/hubble-relay` с меткой `release=monitoring`
> скрейпит VMAgent в VictoriaMetrics (3+2 цели `up=1`, метрики
> `hubble_flows_processed_total`/`hubble_dns_*`/`hubble_drop_total`/`hubble_tcp_flags_total`/
> `hubble_icmp_total`/`hubble_http_*`); правила `hubble.rules` (5 алертов,
> `warning`) загружены VMAlert и попадают в Alertmanager; для L7-видимости DNS добавлена неограничивающая
> `CiliumClusterwideNetworkPolicy` `dns-visibility` (`enableDefaultDeny: false`,
> wildcard DNS на `kube-dns:53`); 4 дашборда Hubble — в Grafana; Hubble UI —
> `https://hubble.homelab.lan` на общем LB-IP `.212` (listener'ы
> `http-hubble`/`https-hubble`, TLS `hubble-tls` от `homelab-ca`, HTTPRoute
> `hubble` + `ReferenceGrant` в `kube-system`, DNS `mikrotik/dns-static-hubble.rsc`),
> в WAN не публикуется. Change `hubble-observability`, runbook —
> [`../k8s/monitoring/README.md`](../k8s/monitoring/README.md) и
> [`../k8s/cilium/README.md`](../k8s/cilium/README.md).

> **GitOps-контур на Argo CD (21.12.2026):** Argo CD `v3.6.7` (чарт
> `argo-cd` 10.20.12, appVersion `v3.6.6` — тег образа переопределён: security-патч) в namespace `argocd` — GitOps для пост-bootstrap
> raw-YAML манифестов: git (`homelab-k8s`, публичный, HTTPS) — источник истины,
> Argo CD показывает `Synced`/`OutOfSync`, синхронизация **ручная** (без
> `selfHeal`/`prune`). Комплектация урезана: `dex` (вход через Keycloak OIDC,
> клиент `argocd`, группа `k8s-admins` → `role:admin`),
> `notifications`/`redis-ha` отключены; поды — на `nuc2`, `priorityClassName:
> medium-priority`, суммарные requests ≈ `600m`/`768Mi`; образы
> `argoproj/argocd:v3.6.7` и `docker/library/redis:8.6.4-alpine` — в приватном
> registry `192.168.88.210:5000` с дайджестами, чарт — в офлайн-наборе
> (`/opt/offline/charts/argo-cd-10.20.12.tgz`). LAN-вход —
> `https://argocd.homelab.lan` на отдельном LB-IP `192.168.88.213` (Cilium
> Gateway `argocd-gateway`, TLS `argocd-tls` от `homelab-ca`, HTTP→HTTPS 301,
> только LAN, WAN не публикуется; DNS — `mikrotik/dns-static-argocd.rsc`).
> AppProject `homelab` (белый список источников и 5 namespace'ов) + app-of-apps
> `apps/` (`homelab-root`): пилотная партия — `monitoring-gateway`,
> `victoriametrics`, `keycloak`, `registry` (пилотный `public-gateway` удалён
> 23.12.2026, change `retire-public-gateway`); метрики — по
> ServiceMonitor'ам `release=monitoring`, алерты `argocd.rules`
> (`k8s/monitoring/argocd-alerts.yaml`). Вне GitOps: Helm-релизы, bootstrap,
> CR Cilium (BGP/LB IPAM/L2, `CiliumGatewayClassConfig cilium-homelab`), MikroTik, образы нод. Change `gitops-argocd`,
> runbook — [`../k8s/argocd/README.md`](../k8s/argocd/README.md). CLI — `argocd
> login argocd.homelab.lan --grpc-web --skip-test-tls` (через gateway; трансляция
> gRPC-web в Envoy отключена в `CiliumGatewayClassConfig cilium-homelab`, change
> `argocd-grpc-web-gateway`).

> **Метрики control-plane без ошибок скрейпа (20.12.2026):** устранены 11
> штатных алертов `kube-system` (`TargetDown` ×3, `etcdMembersDown`,
> `etcdInsufficientMembers`, `KubeSchedulerInstanceUnreachable` ×3,
> `KubeControllerManagerInstanceUnreachable` ×3): kubeadm по умолчанию слушал
> метрики `kube-scheduler` (`:10259`), `kube-controller-manager` (`:10257`) и
> `etcd` (`:2381`) на `127.0.0.1`, а ServiceMonitor'ы VMAgent скрейпят
> `InternalIP` `10.10.200.11–13`. `kubeadm-config` (`scheduler`/`controllerManager`
> `bind-address=0.0.0.0`, `etcd.local` `listen-metrics-urls=http://0.0.0.0:2381`)
> и static-манифесты пропатчены по одной ноде (`nuc1` → `nuc2` → `nuc3`); все
> 9 целей `up=1`, активных алертов `kube-system` — 0. Change
> `control-plane-metrics-scraping`, скрипты —
> `k8s/monitoring/patch-kubeadm-config-metrics.py`,
> `k8s/monitoring/enable-control-plane-metrics.sh`, runbook —
> [`../k8s/monitoring/README.md`](../k8s/monitoring/README.md).

> **Самообслуживание Valkey (23.12.2026; HA — 24.12.2026):** установлен только оператор
> hyperspike/valkey-operator (чарт `valkey-operator` 0.7.0 / app `v0.7.0`,
> образ `192.168.88.210:5000/hyperspike/valkey-operator:v0.7.0`, **2 реплики** с
> leader election и `topologySpreadConstraints` по hostname — `nuc1`/`nuc2`)
> в namespace `valkey-operator-system` — cluster-wide (`watchNamespaces: []`),
> без платформенного инстанса; команды заказывают `Valkey`/`ValkeyUser` сами в
> своих namespace, `edit` включает их через aggregated `ClusterRole
> valkey-editor` (`k8s/valkey/rbac.yaml`); примеры —
> `k8s/valkey/examples/valkey.yaml` (одиночный `standalone`, PVC 1Gi
> `topolvm-thin-retain`, `rdb+aof`, `nodeAffinity` `nuc1`/`nuc2`, Cilium-политика,
> `release=monitoring`) и `k8s/valkey/examples/valkey-ha.yaml` (HA без
> шардирования: `standalone: true`, `replicas: 1` — 1 primary + 1 реплика,
> failover'ом управляет оператор: метки `hyperspike.io/role=primary|replica`,
> `Service valkey:6379` → primary, `valkey-replicas:6379` — чтение с реплик,
> без Sentinel/HAProxy; аварийный promote ~10 с, асинхронная репликация), оба
> совместимы с `restricted` и квотами `dev-*`; образы Valkey 9.2.1 и экспортёра
> `valkey-sidecar:v0.0.51` — в приватном registry с дайджестами, чарт — в
> офлайн-наборе (`/opt/offline/charts/valkey-operator-0.7.0.tgz`); метрики/алерты
> оператора — ServiceMonitor + PrometheusRule `release=monitoring`,
> `ClusterRoleBinding valkey-operator-metrics-reader` →
> `monitoring/vmagent-scraper`; вне GitOps (Helm + kubectl + CRD из `crds/`
> чарта), changes `valkey-cache-operator`,
> `valkey-ha-standalone-replicas`, runbook —
> [`../k8s/valkey/README.md`](../k8s/valkey/README.md).

> **HA Valkey в dev-raspisatr (24.12.2026):** `dev-raspisatr/valkey` переведён на
> `standalone: true` + `replicas: 1` (пересоздание CR `delete` + `apply`, PVC
> `valkey-data-valkey-0` сохранён по `Retain`, добавлен PVC
> `valkey-data-valkey-1` на второй ноде): `valkey-0`/`valkey-1` `primary`/`replica`
> на `nuc1`/`nuc2`; адрес `valkey.dev-raspisatr.svc.cluster.local:6379` и
> `anonymousAuth: true` не изменились; плановый failover удалением пода primary —
> ~9 с без потери записей, аварийный (потеря primary) — promote через ~12 с;
> откат на `replicas: 0` и возврат HA проверены; change
> `valkey-ha-standalone-replicas`.

> **Вход Grafana через Keycloak (24.12.2026; публичный вход — change
> `open-external-grafana-sso`):** Grafana (`https://grafana.homelab.rupreht.ru`,
> LAN-алиас `grafana.homelab.lan`) аутентифицирует пользователей через Keycloak
> OIDC (issuer `https://sso.homelab.rupreht.ru/realms/homelab`, клиент
> `grafana`, confidential; секрет клиента — Secret `monitoring/grafana-oauth`,
> CA `ISRG Root X1` — ConfigMap `monitoring/grafana-oauth-ca` и `tls_client_ca`,
> `server.root_url: https://grafana.homelab.rupreht.ru/`); роли — по группам Keycloak:
> `k8s-admins` → Admin, `grafana-users` → Viewer, без групп — отказ
> (`role_attribute_strict: true`); учётная запись Grafana создаётся при первом
> входе (`allow_sign_up: true`), у пользователей Keycloak — `email` и
> `emailVerified: true`; локальный `admin` из Secret `grafana-admin` остаётся
> break-glass; выход завершает сессию Keycloak. Change `grafana-sso-keycloak`,
> runbook — [`../k8s/monitoring/README.md`](../k8s/monitoring/README.md),
> [`../k8s/keycloak/README.md`](../k8s/keycloak/README.md).

> **Grafana под Grafana Operator (29.12.2026, change `grafana-operator`):**
> экземпляр Grafana, datasource'ы и дашборды — декларативные CRD
> `grafana.integreatly.org/v1beta1` (чарт `grafana/grafana-operator` 5.26.0,
> ns `monitoring`, `watchNamespaces: monitoring,dev-raspisatr`; образ оператора
> по дайджесту). `Grafana` CR `monitoring/grafana`: образ
> `grafana/grafana:13.4.0-distroless` по дайджесту, PVC `grafana-pvc` 1Gi
> `topolvm-thin-retain` на `nuc2` (том `grafana-data` переопределён на PVC —
> дефолт оператора `emptyDir`), `securityContext` 472:472, `config` с OIDC
> Keycloak (`grafana.ini` → ConfigMap `grafana-ini`), break-glass admin —
> Secret `grafana-admin-credentials` (ключи `GF_SECURITY_ADMIN_*`, значения
> перенесены из `grafana-admin`); оператор создаёт Deployment
> `grafana-deployment` и Service `grafana-service:3000`. Стратегия выката
> Deployment — `Recreate` (`spec.deployment.spec.strategy.type` в CR, change
> `fix-grafana-rollout-strategy`): SQLite и bleve-индекс на PVC `grafana-pvc`
> допускают только одного писателя, поэтому старый под останавливается до
> старта нового (короткий разрыв доступности UI при обновлении; при
> `RollingUpdate` второй под падал с `index is locked by another process` и
> rollout зависал). Сабчарт `grafana`
> чарта `kube-prometheus-stack` 96.8.1 выключен (`grafana.enabled: false`), но
> рендерит 3 `GrafanaDatasource` (`prometheus` → `vmselect-metrics:8481`,
> `loki`, `tempo`; Alertmanager-datasource отключён — плагина нет в Grafana 13)
> и 28 `GrafanaDashboard` (`configMapRef` на ConfigMap'ы чарта). Дашборды
> Hubble — 4 `GrafanaDashboard` CR (`configMapRef` на CM чарта Cilium),
> кастомные (`nuc8-bgp`, `nuc8-network-health`, `nuc8-hardware-health`) — 3 CR
> с инлайн JSON в `k8s/monitoring/grafana-dashboards/custom.yaml` (скрипты
> `import-dashboard.sh` и `*-dashboard.json` удалены); дашборды `dev-raspisatr`
> остаются в репозитории raspisatr и переводятся на `GrafanaDashboard` CR там.
> Маршруты `grafana`/`grafana-external` смотрят на `grafana-service:3000`;
> Argo CD Application `grafana` (`apps/grafana/application.yaml`); старый PVC
> `storage-grafana-0` оставлен как точка отката.

> **Бэкапы БД IdP в MinIO (01.01.2027, change `keycloak-db-backup-s3`):**
> в namespace `backup` развёрнут MinIO (community fork `pgsty/minio`
> `RELEASE.2026-08-04T00-00-00Z`, Deployment 1 реплика на `nuc2`, PVC
> `minio-data` 10Gi `topolvm-thin`, LB-IP `192.168.88.215`: S3 API `9000`,
> консоль `9001`); бакет `keycloak-db` создан, секреты `backup/minio-root` и
> `keycloak/keycloak-db-backup` — вне git. У `Cluster keycloak-db` включён
> `spec.backup.barmanObjectStore` (endpoint `http://minio.backup.svc.cluster.local:9000`,
> `s3://keycloak-db/`, retention `30d`) и `ScheduledBackup keycloak-db-daily`
> (cron `0 0 0 * * *`, ежедневно 00:00; в CNPG 1.31.0 расписание задаётся
> отдельным CRD `ScheduledBackup`; заменено change `keycloak-db-backup-plugin` —
> CNPG-I плагин Barman Cloud, см. блок ниже). Тестовые `Backup` — `completed`, WAL
> `pg_switch_wal()` архивируется; поды БД не перезапускались. Runbook и
> восстановление — [`../k8s/backup/README.md`](../k8s/backup/README.md),
> [`../k8s/keycloak/README.md`](../k8s/keycloak/README.md).

> **Бэкапы keycloak-db через CNPG-I плагин Barman Cloud (01.01.2027, change
> `keycloak-db-backup-plugin`):** в `cnpg-system` закреплён и обновлён
> helm-релиз `plugin-barman-cloud` 0.9.0 / app v0.16.0 (образы контроллера и
> sidecar — из приватного registry `192.168.88.210:5000/cloudnative-pg/` с
> тегами/дайджестами; чарт — в `/opt/offline/charts/` и офлайн-сборке;
> values — `k8s/databases/plugin-barman-cloud/values.yaml`). У
> `Cluster keycloak-db` удалён deprecated `spec.backup.barmanObjectStore`:
> добавлены `ObjectStore keycloak-db-s3` (`s3://keycloak-db/`, retention `30d`,
> без сжатия) и `spec.plugins` (`barman-cloud.cloudnative-pg.io`,
> `isWALArchiver: true`, `parameters: {barmanObjectName: keycloak-db-s3,
> serverName: keycloak-db}`); `ScheduledBackup keycloak-db-daily` — `method:
> plugin`, cron `0 0 0 * * *` без изменений. Поды `keycloak-db-1`/`keycloak-db-2`
> пересозданы с init-сайдкаром `plugin-barman-cloud` (`2/2 Running`,
> `currentPrimary=keycloak-db-2`); условия `Ready=True`,
> `ContinuousArchiving=True`, `LastBackupSucceeded=True`; `Backup
> keycloak-db-plugin-test` (`method: plugin`) — `completed`, WAL архивируется
> плагином в тот же префикс `keycloak-db/{base,wals}/…` (старые объекты на
> месте); CNPG 1.32.0 на 01.01.2027 не выпущен — апгрейд оператора отдельным
> change. Runbook — [`../k8s/databases/README.md`](../k8s/databases/README.md),
> [`../k8s/backup/README.md`](../k8s/backup/README.md).

> **Бэкапы keycloak-db во внешнем S3 (01.01.2027, change
> `keycloak-db-backup-external-s3`):** `ObjectStore keycloak-db-s3` переведён
> с MinIO на внешний S3-совместимый бакет — тот же, что у
> `dev-raspisatr/raspisatr-db`: `endpointURL: ${ENDPOINT_URL}`,
> `destinationPath: ${DESTINATION_PATH}` (placeholders; фактические значения —
> в Secret `keycloak/keycloak-db-backup-s3`, ключи
> `ENDPOINT_URL`/`DESTINATION_PATH`, подставляются скриптом
> `k8s/keycloak/apply-db-cluster.sh`),
> `s3AddressingStyle: path`, `data`/`wal` compression `gzip`, retention `30d`;
> `serverName: keycloak-db` остаётся в `Cluster.spec.plugins[0].parameters` →
> объекты ложатся в `backups/keycloak-db/{base,wals}/…` (с
> `backups/raspisatr-db/…` не пересекается). Креды — Secret
> `keycloak/keycloak-db-backup-s3` (`ACCESS_KEY_ID`/`ACCESS_SECRET_KEY`/
> `REGION`, те же значения, что `dev-raspisatr/raspisatr-db-backup-s3`, вне
> git). Подмены PodSpec нет — поды БД не пересоздавались (`2/2 Running`,
> `restarts=0`); `Backup keycloak-db-s3-test` → `completed`, во внешнем S3 —
> `backups/keycloak-db/base/20270101T035304/{backup.info,data.tar.gz}`,
> `pg_switch_wal()` → `12/A000880` → WAL
> `backups/keycloak-db/wals/0000000900000012/00000009000000120000000A.gz`;
> негативный тест (испорченный `ACCESS_SECRET_KEY`) → `keycloak-db-s3-bad`
> `failed` (`rpc error: code = Unknown desc = exit status 1`), IdP discovery
> `200`, поды `Running` (`restarts=0`), затем секрет восстановлен побайтово,
> `keycloak-db-s3-ok` → `completed`. MinIO (namespace `backup`, LB-IP
> `192.168.88.215`) остаётся развёрнутым, но новые бэкапы не пишет — в нём
> старые копии `keycloak-db` (до `20270101T033655`) и резерв для отката.
> Runbook — [`../k8s/keycloak/README.md`](../k8s/keycloak/README.md),
> [`../k8s/backup/README.md`](../k8s/backup/README.md).

### Что развёрнуто в кластере (проверено 02.12.2026, доступы — 15.12.2026, Kubernetes — 19.12.2026, приватная сеть — 20.12.2026, Valkey — 23.12.2026, Alertmanager LAN — 20.12.2026, Hubble — 21.12.2026, GitOps (Argo CD) — 21.12.2026, Grafana SSO — 24.12.2026, бэкапы БД — 01.01.2027, плагин Barman Cloud — 01.01.2027, внешний S3 для бэкапов — 01.01.2027, PVC keycloak-db 5Gi и ObjectStore вне Argo CD — 01.01.2027)

| Компонент | Фактическое состояние |
| --- | --- |
| Ноды / etcd | 3× `Ready control-plane` (v1.36.8, containerd 2.4.2); etcd — 3 участника, все `started` |
| Kubelet (резервы и вытеснение) | `kube-system/kubelet-config` и `/var/lib/kubelet/config.yaml` на всех трёх нодах (пересмотрено 21.12.2026 после eviction loop на `nuc3`): `systemReserved` (`250m`/`256Mi`/`1Gi`), `kubeReserved` (`500m`/`256Mi`/`1Gi`), `evictionHard` (`memory.available: 200Mi`, `nodefs.available: 10%`, `imagefs.available: 15%`), `evictionSoft` (`memory.available: 350Mi`, grace `1m`), `evictionPressureTransitionPeriod: 30s`; allocatable memory: `nuc1` `11418792Ki`, `nuc2` `15515076Ki`, `nuc3` `3217544Ki` (ёмкость `3946632Ki` − 512Mi резервов − 200Mi eviction); `kubepods.slice/memory.max` на `nuc3` `3504480256` байт; мониторинговые DaemonSet `prometheus-node-exporter`/`otel-agent-collector` — `priorityClassName: high-priority`; изменения — `k8s/kubelet-resources/` (`patch-kubelet-config.py`, `apply-node-config.sh`), changes `nuc3-node-memory-resilience` и `nuc3-memory-rebalance-and-alerts` — [`../k8s/kubelet-resources/README.md`](../k8s/kubelet-resources/README.md) |
| Внутренняя сеть кластера | `10.10.200.0/24` на `eno1` (`nuc1` `.11`, `nuc2` `.12`, `nuc3` `.13`): статика без DHCP/шлюза/DNS, `IPv4Forwarding=yes` (поды достигают `InternalIP` других нод); Node `InternalIP`, etcd peer/client, `kube-apiserver --advertise-address`, kubelet `--node-ip` и overlay Cilium — на приватной сети; Wi-Fi — единственный uplink (LAN/VIP/BGP/LB) — [`../k8s/private-network/README.md`](../k8s/private-network/README.md) |
| Cilium | 1.20.5 (`kubeProxyReplacement=true`), агент по поду на каждой ноде; `cilium-operator` — 2 реплики на разных нодах (active/standby через leader election), PDB `minAvailable: 1`, `system-cluster-critical`, requests `100m/128Mi`, limits `500m/256Mi` — change `cilium-operator-ha` |
| BGP / LB IPAM | CRD применены, пул `lab-pool` (41 IP); BGP-сессии `192.168.88.1` на всех трёх нодах — `established` (router-id/localAddress закреплены на LAN-адресах через `CiliumBGPNodeConfigOverride`, next-hop `/32` — `192.168.88.11–13`), на MikroTik — 3× `ESTABLISHED`; L2-анонсы (`l2announcements.enabled` + `CiliumL2AnnouncementPolicy lab-l2`, интерфейсы `^wl`) — ARP на LB-IP отвечает лидер (lease `cilium-l2announce-…`) |
| kube-vip | static pod на всех трёх нодах (`kube-vip-nuc1/2/3` `Running`); ресурсы `requests: cpu 20m, memory 64Mi` / `limits: cpu 200m, memory 128Mi` (QoS `Burstable`), `priorityClassName: system-node-critical` (`2000001000`) — change `kube-vip-priority-resources`; после патч-апгрейда 19.12.2026 лидер был `nuc3`, при миграции приватной сети 20.12.2026 VIP штатно переехал на `nuc1` (при раскатке манифеста 20.12.2026 — на `nuc2`). **Дефект `nuc3` снят (19.12.2026):** `vip_interface` на `nuc3` = `wlo1` (совпадает с интерфейсом ноды), на `nuc1`/`nuc2` — `wlp0s20f3`. Тест 02.12.2026 (выключен `nuc1`) VIP не переехал: одновременно пропал `nuc3`, etcd остался без кворума — разбор в README kube-vip; повторять тест только с одной выключенной нодой |
| TopoLVM | 0.43.0: DaemonSet'ы `lvmd` и `node` — по одному на каждой ноде (`nuc1`/`nuc2`/`nuc3`, toleration `dedicated=blocked:NoSchedule` на `nuc3`), контроллер — 2 реплики на `nuc1`/`nuc2` (проверено 23.12.2026; change `topolvm-nuc3-taint-toleration`) — [`../k8s/storage/topolvm/README.md`](../k8s/storage/topolvm/README.md) |
| Metrics Server | установлен — `kubectl top nodes` работает (values и README — [`../k8s/metrics-server/README.md`](../k8s/metrics-server/README.md), Helm chart 3.14.0 / app 0.9.0) |
| IdP Keycloak (OIDC) | `keycloak` (Deployment, `codecentric/keycloakx` 7.4.0 / Keycloak 26.8.1) в `keycloak`, Service `keycloak-http` — LB-IP `192.168.88.211` (`sso.homelab.lan`, `bgp: advertise`), TLS от `homelab-ca`; realm `homelab` из [`../k8s/keycloak/realm-homelab.json`](../k8s/keycloak/realm-homelab.json); ресурсы `requests 250m/512Mi`, `limits cpu "4"`/`memory 2Gi`, `startupProbe` 30/15/5/3 (бюджет 75 с), `readinessProbe.timeoutSeconds: 5`, `nodeAffinity` `nuc1`/`nuc2` (под работает на `nuc1` или `nuc2`, не на `nuc3`) — change `nuc3-node-memory-resilience`; `/admin` только из приватных сетей (`CiliumClusterwideNetworkPolicy keycloak-admin-private-only`, публичным — `403`, change `idp-admin-console-private-ips`) — [`../k8s/keycloak/README.md`](../k8s/keycloak/README.md) |
| БД IdP (CNPG) | оператор `cnpg/cloudnative-pg` 0.30.0 (app 1.31.0) в `cnpg-system`; `Cluster keycloak-db` — 2 инстанса PostgreSQL 18.7-system-trixie на `nuc1`/`nuc2` (PVC **5Gi** `topolvm-thin-retain` — расширены 01.01.2027 с 1Gi, change `fix-keycloak-db-objectstore-storage`: 1Gi не вмещал `wal_keep_size 512MB` + запас WAL, `pg_rewind` падал с `No space left on device`; анти-аффинити, `nodeAffinity` `nuc1`/`nuc2`, синхронная репликация `number: 1`, автоматический primary) — change `nuc3-node-memory-resilience` — [`../k8s/databases/README.md`](../k8s/databases/README.md) |
| Бэкапы БД IdP (внешний S3 + CNPG-I плагин; MinIO — legacy) | `ObjectStore keycloak-db-s3` — внешний S3 (endpoint/бакет/префикс — из Secret `keycloak/keycloak-db-backup-s3`, ключи `ENDPOINT_URL`/`DESTINATION_PATH`, в git placeholders в отдельном шаблоне `k8s/keycloak/db-objectstore.yaml`, **вне include Argo CD Application `keycloak`** — change `fix-keycloak-db-objectstore-storage` (инцидент 01.01.2027: ручной `argocd app sync` применил placeholder'ы → `ContinuousArchiving=False`, переполнение PVC 1Gi на `keycloak-db-2`); префикс `backups/keycloak-db/`, path-style, `data`/`wal` compression `gzip`, `retentionPolicy: "30d"`, креды `ACCESS_KEY_ID`/`ACCESS_SECRET_KEY`/`REGION` — те же значения, что `dev-raspisatr/raspisatr-db-backup-s3`, вне git), применение — `k8s/keycloak/apply-db-cluster.sh`; CNPG-I плагин `barman-cloud.cloudnative-pg.io` — релиз `plugin-barman-cloud` 0.9.0 / app v0.16.0 в `cnpg-system` (образы из `192.168.88.210:5000/cloudnative-pg/` с дайджестами, cluster-wide); `Cluster keycloak-db`: `spec.plugins` (`barmanObjectName: keycloak-db-s3`, `serverName: keycloak-db`, `isWALArchiver: true`) + `ScheduledBackup keycloak-db-daily` (`0 0 0 * * *`, `method: plugin`), условия `ContinuousArchiving=True`/`LastBackupSucceeded=True`; в MinIO (`backup`: community fork `pgsty/minio` `RELEASE.2026-08-04T00-00-00Z@sha256:b6bfe723…`, 1 реплика на `nuc2`, PVC `minio-data` 10Gi `topolvm-thin`, Service LB `192.168.88.215` — порты `9000`/`9001`, `bgp: advertise`, бакет `keycloak-db`) — только старые копии (до `20270101T033655`), новые бэкапы туда не пишутся; секреты `backup/minio-root`/`keycloak/keycloak-db-backup`/`keycloak/keycloak-db-backup-s3` — вне git — changes `keycloak-db-backup-s3`, `keycloak-db-backup-plugin`, `keycloak-db-backup-external-s3` — [`../k8s/backup/README.md`](../k8s/backup/README.md), [`../k8s/databases/README.md`](../k8s/databases/README.md) |
| Публичный вход (public-gateway) | **Удалён 23.12.2026** (change `retire-public-gateway`): WAN-правила 443 удалены ранее (`close-public-ingress`), затем удалены HTTPRoute `keycloak-public`, ReferenceGrant `keycloak-http-public-gateway`, Gateway `public-gateway` + Service `.220`, Certificate/Secret `sso-homelab-rupreht-ru`, ClusterIssuer'ы `letsencrypt-prod`/`letsencrypt-staging`, namespace `public-gateway`, Argo CD Application `public-gateway`, каталоги `k8s/public-gateway` и `apps/public-gateway`, A-запись `sso.homelab.rupreht.ru` в Cloudflare (LB-IP `.220` освобождён; `ReferenceGrant keycloak-tls` не тронут); cert-manager v1.21.3 (ns `cert-manager`, 3 пода Running, Secret `cloudflare-api-token` и ACME-ключи) оставлен установленным; **публичный WAN-вход raspisatr** открыт 24.12.2026 (change `raspisatr-public-ingress`): MikroTik dst-nat/forward WAN :80/:443 → `192.168.88.214` (`mikrotik/public-ingress-raspisatr.rsc`), Cloudflare wildcard A `*.homelab.rupreht.ru` → WAN-IP (DNS only), wildcard-сертификат Let's Encrypt (`*.homelab.rupreht.ru`), wildcard-listener'ы Gateway с 301 HTTP → HTTPS; Keycloak и остальной кластер из WAN недоступны |
| Dev-стенд raspisatr | `dev-raspisatr`: CNPG `raspisatr-db` (2 инстанса), Valkey (2 пода: `primary`+`replica`, operator failover без Sentinel/HAProxy, change `valkey-ha-standalone-replicas`), api/webui/dialog-service/ops, HTTPRoute'ы `raspisatr-webui`/`raspisatr-api` на публичном Gateway `public-gateway` (ns `gateway-system`, LB-IP `192.168.88.214`, `raspisatr.homelab.rupreht.ru`, HTTP :80 → HTTPS 301, Application `gateway-api`), TLS — Let's Encrypt (cert-manager DNS-01 Cloudflare: `ClusterIssuer letsencrypt-prod` + `Certificate raspisatr-tls` в `gateway-system`, автопродление; fallback — `homelab-ca`), Argo CD Application `raspisatr` — change `raspisatr-letsencrypt-tls`; **публичный WAN-вход** с 24.12.2026 (change `raspisatr-public-ingress`): MikroTik WAN :80/:443 → `.214` (`mikrotik/public-ingress-raspisatr.rsc`), Cloudflare DNS only — A `raspisatr.homelab.rupreht.ru` и wildcard A `*.homelab.rupreht.ru` → WAN-IP, wildcard-сертификат Let's Encrypt (`Certificate raspisatr-tls`, SAN `*.homelab.rupreht.ru`), listener'ы `http|https-homelab-rupreht` (`*.homelab.rupreht.ru`) с 301 HTTP → HTTPS; с 24.12.2026 там же публично sso и grafana (change `open-external-grafana-sso`); наружу только пути webui/api (raspisatr) и `/realms/...`+Grafana, прочие хосты — 404; будущие `raspisatr-tg`/`raspisatr-max` покрыты wildcard'ом (нужен только HTTPRoute); образы — тег `v0.9.0-29-g9ae3535` (статика без Bulma, `auth.css` инлайном, gzip/ETag/`Cache-Control` в самом `webui` — change `webui-static-delivery` в `raspisatr` и `raspisatr-webui-own-static-headers`), `api`/`dialog-service` без sidecar-прокси (слушатели на pod-IP, пробы `/healthz`/`/livez`), периметр — 4 `CiliumNetworkPolicy` (`k8s/raspisatr/network-policy.yaml`), sidecar остался только у `webui` до app-change в `raspisatr` (change `remove-raspisatr-sidecar-proxy`), там же gzip HTML документов (change `raspisatr-static-delivery` — первая заплатка: `bulma.min.css` 678 121 → 67 855 B) — [`../k8s/raspisatr/README.md`](../k8s/raspisatr/README.md), [`../k8s/gateway-api/README.md`](../k8s/gateway-api/README.md) |
| Публичный Kubernetes API (`192.168.88.2:6443`) | **WAN-доступ закрыт 23.12.2026**: правила MikroTik `kube api 6443 -> vip .2` и `kube api forward 6443` удалены (`mikrotik/close-public-ingress.rsc`, create-скрипт удалён из git; в плане снятие значилось 21.12.2026); из `apiServer.certSANs` в `kubeadm-config` и из `apiserver.crt` на всех трёх нодах удалён публичный DNS SAN, добавлен `IP:127.0.0.1`; `kubelet.conf`/`scheduler.conf`/`controller-manager.conf` переведены на `https://127.0.0.1:6443` (резервные копии — `/var/backups/cp-loopback-*`); публичное имя API выведено из использования (DNS-запись Cloudflare удалена 25.12.2026) |
| Доступ разработчиков (OIDC + аудит) | structured authentication API-сервера (`/etc/kubernetes/oidc/authentication-config.yaml`) и аудит `Metadata` (`/var/log/kubernetes/audit/audit.log`, ротация 100 MiB×10×30d) на всех трёх control-plane нодах; `kubeadm-config` обновлён (`apiServer.extraArgs/extraVolumes`); RBAC — `k8s-admins` → `cluster-admin`, `k8s-dev-<логин>` → `edit` в `dev-<логин>` (`k8s/access/tenant.sh`); шаблон kubeconfig с `kubelogin` — [`../k8s/access/README.md`](../k8s/access/README.md); SSO Grafana (клиент `grafana`, группа `grafana-users` → Viewer, `k8s-admins` → Admin, change `grafana-sso-keycloak`) |
| Наблюдаемость (Observability) | `monitoring`: **VictoriaMetrics** (оператор 0.76.0 / чарт `victoria-metrics-operator` 0.69.0, VictoriaMetrics v1.158.0): `VMCluster` `metrics` — 2× vmstorage по 10Gi на `nuc1`/`nuc2` (`nodeAffinity` `nuc1`/`nuc2`, `replicationFactor: 2`, retention 15d; change `nuc3-node-memory-resilience`), 2× vminsert (`rollingUpdate.maxUnavailable: 1`)/vmselect на `nuc1`/`nuc2` (`vmselect` CPU `requests 200m`/`limits 2000m`, 2 CPU → `GOMAXPROCS=2`, дефолтный `-search.maxConcurrentRequests=4`); `VMAgent` `scraper` ×2 (scrape 30s, `release: monitoring`), `VMAlert` `ruler` ×2 (evaluation 30s, CPU `requests 100m`/`limits 1000m`, правила `PrometheusRule` → `VMRule`, notifier → Alertmanager), `dedup.minScrapeInterval: 30s`; `kube-prometheus-stack` 96.8.1 / app v0.96.0 без Prometheus (`prometheus.enabled: false`: Grafana 13.4.0 — 1Gi `nuc2`, Alertmanager v0.35.1 — **2 реплики** PVC 1Gi `nuc1`/`nuc2`, node-exporter ×3, kube-state-metrics v2.21.0, prometheus-operator v0.96.0, CRD `ServiceMonitor`/`PrometheusRule`); Loki 7.7.0 / 3.6.20 (single-binary, 10Gi `nuc2`, retention 168h); Tempo 3.2.2 / 3.1.2 (monolithic, 10Gi `nuc2` — перенесён с `nuc3` change `nuc3-node-memory-resilience`, retention 168h); OpenTelemetry Operator 0.132.0 / 0.165.0 + Collector contrib (`otel-agent` DaemonSet ×3, `otel-gateway` OTLP gRPC 4317 → `remote_write` в `vminsert-metrics`, `logs` → Loki (с меткой `namespace="otlp-direct"` для OTLP-логов, присланных приложениями напрямую без `namespace`; change `fix-otel-logs-loki-label-fallback`), `traces` → Tempo; ingress в gateway ограничен `CiliumNetworkPolicy` `monitoring/otel-gateway-ingress`: `4317` от любого пода, `8888` только из `monitoring`/host — change `otel-gateway-ingress-policy`); Grafana — `https://grafana.homelab.lan` (вход через Keycloak OIDC: `k8s-admins` → Admin, `grafana-users` → Viewer, локальный `admin` — break-glass; change `grafana-sso-keycloak`) и Alertmanager UI/API — `https://alertmanager.homelab.lan` на одном LB-IP `.212` (единый Cilium Gateway `monitoring-gateway`, SNI/Host, TLS `homelab-ca`, только LAN), datasource Prometheus → `vmselect-metrics:8481/select/0/prometheus` (`defaultDatasourceScrapeInterval: 30s`); metrics-server подключён ServiceMonitor'ом; доставка алертов в Telegram через под-выход `tg-egress` (namespace `tg-egress`; `telegram_configs` с `api_url: https://api.telegram.org` и `http_config.proxy_url: http://tg-egress.tg-egress.svc.cluster.local:1080`, receiver `alerts`, `Watchdog` → `null`; секрет `alertmanager-telegram` вне git; change `alertmanager-telegram-tg-egress`), алерты также видны в UI/API Alertmanager и Grafana; мониторинг kube-proxy отключён (`kubeProxy.enabled: false`); метрики control-plane (`kube-scheduler`/`kube-controller-manager`/`etcd`) слушают `0.0.0.0` (`10257`/`10259`/`2381`) — скрейп без ошибок, алертов `kube-system` нет (20.12.2026); дублирующий `lens-metrics` удалён; старый PVC Prometheus 15Gi удалён при отключении Prometheus (ownerRef); **Hubble** (Cilium 1.20.5): `hubble-relay` ×2 (`nuc1`/`nuc2`, PDB), `hubble-ui` ×1, метрики `hubble_*` (ServiceMonitor'ы `release=monitoring`), правила `hubble.rules` (5 `warning`), 4 дашборда Hubble, UI — LAN `https://hubble.homelab.lan` на `.212`; правила памяти нод `node-memory.rules` (`node-memory-alerts.yaml`: `NodeMemoryAvailableLow`, `NodePodFailed`, `MonitoringDaemonSetDegraded`; `KubeNodePressure` 2m/warning и `KubeNodeEviction` 1m/warning через `customRules`) и `priorityClassName: high-priority` у `node-exporter`/`otel-agent` — change `nuc3-memory-rebalance-and-alerts`; **аппаратный мониторинг нод** (change `monitor-nuc-hardware-metrics`): `smartctl-exporter` DaemonSet ×3 (образ `prometheuscommunity/smartctl-exporter:v0.15.0`, privileged + `runAsUser: 0`, хост-пути `/dev`,`/sys`,`/run/udev`, толерация на taint `dedicated=blocked` для `nuc3`, CPU `requests 50m`/`limits 1000m` — change `fix-smartctl-exporter-throttling`) + ServiceMonitor `smartctl-exporter` (S.M.A.R.T.: `smartctl_device_temperature{temperature_type="current"}`, `available_spare`, `percentage_used`, `media_errors`, `smart_status`); правила `hw-monitoring.rules` (`hw-cpu.rules`/`hw-fan.rules`/`hw-smart.rules`: `CpuTemperatureCritical/Warning`, `CpuPkgTemperatureCritical`, `NucFanStopped`, `DiskTemperatureCritical/Warning`, `SmartStatusFailed`, `SmartAvailableSpareLow`, `SmartPercentageUsedHigh`, `SmartMediaErrors`, `SmartUncorrectableErrors`, `SmartctlExporterDown`) и Grafana-дашборд «Hardware Health (NUC8)» (чистый JSON `hw-dashboard.json`,
импорт через HTTP API `import-dashboard.sh`); **сеть, питание и Wi-Fi-телеметрия** (change `network-and-power-monitoring`): `network-monitoring.rules` (`network-interface.rules`/`network-stack.rules`/`network-wifi.rules`/`network-cilium.rules`: ошибки/дропы внешних интерфейсов `eno1`/`wl*`, NIC-счётчики CRC/missed/aborted, BQL stall, softnet dropped/squeezed/backlog, conntrack > 80%, TCP retrans > 5%, Wi-Fi сигнал < -75 dBm/ретраи/beacon, `CiliumDropRateHigh`; 18 `warning`), дашборд «Network Health (NUC8)» (uid `nuc8-network-health`), sidecar `textfile-collector` (busybox 1.38.0, цикл 30s, CPU `requests 10m`/`limits 1000m` — change `fix-monitoring-load-and-cpu-limits`) в поде node-exporter → `node_wifi_*`/`node_netdev_*` (`k8s/monitoring/node-textfile-collector.yaml`), RAPL `node_rapl_*_joules_total` через `permissionInitContainer.fixes.rapl` чарта, метрики `cilium-agent` :9962 (`prometheus.enabled` + ServiceMonitor `release=monitoring`), панели RAPL в дашборде «Hardware Health (NUC8)»; **BGP** (change `bgp-monitoring`): `bgp-monitoring.rules` (`bgp.rules`: `CiliumBGPSessionDown` critical 2m, `CiliumBGPNoAdvertisedRoutes` 10m, `CiliumBGPReconcileSlow` 15m, `CiliumBGPMetricsAbsent` 30m; сессии `nuc1`/`nuc2`/`nuc3` → MikroTik AS64512, 5 анонсов LB-IP на ноду) и дашборд «BGP (Cilium)» (uid `nuc8-bgp`); `import-dashboard.sh` импортирует все `*-dashboard.json` каталога) — [`../k8s/hw-monitoring/README.md`](../k8s/hw-monitoring/README.md) — [`../k8s/monitoring/README.md`](../k8s/monitoring/README.md), [`../k8s/cilium/README.md`](../k8s/cilium/README.md) |
| GitOps (Argo CD) | Argo CD `v3.6.7` (образ поверх чарта `argo-cd` 10.20.12 / appVersion `v3.6.6`) в `argocd`: `argocd-application-controller` ×1, `argocd-repo-server` ×1, `argocd-server` ×1, `argocd-redis` ×1, `argocd-applicationset-controller` ×1 — все на `nuc2`, `medium-priority`, requests ≈ `600m`/`768Mi`; OIDC через Keycloak (клиент `argocd`, `g, k8s-admins, role:admin`), локальный admin — break-glass; LAN-вход `https://argocd.homelab.lan` на LB-IP `192.168.88.213` (Cilium Gateway `argocd-gateway`, TLS `homelab-ca`, только LAN); `AppProject homelab` + app-of-apps `apps/`: Applications `homelab-root`, `monitoring-gateway`, `victoriametrics`, `keycloak`, `registry`, `argo-rollouts` (контроллер Argo Rollouts v1.11.0 + CRD в `argo-rollouts`, change `argo-rollouts`; `public-gateway` удалён 23.12.2026) — синхронизация ручная (без `selfHeal`/`prune`), drift-детект `Synced`/`OutOfSync`; метрики — ServiceMonitor'ы `release=monitoring`, алерты `argocd.rules` (`ArgoCDAppOutOfSync`/`ArgoCDAppUnhealthy`/`ArgoCDComponentDown`) — [`../k8s/argocd/README.md`](../k8s/argocd/README.md), [`../apps/`](../apps/) |
| ingress-nginx | не установлен |
| Valkey (самообслуживание + HA) | оператор hyperspike/valkey-operator (чарт `valkey-operator` 0.7.0 / app `v0.7.0`, ns `valkey-operator-system`, **2 реплики** с leader election, `nuc1`/`nuc2`, cluster-wide, `monitoring.release=monitoring`) — платформенного инстанса нет: команды создают `Valkey`/`ValkeyUser` в своём namespace (`edit` включает aggregated `ClusterRole valkey-editor`); примеры `k8s/valkey/examples/valkey.yaml` (одиночный `standalone`) и `valkey-ha.yaml` (`standalone: true`, `replicas: 1` — primary+реплика, operator-driven failover без Sentinel/HAProxy: метки `hyperspike.io/role`, `Service valkey`→primary, `valkey-replicas`→реплики; проверен в `dev-demo` 24.12.2026 — плановый failover 9 с, аварийный promote через 12 с, пересоздание CR с сохранением PVC/данных) и удалён; `dev-raspisatr/valkey` — HA (2 пода, PVC `valkey-data-valkey-0/-1` 1Gi `topolvm-thin-retain`, `rdb+aof`, `release=monitoring`); образы — `192.168.88.210:5000/hyperspike/{valkey-operator:v0.7.0,valkey:9.2.1,valkey-sidecar:v0.0.51}` — [`../k8s/valkey/README.md`](../k8s/valkey/README.md) |

## Ключевые решения

| Параметр | Значение |
| --- | --- |
| ОС | Debian 13.8 (trixie), amd64 netinst |
| Kubernetes | v1.36.8 (kubeadm; Cilium 1.20.5 тестируется с 1.33–1.36) — [`versions.md`](versions.md) |
| Дистрибутив k8s | kubeadm (vanilla) |
| Топология | control-plane + worker на всех нодах; 3 ноды, etcd-кворум 2/3 (переживает потерю одной) |
| Runtime | containerd.io 2.4.2 (версия пиннится `apt-mark hold`) |
| HA control-plane | kube-vip v1.3.2 (VIP `192.168.88.2`, ARP + leader election) — [`../k8s/kube-vip/README.md`](../k8s/kube-vip/README.md) |
| CNI | Cilium 1.20.5, `kubeProxyReplacement=true` |
| LB | Cilium LB IPAM + BGP Control Plane; L2-анонсы (ARP) — для клиентов из LAN `192.168.88.0/24` |
| Pod / Service CIDR | `10.42.0.0/16` / `10.96.0.0/12` |
| BGP | Cilium (ASN 64513) ↔ MikroTik (ASN 64512), eBGP |
| Внутренняя сеть кластера | Приватная сеть `10.10.200.0/24` на `eno1` (`nuc1` `.11`, `nuc2` `.12`, `nuc3` `.13`): статика без DHCP/шлюза/DNS, `IPv4Forwarding=yes` (трафик подов к `InternalIP` других нод); Wi-Fi (`wlp0s20f3`/`wlo1`) — единственный uplink: LAN, VIP, BGP, LB-IP, L2-анонсы — [`../k8s/private-network/README.md`](../k8s/private-network/README.md) |
| Ingress / L7 | Cilium Gateway API v1.6.3 (`GatewayClass cilium`, `parametersRef` → `CiliumGatewayClassConfig cilium-homelab` в `kube-system`: `httpOptions.grpcWebTranslation.enabled: false` — gRPC-web проксируется без трансляции Envoy, нужен для CLI `argocd`; CRD — в офлайн-наборе preseed) — [`../k8s/gateway-api/README.md`](../k8s/gateway-api/README.md), [`../k8s/cilium/README.md`](../k8s/cilium/README.md); ingress-nginx — по необходимости |
| CSI | TopoLVM 0.43.0 (Storage на LVM) — локальные тома в thin-pool `nuc-vg/topolvm_thinpool`; репликации нет (том живёт на одной ноде) — [`../k8s/storage/topolvm/README.md`](../k8s/storage/topolvm/README.md) |
| PriorityClass | `high-priority` (2000000) / `medium-priority` (1005000) / `low-priority` (1000000); `high-priority` ограничен `ResourceQuota` + `ValidatingAdmissionPolicy` — [`../k8s/priority-classes/README.md`](../k8s/priority-classes/README.md) |
| LVM VG под хранилище | `nuc-vg` — **одинаковое имя на всех нодах** (на него ссылается `lvmd.deviceClasses`) |
| Observability | metrics-server 0.9.0 (Helm chart 3.14.0) — `kubectl top`/HPA; VictoriaMetrics Operator 0.76.0 / VM v1.158.0 (VMCluster RF=2, VMAgent, VMAlert), kube-prometheus-stack 96.8.1 (Grafana/Alertmanager ×2/CRD/экспортёры, Prometheus отключён; доставка алертов в Telegram через под-выход `tg-egress` (namespace `tg-egress`)), Loki 7.7.0 (логи), Tempo 3.2.2 / 3.1.2 (трейсы), OpenTelemetry Collector (OTLP gRPC 4317, filelog); **Hubble** (Cilium 1.20.5): relay ×2/UI ×1, метрики `hubble_*`, алерты `hubble.rules`, 4 дашборда; Grafana — LAN `https://grafana.homelab.lan` (вход через Keycloak, роли `k8s-admins`/`grafana-users`, локальный admin — break-glass), Alertmanager UI — LAN `https://alertmanager.homelab.lan`, Hubble UI — LAN `https://hubble.homelab.lan` (общий LB-IP `.212`, единый Gateway `monitoring-gateway`), WAN не публикуется — [`../k8s/monitoring/README.md`](../k8s/monitoring/README.md) |
| Доступ разработчиков | OIDC-вход через IdP Keycloak (`https://sso.homelab.lan`, realm `homelab`), аудит API-сервера `Metadata`, RBAC по группам IdP, тенант — `k8s/access/tenant.sh` — [`../k8s/access/README.md`](../k8s/access/README.md) |

## IP-план

| Компонент | Адрес / значение |
| --- | --- |
| LAN | `192.168.88.0/24` |
| MikroTik (шлюз) | `192.168.88.1`, ASN 64512 |
| VIP API server (kube-vip) | `192.168.88.2` |
| NUC-1 / NUC-2 / NUC-3 (LAN, Wi-Fi) | `192.168.88.11` / `.12` / `.13` (все три в кластере) |
| Приватная сеть кластера (`eno1`) | `10.10.200.0/24`: `nuc1` `10.10.200.11`, `nuc2` `10.10.200.12`, `nuc3` `10.10.200.13` (без шлюза/DNS/DHCP; Wi-Fi — единственный uplink) |
| ASN нод (общий) | ASN 64513 |
| Pod CIDR | `10.42.0.0/16` |
| Service CIDR | `10.96.0.0/12` |
| LB-пул Cilium | `192.168.88.200–240` |
| IdP Keycloak (`sso.homelab.lan`) | `192.168.88.211` (Service LB `keycloak-http`, аннотация `lbipam.cilium.io/ips`, `bgp: advertise`; DNS A-запись на MikroTik — `mikrotik/dns-static.rsc`) |
| Public Gateway (`.220`, удалён 23.12.2026) | `192.168.88.220` освобождён (Gateway `public-gateway`, HTTPRoute `keycloak-public`, Certificate и DNS-запись удалены, change `retire-public-gateway`); адрес возвращён в LB-пул `.200–240`; новый публичный Gateway — `public-gateway` на `.214` (`gateway-api`) |
| Grafana, Alertmanager и Hubble UI (`grafana.homelab.lan`, `alertmanager.homelab.lan`, `hubble.homelab.lan`) | `192.168.88.212` (единый Cilium Gateway `monitoring-gateway`, аннотация `lbipam.cilium.io/ips`, `bgp: advertise`, маршрутизация по hostname/SNI, отдельные TLS-сертификаты `grafana-tls`/`alertmanager-tls`/`hubble-tls` от `homelab-ca`; DNS A-записи на MikroTik — `mikrotik/dns-static-grafana.rsc`, `mikrotik/dns-static-alertmanager.rsc`, `mikrotik/dns-static-hubble.rsc`; только LAN, в WAN не публикуется) |
| Argo CD (`argocd.homelab.lan`) | `192.168.88.213` (Cilium Gateway `argocd-gateway`, аннотация `lbipam.cilium.io/ips`, `bgp: advertise`, TLS `argocd-tls` от `homelab-ca`; DNS A-запись на MikroTik — `mikrotik/dns-static-argocd.rsc`; только LAN, в WAN не публикуется) |
| MinIO — S3-хранилище старых копий бэкапов БД IdP (legacy) | `192.168.88.215` (Service `backup/minio`, LoadBalancer, аннотация `lbipam.cilium.io/ips`, `bgp: advertise`; порты `9000` S3 API и `9001` консоль; только LAN, TLS не используется; внутренний endpoint — `http://minio.backup.svc.cluster.local:9000`; новые бэкапы `keycloak-db` — во внешнем S3, change `keycloak-db-backup-external-s3`) |
| Публичный Kubernetes API (`192.168.88.2:6443`) | WAN-доступ закрыт 23.12.2026: правила dst-nat/forward WAN:6443 → VIP `192.168.88.2:6443` удалены (`mikrotik/close-public-ingress.rsc`); публичное имя API выведено из использования; новых LB-IP нет |
| Публичные хосты `*.homelab.rupreht.ru` (raspisatr, sso, grafana) | `192.168.88.214` — Cilium Gateway `public-gateway` (ns `gateway-system`, бывший `raspisatr-gateway`, Application `gateway-api`: `k8s/gateway-api/public-gateway.yaml`, `lbipam.cilium.io/ips`, `bgp: advertise`; TLS Let's Encrypt через cert-manager DNS-01 Cloudflare — `ClusterIssuer letsencrypt-prod` + `Certificate raspisatr-tls` в `k8s/gateway-api/tls/letsencrypt.yaml`, автопродление; **публичный WAN-вход** с 24.12.2026: MikroTik :80/:443 → `.214` (`mikrotik/public-ingress-raspisatr.rsc`), Cloudflare DNS only (A `raspisatr` и wildcard `*.homelab.rupreht.ru` → WAN-IP), wildcard-сертификат Let's Encrypt (`*.homelab.rupreht.ru`); LAN DNS MikroTik: `dns-static-raspisatr.rsc`, `dns-static-sso.rsc`, `dns-static-grafana-public.rsc` → `.214`; публикуются raspisatr, sso (IdP, `/admin` закрыт снаружи) и grafana (`/admin*` закрыт снаружи), change `open-external-grafana-sso`) |
| Динамический DHCP | `192.168.88.100–199` |

## Публичный вход (public-gateway) — удалён 23.12.2026

Публичный WAN-вход IdP `sso.homelab.rupreht.ru` и сами объекты `public-gateway`
удалены по решению оператора: правила MikroTik 443 удалены (`close-public-ingress`),
затем удалены HTTPRoute `keycloak-public`, ReferenceGrant
`keycloak-http-public-gateway` (ns `keycloak`; `keycloak-tls` остался), Gateway
`public-gateway` + Service `cilium-gateway-public-gateway`, Certificate/Secret
`sso-homelab-rupreht-ru`, ClusterIssuer'ы `letsencrypt-prod`/`letsencrypt-staging`,
namespace `public-gateway` и Argo CD Application `public-gateway`; LB-IP `.220`
освобождён; A-запись `sso.homelab.rupreht.ru` удалена из Cloudflare. В git также
удалены `k8s/public-gateway/` и `apps/public-gateway/`.

- cert-manager v1.21.3 (ns `cert-manager`, 3 пода Running) и его Secret'ы
  (`cloudflare-api-token`, ACME-ключи) оставлены установленными — на будущее.
- Keycloak возвращён к фиксированному `--hostname=https://sso.homelab.lan`
  (`k8s/keycloak/deployment.yaml`): единственный вход — LAN через `.211`
  (`keycloak-gateway`), discovery отдаёт `issuer=https://sso.homelab.lan/realms/homelab`.
- LAN-доступы `sso.homelab.lan`, `argocd.homelab.lan` (`.213`), мониторинг
  (`.212`) и VIP API `192.168.88.2:6443` не менялись.

## Публичный WAN-вход (24.12.2026)

С 24.12.2026 из интернета доступны raspisatr, IdP `sso.homelab.rupreht.ru` и
Grafana `grafana.homelab.rupreht.ru` на wildcard-зоне `*.homelab.rupreht.ru`
(changes `raspisatr-public-ingress`, `open-external-grafana-sso`):

```
внешний клиент ──▶ https://{raspisatr,sso,grafana}.homelab.rupreht.ru (92.54.127.201)
                     │ MikroTik WAN:80/443 — dst-nat + forward accept → 192.168.88.214
                     ▼
Cilium Gateway public-gateway (ns gateway-system, Gateway API app, listener'ы *.homelab.rupreht.ru)
  :80  → HTTPRoute public-http-redirect → 301 https://…:443/…
  :443 → TLS Let's Encrypt (*.homelab.rupreht.ru) →
         raspisatr.homelab.rupreht.ru: /app*, /static*, /calendar/*, /arrival/*, /cancel/*, /media/*
         sso.homelab.rupreht.ru:       / (OIDC /realms/..., /admin снаружи → 403)
         grafana.homelab.rupreht.ru:   / (Grafana UI, /admin* снаружи → 403)
  прочие хосты зоны и /internal/*, /healthz, /metrics → 404
```

- Gateway `public-gateway` принадлежит Application `gateway-api`
  (`k8s/gateway-api/public-gateway.yaml`, `k8s/gateway-api/tls/letsencrypt.yaml`);
  HTTPRoute'ы — в namespace приложений (`dev-raspisatr`, `keycloak`, `monitoring`).
- LAN DNS MikroTik: публичные имена → `.214` (`dns-static-raspisatr.rsc`,
  `dns-static-sso.rsc`, `dns-static-grafana-public.rsc`), чтобы ноды/поды/клиенты
  не уходили на WAN-IP (hairpin не работает).

- MikroTik: `mikrotik/public-ingress-raspisatr.rsc` (2 dst-nat + 2 forward accept
  только для `.214` :80/:443; 6443 и прочие LB-IP закрыты); `wanIp` — placeholder.
- Cloudflare DNS (зона `rupreht.ru`, DNS only `proxied=false`): A
  `raspisatr.homelab.rupreht.ru` и wildcard A `*.homelab.rupreht.ru` → WAN-IP.
- TLS — `Certificate raspisatr-tls` (SAN `*.homelab.rupreht.ru`, DNS-01, LE prod,
  автопродление); LAN DNS `mikrotik/dns-static-raspisatr.rsc` → `.214` не меняется.
- Из LAN хайрпин на WAN-IP не работает (`in-interface=ether1`) — внешние проверки
  проводятся с внешнего хоста (подтверждено 24.12.2026: `https /app/login` → 200,
  `http /app/login` → 301, `https://foo.homelab.rupreht.ru/` → 404, WAN:6443 timeout).
- Runbook, откат — [`../k8s/raspisatr/README.md`](../k8s/raspisatr/README.md),
  [`../mikrotik/README.md`](../mikrotik/README.md).

## Этапы

### Фаза 0 — MikroTik

- Статические DHCP-leases нод + исключение `.2` и `.200–240` из DHCP → `mikrotik/dhcp-reservations.rsc`.
- BGP-инстанс и eBGP-пиры к нодам → `mikrotik/bgp.rsc` (запускать после старта кластера;
  все три пира — `nuc1`/`nuc2`/`nuc3` — активны, на роутере 3× `ESTABLISHED`).

### Фаза 1 — Подготовка NUC (Debian 13.8)

Два способа получить ноду, оба в `images/` (общий кэш и общий `images.list`):

- **Путь `images/cloud`** (Packer + официальный cloud-образ Debian 13): собирается
  raw-диск 6 GiB — containerd 2.4.2, kubeadm 1.36.8, образы Cilium/kube-vip/
  TopoLVM/registry в containerd, helm и чарты в `/opt/offline`. На ноду образ
  заливается `dd`, первый старт создаёт VG `nuc-vg` — [`../images/cloud/README.md`](../images/cloud/README.md).
- **Путь `images/onprem`** (штатный установщик Debian, Packer не используется):
  DVD-1 + preseed, k8s-пакеты/образы/helm/CRD встроены в ISO (`/offline`) — нода
  ставится автоответами без сети. После установки `nuc-kube-vip` разворачивает
  static pod kube-vip (`vip_interface` — из default route), на `nuc1`
  `nuc-bootstrap` выполняет `kubeadm init`, затем `nuc-stack` ставит
  Gateway API → Cilium (+ LB IPAM/BGP) → TopoLVM и снимает taint control-plane
  при числе нод ≤ 3 — [`../images/onprem/README.md`](../images/onprem/README.md).
- Ручная установка с интернетом: `debian-13.8.0-amd64-netinst.iso` →
  [`usb-install-debian.md`](usb-install-debian.md), затем пошагово
  [`bootstrap-nodes.md`](bootstrap-nodes.md) (версии: containerd.io 2.4.2,
  Kubernetes v1.36.8).
- BIOS: VT-x/VT-d on, Secure Boot off.
- ОС, адреса из DHCP-резерваций (`.11`/`.12`, для `nuc3` — `.13`), hostname,
  `/etc/hosts`, пользователь `user` (в группе `sudo`).
- Диск под хранилище: LVM VG `nuc-vg` на каждой ноде (одинаковое имя — на него
  ссылается `lvmd.deviceClasses` в TopoLVM, см.
  [`../k8s/storage/topolvm/README.md`](../k8s/storage/topolvm/README.md)), плюс
  thin-pool `topolvm_thinpool` под тома. При установке из `images/cloud` это
  делается автоматически при первом старте (`nuc-firstboot`: корень получает
  `ROOT_GROW_PERCENT` свободного места, остаток — партиция с VG и thin-pool);
  при установке из `images/onprem` VG и LV создаёт установщик, а `nuc-firstboot`
  отдаёт свободные экстенты VG под thin-pool.
- swap off; модули `overlay`/`br_netfilter`; `sysctl`; containerd;
  `kubeadm/kubelet/kubectl`; `chrony` (источник времени — MikroTik
  [`../mikrotik/ntp.rsc`](../mikrotik/ntp.rsc)). В обоих образах это уже
  выполнено, пакеты закреплены `apt-mark hold`.

### Фаза 2 — Bootstrap кластера

```bash
kubeadm init \
  --pod-network-cidr=10.42.0.0/16 \
  --service-cidr=10.96.0.0/12 \
  --control-plane-endpoint=192.168.88.2:6443 \
  --upload-certs \
  --skip-phases=addon/kube-proxy
```

- kube-vip static pod на всех control-plane (VIP `192.168.88.2`) — манифест и
  порядок шагов: [`../k8s/kube-vip/README.md`](../k8s/kube-vip/README.md).
  Файл кладётся в `/etc/kubernetes/manifests/` **до** `kubeadm init`
  (в preseed-варианте — автоматически: `nuc-kube-vip` подставляет интерфейс
  из default route).
- `kubeadm join --control-plane` для NUC-2/3; kube-vip на join-нодах — после
  `join` (kubelet подхватывает манифест сам). На preseed-нодах `kubeadm init`
  на `nuc1` выполняется автоматически (`nuc-bootstrap`), а join-команда с
  токеном/сертификатом сохраняется на `nuc1` в
  `/var/lib/nuc-bootstrap/control-plane-join.sh` (секрет, в git не попадает).

> Сейчас нод три: `kubeadm init` на `nuc1`, затем `join --control-plane` на `nuc2`
> и `nuc3`. Это HA-минимум — etcd-кворум 2/3, потеря любой одной ноды кластер не
> останавливает (двух подряд — останавливает). Пошаговый порядок ввода ноды —
> [`add-nodes.md`](add-nodes.md).

- **Сразу после `kubeadm init`** примените базовые кластерные объекты —
  `PriorityClass` (`high-priority`/`medium-priority`/`low-priority`) и ограничение
  неконтролируемого использования `high-priority` (обоснование, проверка и
  порядок — [`../k8s/priority-classes/README.md`](../k8s/priority-classes/README.md)):

  ```bash
  kubectl apply -f k8s/priority-classes/priorityclass.yaml
  kubectl apply -f k8s/priority-classes/validatingadmissionpolicy-high-priority.yaml
  kubectl apply -f k8s/priority-classes/resourcequota-deny-high-priority.yaml
  ```

  `PriorityClass` — cluster-scoped и не зависит от CNI, поэтому шаг выполняется
  до Фазы 3 (Cilium). `high-priority` разрешён только в системных namespace с
  меткой `priority.homelab.io/allow-high-priority=true`; `ResourceQuota`
  `deny-high-priority` из файла создаётся в `default` — повторите её в каждом
  прикладном namespace (`metadata.namespace`), см. README. На нодах из
  [`../images/onprem/README.md`](../images/onprem/README.md) шаг выполняется
  автоматически после `kubeadm init` (юнит `nuc-priority-classes`).

### Фаза 3 — Cilium (Helm)

Конфигурация — в `k8s/cilium/values.yaml` (версия чарта пиннится в команде):

```bash
helm repo add cilium https://helm.cilium.io/
helm repo update

helm upgrade --install cilium cilium/cilium --version 1.20.5 \
  --namespace kube-system \
  -f k8s/cilium/values.yaml
```

> В закрытом контуре (ноды из [`../images/onprem/README.md`](../images/onprem/README.md)
> или golden-образа) `helm repo add` недоступен: чарт ставится из локального
> файла `/opt/offline/charts/cilium-1.20.5.tgz` с тем же `values.yaml`, а CRD
> Gateway API — из `/opt/offline/gateway-api/` **до** чарта. На preseed-нодах
> весь порядок (init → CRD → Cilium → LB IPAM/BGP → TopoLVM) выполняется
> автоматически юнитами `nuc-bootstrap` и `nuc-stack`; ручной fallback —
> раздел «Init k8s → Cilium → TopoLVM — ручной fallback» в README preseed.

### Фаза 4 — LB IPAM + BGP-анонсы (CRD Cilium)

- `CiliumLoadBalancerIPPool` — пул `192.168.88.200–240`.
- `CiliumBGPClusterConfig` — ASN 64513, peer `192.168.88.1` (ASN 64512).
- `CiliumBGPPeerConfig` — graceful restart + `ipv4/unicast`, `advertisements.matchLabels: advertise=bgp`.
- `CiliumBGPAdvertisement` — `advertisementType: Service`, `addresses: [LoadBalancerIP]`.
- L2-анонсы LB-IP (`l2announcements.enabled: true` + `CiliumL2AnnouncementPolicy`
  `lab-l2`) — без них клиенты из LAN (та же подсеть, что и ноды) не доходят до
  LB-IP: они ARP-ят адрес напрямую, а BGP-анонс видит только MikroTik.

### Фаза 5 — BGP на MikroTik

- `mikrotik/bgp.rsc` (см. раздел выше).

### Фаза 6 — Верификация BGP + ECMP

- `/routing/bgp/session/print` → 3× `ESTABLISHED` (по одной сессии на ноду).
- `/ip/route/print` → LB-префиксы через ECMP.

### Фаза 7 — Ingress / Storage / Observability

- Cilium Gateway API (`GatewayClass cilium`, CRD v1.6.3 из `/opt/offline`) —
  [`../k8s/gateway-api/README.md`](../k8s/gateway-api/README.md); ingress-nginx —
  опционально (`Service` `LoadBalancer`), TopoLVM (локальные LVM-тома в thin-pool
  `nuc-vg/topolvm_thinpool`; в закрытом контуре чарт —
  `/opt/offline/charts/topolvm-17.4.0.tgz`), Metrics Server (метрики для HPA и
  `kubectl top`; Helm chart 3.14.0 — [`../k8s/metrics-server/README.md`](../k8s/metrics-server/README.md)),
  наблюдаемость: `kube-prometheus-stack` 96.8.1 + Loki 7.7.0 + Tempo 3.2.2 +
  OpenTelemetry Operator 0.132.0/Collector в `monitoring` (Grafana — LAN
  `https://grafana.homelab.lan`, LB-IP `.212`; чарты в офлайн-наборе:
  `/opt/offline/charts/{kube-prometheus-stack-96.8.1,opentelemetry-operator-0.132.0,loki-7.7.0,tempo-3.2.2}.tgz`
  — [`../k8s/monitoring/README.md`](../k8s/monitoring/README.md)), Hubble
  (Cilium: relay ×2/UI, метрики → VMAgent, алерты `hubble.rules`, дашборды,
  UI — LAN `hubble.homelab.lan` на `.212` — [`../k8s/cilium/README.md`](../k8s/cilium/README.md)).

### Фаза 8 — Приёмка

- Тестовое приложение + `Service` `LoadBalancer` с меткой `bgp: advertise`.
- `curl` LB-IP из LAN, проверка ECMP и failover (гашение ноды → отзыв маршрута).

### Фаза 9 (опц.) — GitOps и бэкап

- **Argo CD — выполнено (21.12.2026, change `gitops-argocd`):** пост-bootstrap
  raw-YAML манифесты (пилот: `monitoring-gateway`, `victoriametrics`,
  `keycloak`, `registry`; `public-gateway` удалён 23.12.2026) управляются из `apps/` (app-of-apps,
  `AppProject homelab`), синхронизация ручная; Helm-релизы, bootstrap, CR
  Cilium и MikroTik — по-прежнему вручную; CLI `argocd` ставится на машину
  оператора (на ноды не ставится, пин — `docs/versions.md`).
- Ansible — в работе.

## Структура репозитория

```
homelab/
├── docs/                  # этот план, топология, runbook, процесс SDD (docs/sdd.md)
├── openspec/              # OpenSpec: config.yaml, specs/<capability> (канон), changes/<name> (планы)
├── mikrotik/              # *.rsc: dhcp-reservations, bgp, ntp, dns-static, dns-static-{grafana,alertmanager,hubble,argocd} (+ README)
├── ansible/               # bootstrap NUC: containerd, sysctl, kubeadm, kube-vip
├── images/                # сборка образов ноды:
│   ├── cloud/             #   Packer + cloud-образ Debian → образ диска для облака/VM
│   ├── onprem/            #   DVD-1 + preseed → загрузочный ISO
│   └── common/            #   images.list, nuc-setup.sh (общее для обеих сборок)
├── cache/                 # общий кэш сборки (gitignore)
├── k8s/
│   ├── cilium/            # helm values + CRD (IPPool, BGP*, Advertisement, Gateway API, CiliumGatewayClassConfig)
│   ├── kube-vip/          # static pod + RBAC
│   ├── gateway-api/       # Cilium Gateway API: public-gateway (.214) + TLS Let's Encrypt, пример Gateway/HTTPRoute + README
│   ├── priority-classes/  # PriorityClass (high/medium/low) + защита high-priority
│   ├── metrics-server/    # metrics-server (Helm): метрики для kubectl top/HPA
│   ├── registry/          # приватный registry в кластере (Service LB .210:5000)
│   ├── storage/           # topolvm (CSI на LVM: локальные тома в thin-pool)
│   ├── keycloak/          # IdP Keycloak: values, realm, db-cluster (CNPG), TLS от homelab-ca
│   ├── databases/         # оператор БД CloudNativePG (Helm values + README)
│   ├── backup/            # MinIO (legacy-копии бэкапов CNPG keycloak-db, LB .215; новые бэкапы — внешний S3)
│   ├── access/            # OIDC-аутентификация, аудит, RBAC/тенанты, шаблон kubeconfig
│   ├── monitoring/        # VictoriaMetrics, kube-prometheus-stack (без Prometheus), Loki, Tempo, OTel Collector, Grafana Gateway (LAN .212)
│   └── argocd/            # Argo CD: values, Gateway .213 (argocd.homelab.lan), README
└── apps/                  # GitOps-манифесты Argo CD: AppProject homelab, app-of-apps (root), Applications пилотной партии
```

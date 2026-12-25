# homelab — Kubernetes-лаборатория на Intel NUC + MikroTik

Домашняя лаборатория Kubernetes: 3× Intel NUC (NUC8i5BEK, NUC8i5BEH,
NUC8i3CYS), роутер
MikroTik RouterOS 7.21.1, CNI Cilium с BGP и LoadBalancer IPAM.

- Полный план: [`docs/plan.md`](docs/plan.md)
- Железо нод (CPU, RAM, диски, сеть, BIOS): [`docs/hardware.md`](docs/hardware.md)
- Версии, матрица совместимости и правило апгрейда: [`docs/versions.md`](docs/versions.md)
- Патч-апгрейд Kubernetes (1.36.x) — runbook: [`docs/upgrade-k8s-patch.md`](docs/upgrade-k8s-patch.md)
- Spec-Driven Development (OpenSpec 2.4.1: change → дельта спеки → design → задачи): [`docs/sdd.md`](docs/sdd.md)
- Загрузочная флешка Debian 13.8.0 (netinst): [`docs/usb-install-debian.md`](docs/usb-install-debian.md)
- Подготовка нод (containerd, kubeadm/kubelet/kubectl): [`docs/bootstrap-nodes.md`](docs/bootstrap-nodes.md)
- Добавление ноды `nuc3` (`.13`) — выполнено 02.12.2026, runbook: [`docs/add-nodes.md`](docs/add-nodes.md)
- HA control-plane, kube-vip (VIP `192.168.88.2`, ARP + leader election): [`k8s/kube-vip/README.md`](k8s/kube-vip/README.md)
- L7-маршрутизация Gateway API (Cilium Gateway API v1.6.3, CRD в офлайн-наборе preseed): [`k8s/gateway-api/README.md`](k8s/gateway-api/README.md)
- PriorityClass `high-priority`/`medium-priority`/`low-priority` + защита `high-priority` (ResourceQuota + ValidatingAdmissionPolicy), применяется сразу после `kubeadm init`: [`k8s/priority-classes/README.md`](k8s/priority-classes/README.md)
- Хранилище: TopoLVM 0.43.0 (CSI на LVM, локальные тома в thin-pool `nuc-vg/topolvm_thinpool`) — [`k8s/storage/topolvm/README.md`](k8s/storage/topolvm/README.md)
- Metrics Server 0.9.0 (Helm-чарт 3.14.0) — метрики для `kubectl top` и HPA: [`k8s/metrics-server/README.md`](k8s/metrics-server/README.md)
- Конфигурация MikroTik (DHCP-резервации, BGP, NTP-сервер, DNS-запись `sso.homelab.lan` → `.211`): [`mikrotik/README.md`](mikrotik/README.md)
- Доступ разработчиков по OIDC (аутентификация API-сервера, аудит, RBAC/тенанты, kubeconfig с `kubelogin`): [`k8s/access/README.md`](k8s/access/README.md)
- IdP лаборатории Keycloak 26.8.1 (`sso.homelab.lan` → `192.168.88.211`, realm `homelab`, TLS от `homelab-ca`): [`k8s/keycloak/README.md`](k8s/keycloak/README.md)
- Оператор БД CloudNativePG 0.30.0 (кластер БД IdP — 3 инстанса PostgreSQL): [`k8s/databases/README.md`](k8s/databases/README.md)
- Образы ноды для закрытого контура (два пути, общий кэш): [`images/README.md`](images/README.md)
  - `images/cloud` — Packer + cloud-образ Debian 13 → образ диска (raw/qcow2, ≈5,4 GiB) для облака (OpenStack/Glance) или VM
  - `images/onprem` — Debian 13.8 DVD-1 + preseed → загрузочный ISO, штатный установщик
- Приватный registry в кластере (`192.168.88.210:5000`): [`k8s/registry/README.md`](k8s/registry/README.md)
- GitOps-контур Argo CD `v3.6.7` (LAN `https://argocd.homelab.lan` → `192.168.88.213`, OIDC Keycloak, app-of-apps в `apps/`): [`k8s/argocd/README.md`](k8s/argocd/README.md)

## Кратко

| Что | Значение |
| --- | --- |
| ОС / k8s | Debian 13.8 (trixie) + kubeadm v1.36.8, containerd.io 2.4.2 (3× control-plane, etcd-кворум 2/3) |
| CNI | Cilium 1.20.5 (`kubeProxyReplacement=true`, BGP Control Plane) |
| LB | Cilium LB IPAM + BGP-анонсы в MikroTik (ECMP) |
| LB-пул | `192.168.88.200–240` |
| CSI | TopoLVM 0.43.0 (Storage на LVM) — локальные тома в thin-pool `nuc-vg/topolvm_thinpool` — установлен; репликации нет, том живёт на одной ноде |
| L7 / Gateway API | Cilium Gateway API v1.6.3 (`GatewayClass cilium`; CRD — в `/opt/offline` preseed) |
| MikroTik ASN / ноды ASN | 64512 / 64513 (eBGP) |
| VIP API server | `192.168.88.2` |
| Ноды | `nuc1` `192.168.88.11`, `nuc2` `192.168.88.12`, `nuc3` `192.168.88.13` — все `control-plane` + worker, etcd 2/3; железо — [`docs/hardware.md`](docs/hardware.md) |
| NTP | `chrony` на нодах, источник — MikroTik `192.168.88.1` (`mikrotik/ntp.rsc`) |
| Доступ разработчиков | OIDC-вход через IdP `https://sso.homelab.lan` (Keycloak 26.8.1, LB `192.168.88.211`); аудит API-сервера `Metadata`; тенант `dev-<логин>` — `k8s/access/tenant.sh` |
| IdP и БД IdP | Keycloak `keycloak-0` (1 реплика, `codecentric/keycloakx` 7.4.0) + `Cluster keycloak-db` (CNPG 1.31.0, 3× PostgreSQL 18.7 на разных нодах) |
| Репозитории | `/etc/apt/sources.list` → `mirror.yandex.ru` (trixie, trixie-updates, trixie-security; main/contrib/non-free/non-free-firmware) |

## Структура

```
homelab/
├── docs/         # план, топология, runbook, процесс SDD
├── openspec/     # OpenSpec: config.yaml, specs (канон требований), changes (планы изменений)
├── mikrotik/     # *.rsc (dhcp-reservations, bgp, ntp, dns-static) + README
├── ansible/      # bootstrap нод (в работе)
├── images/       # сборка образов ноды:
│   ├── cloud/    #   Packer + cloud-образ Debian → образ диска для облака/VM
│   ├── onprem/   #   DVD-1 + preseed → загрузочный ISO
│   └── common/   #   images.list, nuc-setup.sh (общее)
├── cache/        # общий кэш сборки (gitignore)
├── k8s/          # манифесты и helm-values:
│   ├── cilium/
│   ├── gateway-api/
│   ├── kube-vip/
│   ├── metrics-server/
│   ├── priority-classes/
│   ├── registry/            # приватный registry в кластере
│   ├── keycloak/            # IdP Keycloak: values, realm, db-cluster, TLS
│   ├── databases/           # оператор БД CloudNativePG
│   ├── access/              # OIDC-аутентификация, аудит, RBAC/тенанты, kubeconfig
│   ├── argocd/              # GitOps-контур Argo CD (app-of-apps)
│   ├── monitoring/          # мониторинг (VictoriaMetrics/Grafana/Alertmanager)
│   ├── hw-monitoring/       # мониторинг железа нод
│   ├── private-network/     # приватная сеть
│   ├── raspisatr/           # приложение TopTimer
│   ├── valkey/              # Valkey
│   ├── kubelet-resources/   # настройки ресурсов kubelet
│   └── storage/topolvm/
├── apps/         # GitOps-приложения (app-of-apps): root, registry,
│   │             #   keycloak, gateway-api, monitoring-gateway,
│   │             #   raspisatr, victoriametrics
├── scripts/      # вспомогательные скрипты (decide.py)
├── static/       # статика (uploads)
└── assets/       # статические ресурсы (media)
```

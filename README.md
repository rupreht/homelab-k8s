# homelab — Kubernetes-лаборатория на Intel NUC + MikroTik

Домашняя лаборатория Kubernetes: 3× Intel NUC8i5BEK2, роутер
MikroTik RouterOS 7.21.1, CNI Cilium с BGP и LoadBalancer IPAM.

- Полный план: [`docs/plan.md`](docs/plan.md)
- Загрузочная флешка Debian 13.8.0 (netinst): [`docs/usb-install-debian.md`](docs/usb-install-debian.md)
- Подготовка нод (containerd, kubeadm/kubelet/kubectl): [`docs/bootstrap-nodes.md`](docs/bootstrap-nodes.md)
- Добавление ноды `nuc3` (`.13`) — выполнено 02.12.2026, runbook: [`docs/add-nodes.md`](docs/add-nodes.md)
- HA control-plane, kube-vip (VIP `192.168.88.2`, ARP + leader election): [`k8s/kube-vip/README.md`](k8s/kube-vip/README.md)
- Хранилище: TopoLVM 0.43.0 (CSI на LVM, локальные тома в thin-pool `nuc-vg/topolvm_thinpool`) — [`k8s/storage/topolvm/README.md`](k8s/storage/topolvm/README.md)
- Конфигурация MikroTik (DHCP-резервации + BGP): [`mikrotik/README.md`](mikrotik/README.md)
- Офлайн-образ ноды (golden-образ из официального cloud-образа Debian 13 + containerd + k8s + образы/чарты, диск 6 GiB) для закрытого контура: [`packer/README.md`](packer/README.md)

## Кратко

| Что | Значение |
|---|---|
| ОС / k8s | Debian 13.8 (trixie) + kubeadm v1.36.7, containerd.io 2.4.2 (3× control-plane, etcd-кворум 2/3) |
| CNI | Cilium 1.20.x (`kubeProxyReplacement=true`, BGP Control Plane) |
| LB | Cilium LB IPAM + BGP-анонсы в MikroTik (ECMP) |
| MikroTik ASN / ноды ASN | 64512 / 64513 (eBGP) |
| VIP API server | `192.168.88.2` |
| LB-пул | `192.168.88.200–240` |
| Ноды | `nuc1` `192.168.88.11`, `nuc2` `192.168.88.12`, `nuc3` `192.168.88.13` — все `control-plane` + worker, etcd 2/3 |
| Storage | TopoLVM 0.43.0 (CSI на LVM) — локальные тома в thin-pool `nuc-vg/topolvm_thinpool` — установлен; репликации нет, том живёт на одной ноде |

## Структура

```
homelab/
├── docs/         # план, топология, runbook
├── mikrotik/     # *.rsc (dhcp-reservations, bgp) + README
├── ansible/      # bootstrap нод (в работе)
├── packer/       # офлайн-образ ноды (golden-образ для закрытого контура)
├── k8s/          # манифесты: cilium, kube-vip, ingress, storage (topolvm), monitoring
└── apps/         # тестовое приложение для приёмки
```

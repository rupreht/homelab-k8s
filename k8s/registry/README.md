# Private registry — локальный реестр образов для закрытого контура

Реестр образов **внутри** кластера (`registry:2.8.3`), доступный по адресу
`192.168.88.210:5000`. Нужен, чтобы в закрытом контуре можно было доставлять
**новые** образы: `docker push`/`ctr image import` с рабочей машины → ноды
забирают их без интернета.

Bootstrap кластера от реестра **не зависит**: образы Cilium, kube-vip, TopoLVM и
самого registry запечены в containerd образа ноды (см.
[`../../images/common/images.list`](../../images/common/images.list) и
[`../../images/README.md`](../../images/README.md)).

| Файл | Назначение |
|---|---|
| `registry.yaml` | Namespace `registry`, PVC (StorageClass `topolvm-thin-retain`), Deployment (nodeSelector `nuc1`, change `nuc3-node-memory-resilience`) и Service `LoadBalancer` с LB-IP `192.168.88.210` |
| `README.md` | этот файл |

## Схема

```
 рабочий ноутбук                     ноды кластера
 ───────────────                     ─────────────
 docker push ──┐                      containerd (certs.d → HTTP)
 ctr export ───┤                            ▲
               ▼                            │ pull
        192.168.88.210:5000 ────────────────┘
        (Service LoadBalancer,
         LB IPAM 192.168.88.200–240,
         BGP-анонс через MikroTik)
                        │
                        ▼
              Pod registry + PVC
              (topolvm-thin-retain, 20 Gi)
```

## Предварительные требования

1. Кластер поднят (kubeadm, все ноды `Ready`) — [`../../docs/plan.md`](../../docs/plan.md), Фаза 2.
2. Cilium 1.20.5 с `bgpControlPlane.enabled=true` и LB IPAM (пул
   `192.168.88.200–240`) — [`../../k8s/cilium/README.md`](../../k8s/cilium/README.md).
3. TopoLVM 0.43.0 с StorageClass `topolvm-thin-retain` —
   [`../../k8s/storage/topolvm/README.md`](../../k8s/storage/topolvm/README.md).
4. На нодах containerd знает про HTTP-реестр: `/etc/containerd/certs.d/192.168.88.210:5000/hosts.toml`
   (запекается образом, [`../../images/cloud/scripts/02-containerd.sh`](../../images/cloud/scripts/02-containerd.sh)).

## Установка

```bash
# Порядок важен: Namespace → PVC → Deployment → Service (в одном файле, порядок
# в файле соблюдён).
kubectl apply -f k8s/registry/registry.yaml
```

Проверить, что PVC привязался к топологическому тому:

```bash
kubectl -n registry get pvc registry-data
kubectl -n registry rollout status deploy/registry
```

`WaitForFirstConsumer` у TopoLVM означает, что PVC станет `Bound` только после
запуска пода — это нормально.

## Проверка

```bash
kubectl -n registry get pods,svc,pvc
kubectl -n registry get svc registry -o jsonpath='{.status.loadBalancer.ingress[0].ip}{"\n"}'
curl -sS http://192.168.88.210:5000/v2/            # ожидаемо: {}
curl -sS http://192.168.88.210:5000/v2/_catalog    # ожидаемо: {"repositories":[]}
```

Ожидаемо: под `registry-...` в состоянии `Running`, Service получил
`EXTERNAL-IP 192.168.88.210`, оба `curl` отвечают `{}` и `{"repositories":[]}`.
Если `curl: connection refused` — LB-IP не анонсирован: проверьте метку
`bgp: advertise` и BGP-сессию на MikroTik.

## Как залить образ в реестр

Вариант 1 — с машины, где есть `docker`/`podman` (сборка образа вне контура):

```bash
docker pull nginx:1.29.0
docker tag  nginx:1.29.0 192.168.88.210:5000/nginx:1.29.0
docker push 192.168.88.210:5000/nginx:1.29.0
```

`docker` считает `192.168.88.210:5000` небезопасным реестром — добавьте его в
`insecure-registries` в `/etc/docker/daemon.json` (или `~/.config/containers/registries.conf`
для podman) на рабочей машине.

Вариант 2 — без docker, через `ctr` на ноде (например, образ принесли файлом):

```bash
# на машине с интернетом
ctr -n k8s.io images pull docker.io/library/nginx:1.29.0
ctr -n k8s.io images export nginx-1.29.0.tar docker.io/library/nginx:1.29.0

# перенести tar на ноду и залить в реестр
ctr -n k8s.io images import nginx-1.29.0.tar
ctr -n k8s.io images tag docker.io/library/nginx:1.29.0 192.168.88.210:5000/nginx:1.29.0
ctr -n k8s.io images push 192.168.88.210:5000/nginx:1.29.0 --plain-http
```

Использовать образ в манифесте:

```yaml
spec:
  containers:
    - name: app
      image: 192.168.88.210:5000/nginx:1.29.0
      imagePullPolicy: IfNotPresent
```

## Полезные параметры

| Параметр | Значение | Комментарий |
|---|---|---|
| LB-IP | `192.168.88.210` | из пула `192.168.88.200–240`, закреплён аннотацией `lbipam.cilium.io/ips` |
| Порт | `5000` | HTTP без TLS (доверенный LAN) |
| Хранилище | `topolvm-thin-retain`, 20 Gi | PVC `registry-data` (reclaimPolicy Retain); размер меняется в `registry.yaml` |
| Удаление образов | `REGISTRY_STORAGE_DELETE_ENABLED=true` | `curl -X DELETE .../manifests/<digest>` + garbage-collect |

## Диагностика

| Симптом | Причина и решение |
|---|---|
| PVC `Pending` (`waiting for first consumer`) | нет пода — нормально до старта Deployment; если под тоже Pending: `kubectl -n registry describe pod` (обычно нет места в thin-pool) |
| `curl` на LB-IP → `connection refused` | Service без `EXTERNAL-IP`: BGP/LB IPAM не отдали адрес — `kubectl -n kube-system logs ds/cilium-operator`, метка `bgp: advertise` |
| `docker push` → `http: server gave HTTP response to HTTPS client` | не добавлен `insecure-registries` на рабочей машине |
| На ноде `crictl pull 192.168.88.210:5000/...` → `https` ошибка | нет `hosts.toml` в `/etc/containerd/certs.d` — проверьте [`../../images/cloud/scripts/02-containerd.sh`](../../images/cloud/scripts/02-containerd.sh) |
| `no space left on device` | thin-pool заполнен — удалите старые образы или расширьте пул (`lvextend`) |
| ArgoCD `Application/registry` — `OutOfSync` по `PersistentVolumeClaim/registry-data` (`VolumeName ""` vs `pvc-…`) | после привязки PVC к PV контроллер проставляет иммутабельный `spec.volumeName`, которого нет в манифесте — в `apps/registry/application.yaml` добавлены `ignoreDifferences` по `/spec/volumeName` и `syncPolicy.syncOptions: RespectIgnoreDifferences=true`; если sync падает на `spec is immutable… for bound claims` (в аннотации PVC `kubectl.kubernetes.io/last-applied-configuration` остался `volumeName` от ручного `kubectl apply`) — удалить аннотацию: `kubectl -n registry annotate pvc registry-data kubectl.kubernetes.io/last-applied-configuration-`, затем sync → `Synced` |

## Удаление

```bash
kubectl delete -f k8s/registry/registry.yaml --ignore-not-found
kubectl delete namespace registry --ignore-not-found
```

Образы удаляются вместе с PVC (reclaimPolicy `Delete`); если нужно сохранить
данные — сделайте `kubectl -n registry get pvc` → бэкап до удаления.

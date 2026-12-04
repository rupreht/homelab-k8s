# Cilium — CNI + BGP + LoadBalancer IPAM

## Файлы

| Файл | Назначение |
|---|---|
| `values.yaml` | Helm values (LB IPAM, kube-proxy replacement, BGP Control Plane) |
| `lb-ipam-pool.yaml` | `CiliumLoadBalancerIPPool` — пул `192.168.88.200–240` |
| `bgp-cluster-config.yaml` | `CiliumBGPClusterConfig` — ASN 64513, пир на MikroTik |
| `bgp-peer-config.yaml` | `CiliumBGPPeerConfig` — таймеры, graceful restart, families |
| `bgp-advertisement.yaml` | `CiliumBGPAdvertisement` — анонс LB-IP сервисов |

## Установка

```bash
helm repo add cilium https://helm.cilium.io/
helm repo update

helm upgrade --install cilium cilium/cilium --version 1.20.5 \
  --namespace kube-system \
  -f values.yaml
```

Дождаться готовности:

```bash
kubectl -n kube-system rollout status ds/cilium
cilium status --wait
```

## Применение LB IPAM и BGP

Порядок важен: сначала пул и BGP-конфиг, затем рестарт Cilium для подхвата BGP.

```bash
kubectl apply -f lb-ipam-pool.yaml
kubectl apply -f bgp-cluster-config.yaml
kubectl apply -f bgp-peer-config.yaml
kubectl apply -f bgp-advertisement.yaml

kubectl -n kube-system rollout restart ds/cilium
```

Затем поднять BGP на стороне MikroTik (`../mikrotik/bgp.rsc`).

## Проверка

```bash
# пул адресов
kubectl get ciliumloadbalancerippools

# BGP-пиры (CLI cilium)
cilium bgp peers

# статус кластерного конфига / advertisement
kubectl get ciliumbgpclusterconfigs,ciliumbgppeerconfigs,ciliumbgpadvertisements
```

На MikroTik — `mikrotik/README.md` → `/routing/bgp/session/print`
(3× `ESTABLISHED` — по одной сессии на каждую ноду).

## Как выдать сервису анонсируемый LB-IP

```yaml
apiVersion: v1
kind: Service
metadata:
  name: demo
  labels:
    bgp: advertise          # <- чтобы advertisement выбрал сервис
spec:
  type: LoadBalancer
  selector:
    app: demo
  ports:
    - port: 80
```

IP выдаст LB IPAM из пула `192.168.88.200–240`, а BGP анонсирует его в MikroTik.

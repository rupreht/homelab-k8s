# Cilium — CNI + BGP + LoadBalancer IPAM

## Файлы

| Файл | Назначение |
| --- | --- |
| `values.yaml` | Helm values (LB IPAM, kube-proxy replacement, BGP Control Plane, Gateway API) |
| `lb-ipam-pool.yaml` | `CiliumLoadBalancerIPPool` — пул `192.168.88.200–240` |
| `bgp-cluster-config.yaml` | `CiliumBGPClusterConfig` — ASN 64513, пир на MikroTik |
| `bgp-peer-config.yaml` | `CiliumBGPPeerConfig` — таймеры, graceful restart, families |
| `bgp-advertisement.yaml` | `CiliumBGPAdvertisement` — анонс LB-IP сервисов |
| `l2-announcement-policy.yaml` | `CiliumL2AnnouncementPolicy` — ARP-ответы на LB-IP для клиентов в той же L2-сети (`wl*`) |
| `bgp-node-config-overrides.yaml` | `CiliumBGPNodeConfigOverride` для `nuc1`–`nuc3`: `routerID` и `localAddress` пира `mikrotik` = LAN-адреса `192.168.88.11–13` (BGP остаётся на Wi-Fi при приватных InternalIP `10.10.200.11–13`) |

## Установка

> **Порядок для Gateway API.** В `values.yaml` включён `gatewayAPI.enabled=true`.
> Перед `helm upgrade` установите CRD Gateway API v1.6.3
> ([`../gateway-api/README.md`](../gateway-api/README.md)); без них
> cilium-operator пишет `Required GatewayAPI resources are not found`. Если
> Cilium уже был установлен без CRD — просто примените CRD и повторите
> `helm upgrade --install`, затем перезапустите оператор и агенты.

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
kubectl apply -f bgp-node-config-overrides.yaml

kubectl -n kube-system rollout restart ds/cilium
```

Затем поднять BGP на стороне MikroTik (`../mikrotik/bgp.rsc`).

`bgp-node-config-overrides.yaml` обязателен, если внутренние адреса нод
(Node `InternalIP`) переведены на приватную сеть `10.10.200.0/24` (`eno1`) —
см. [`../private-network/README.md`](../private-network/README.md). Без override
Cilium берёт router-id из `InternalIP`, и после смены адреса перестраивает
BGP-сессию; override закрепляет router-id и source address пира `mikrotik` на
LAN-адресах `192.168.88.11–13`, поэтому сессия с MikroTik (`192.168.88.1`),
next-hop анонсируемых `/32` и VIP/LB-IP остаются на Wi-Fi.

## L2-анонсы LB-IP (клиенты в LAN)

BGP-анонс отдаёт LB-IP **только роутеру**: клиент, который находится в той же
подсети `192.168.88.0/24`, что и ноды, идёт не через MikroTik, а ARP-запросом
напрямую. Без L2-анонсов ARP на LB-IP никто не отвечает — `curl`/`ping` висят
до таймаута, хотя `curl http://<IP-ноды>:<nodePort>/` отдаёт `200` (то есть
Envoy/HTTPRoute/backend исправны).

Порядок важен: **сначала** `helm upgrade` с `l2announcements.enabled: true`
(флаг уже в [`values.yaml`](values.yaml), раздел «L2-анонсы LB-IP»), **потом**
политика — без флага анонсер не запускается и политика ни на что не влияет.

```bash
# 1) флаг l2announcements.enabled=true — тем же helm upgrade --install (см. «Установка»)
# 2) после раскатки агентов — политика анонса
kubectl apply -f l2-announcement-policy.yaml
```

Что делает [`l2-announcement-policy.yaml`](l2-announcement-policy.yaml): на
каждый LB-IP Cilium выбирает лидера (lease
`cilium-l2announce-<ns>.<svc>` в `kube-system`) и отвечает ARP/gratuitous ARP
с интерфейсов `^wl` (`wlp0s20f3` на `nuc1`/`nuc2`, `wlo1` на `nuc3`).
Ограничения фичи: балансировки до попадания трафика в кластер нет (анонсирует
один лидер), `externalTrafficPolicy: Local` несовместим (нужен `Cluster` —
у сервисов Gateway API это дефолт), анонсируются только IP из LB IPAM.
BGP/ECMP при этом остаётся для клиентов из других подсетей.

## Проверка

```bash
# пул адресов
kubectl get ciliumloadbalancerippools

# BGP-пиры (CLI cilium)
cilium bgp peers

# статус кластерного конфига / advertisement
kubectl get ciliumbgpclusterconfigs,ciliumbgppeerconfigs,ciliumbgpadvertisements

# BGP закреплён на LAN-адресах (override), сессии established
kubectl get ciliumbgpnodeconfigoverrides
kubectl get ciliumbgpnodeconfigs \
  -o custom-columns='NAME:.metadata.name,STATE:.status.bgpInstances[0].peers[0].peeringState'

# L2-анонсы: политика принята, лидер по каждому LB-IP выбран
kubectl get ciliuml2announcementpolicies
kubectl -n kube-system get leases | grep cilium-l2announce
```

Проверка L2-анонса с клиента в LAN (той же подсети, что и ноды):

```bash
curl -sS -o /dev/null -w '%{http_code}\n' http://192.168.88.200/   # 200
arp -n 192.168.88.200        # MAC одной из нод, не "(incomplete)"
```

Ожидаемо: код `200`, в `arp` — MAC интерфейса ноды-лидера
(`wlp0s20f3`/`wlo1`). `ping` на LB-IP при этом может **не** отвечать: ICMP до
LB-IP не проксируется через `cilium-envoy` — проверяйте `curl`, а не `ping`.

На MikroTik — `mikrotik/README.md` → `/routing/bgp/session/print`
(3× `ESTABLISHED` — по одной сессии на каждую ноду).

## Защита от вытеснения подов (PriorityClass и requests)

При нехватке ресурсов kubelet вытесняет поды по правилам
[Node-pressure Eviction](https://kubernetes.io/docs/concepts/scheduling-eviction/node-pressure-eviction/):
сначала `BestEffort`/`Burstable` с потреблением **выше** `requests`, затем все
остальные (внутри группы — по приоритету). Поэтому в `values.yaml` заданы
приоритет и ресурсы для всех компонентов Cilium:

| Компонент | `priorityClassName` | `resources` (requests / limits) |
| --- | --- | --- |
| cilium-agent (`k8s-app=cilium`) | `system-node-critical` | 100m/256Mi · 500m/512Mi |
| cilium-operator | `system-cluster-critical` | 100m/128Mi · 500m/256Mi |
| cilium-envoy | `system-node-critical` | 100m/128Mi · 500m/256Mi |

Почему так:

- Встроенные `system-node-critical`/`system-cluster-critical` уже есть в кластере
  и выше прикладных `high-priority`/`medium-priority`/`low-priority`
  ([`../priority-classes/README.md`](../priority-classes/README.md)).
  `ValidatingAdmissionPolicy restrict-high-priority` их не ограничивает — она
  проверяет только `high-priority`, поэтому метка
  `priority.homelab.io/allow-high-priority=true` на `kube-system` **не нужна**.
- `priorityClassName` без `requests` не спасает: BestEffort-под вытесняется
  первым даже с высоким приоритетом. `requests` переводят под в Burstable, и пока
  потребление ниже `requests`, он вытесняется в последнюю очередь.
- `PodDisruptionBudget` не спасает от node-pressure eviction (он защищает только
  от добровольных вытеснений: `kubectl drain`, autoscaler). Поэтому у
  `cilium-operator` одновременно 2 реплики (active/standby через leader election,
  `podAntiAffinity` по `kubernetes.io/hostname` из чарта) и PDB
  `minAvailable: 1` — отказ одного пода/ноды или drain не оставляет IPAM/BGP/
  Gateway API без лидера. `resources` подняты с 50m/64Mi · 200m/128Mi до
  100m/128Mi · 500m/256Mi: наблюдаемое потребление 84Mi было выше прежних
  requests 64Mi, а cpu limit 200m давал троттлинг на реконсиляции.

Применяется тем же `helm upgrade --install` (см. «Установка»). Проверка:

```bash
kubectl -n kube-system get pods -l k8s-app=cilium \
  -o custom-columns=NAME:.metadata.name,PRIORITY:.spec.priorityClassName,QOS:.status.qosClass

kubectl -n kube-system get pods -l io.cilium/app=operator \
  -o custom-columns=NAME:.metadata.name,PRIORITY:.spec.priorityClassName,QOS:.status.qosClass
```

Ожидаемо: у `cilium-*` `PRIORITY=system-node-critical`, у `cilium-operator-*` —
`system-cluster-critical`, `QOS=Burstable` (requests/limits заполнены).

Проверка HA оператора (2 реплики на разных нодах, PDB и failover):

```bash
kubectl -n kube-system get deploy cilium-operator -o jsonpath='{.spec.replicas}{"\n"}'
# 2
kubectl -n kube-system get pods -l io.cilium/app=operator -o wide
# два пода cilium-operator-* Running 1/1 на разных нодах
kubectl -n kube-system get pdb cilium-operator \
  -o custom-columns='NAME:.metadata.name,MIN:.spec.minAvailable,ALLOWED:.status.disruptionsAllowed'
# cilium-operator   1   1
kubectl -n kube-system get lease cilium-operator-resource-lock \
  -o jsonpath='{.spec.holderIdentity}{"\n"}'
# идентификатор лидера (например, nuc1-xxxx); при удалении пода лидера переходит к живому
```

Ожидаемо при удалении одного пода оператора (`kubectl -n kube-system delete pod
<один-из-подов-оператора>`): под пересоздаётся, второй остаётся `Running 1/1`,
lease `cilium-operator-resource-lock` переходит на живой под,
`cilium status` показывает `Operator: OK`.

> Если фактическое потребление агента выше `memory.requests` — увеличьте
> `requests` (а не только `limits`): иначе под снова попадёт в группу
> «usage > requests» и будет вытесняться первым. Посмотреть потребление без
> metrics-server: `crictl stats` на ноде (или `kubectl top pod`, когда появится
> kube-prometheus-stack/metrics-server).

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

IP выдаст LB IPAM из пула `192.168.88.200–240`. Дальше работают **два**
механизма, и для LAN нужны оба:

- **BGP** — `/32` уходит в MikroTik, по нему ходят клиенты из *других* подсетей;
- **L2-анонсы** (`l2-announcement-policy.yaml`) — ARP-ответы на LB-IP для
  клиентов из `192.168.88.0/24`; без них LB-IP из LAN недоступен.

Если сервис не должен быть виден в LAN — уберите у него метку `bgp: advertise`
и добавьте `serviceSelector` в политику только для нужных сервисов.

## Gateway API (L7)

Cilium Gateway API включён в `values.yaml` (`gatewayAPI.enabled=true`). CRD
Gateway API v1.6.3 ставятся отдельно — инструкции и пример Gateway/HTTPRoute:
[`../gateway-api/README.md`](../gateway-api/README.md).

```bash
# GatewayClass создаётся Cilium автоматически после установки CRD и релиза
kubectl get gatewayclass cilium
```

Gateway с классом `cilium` получает `Service` типа `LoadBalancer` (сервис
называется `cilium-gateway-<имя-gateway>`); IP выдаёт LB IPAM, BGP-анонс —
по метке `bgp: advertise` на этом Service (в примере она задаётся через
`spec.infrastructure.labels`).

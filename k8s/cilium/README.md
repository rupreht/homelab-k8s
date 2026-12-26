# Cilium — CNI + BGP + LoadBalancer IPAM

## Файлы

| Файл | Назначение |
| --- | --- |
| `values.yaml` | Helm values (LB IPAM, kube-proxy replacement, BGP Control Plane, Gateway API, Hubble: relay×2/UI/метрики/дашборды) |
| `lb-ipam-pool.yaml` | `CiliumLoadBalancerIPPool` — пул `192.168.88.200–240` |
| `bgp-cluster-config.yaml` | `CiliumBGPClusterConfig` — ASN 64513, пир на MikroTik |
| `bgp-peer-config.yaml` | `CiliumBGPPeerConfig` — таймеры, graceful restart, families |
| `bgp-advertisement.yaml` | `CiliumBGPAdvertisement` — анонс LB-IP сервисов |
| `l2-announcement-policy.yaml` | `CiliumL2AnnouncementPolicy` — ARP-ответы на LB-IP для клиентов в той же L2-сети (`wl*`) |
| `bgp-node-config-overrides.yaml` | `CiliumBGPNodeConfigOverride` для `nuc1`–`nuc3`: `routerID` и `localAddress` пира `mikrotik` = LAN-адреса `192.168.88.11–13` (BGP остаётся на Wi-Fi при приватных InternalIP `10.10.200.11–13`) |
| `dns-visibility-policy.yaml` | `CiliumClusterwideNetworkPolicy` `dns-visibility`: L7-видимость DNS для метрик Hubble (`hubble_dns_*`) без ограничения доступа (`enableDefaultDeny: false`, wildcard DNS на `kube-dns:53`) |
| `cilium-gateway-class-config.yaml` | `CiliumGatewayClassConfig` `cilium-homelab` (`kube-system`): `httpOptions.grpcWebTranslation.enabled: false` — gRPC-web-запросы не транслируются Envoy'ем в gRPC и проксируются в бэкенд как есть (иначе `argocd login --grpc-web` через Gateway получает `404 page not found`) |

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

### gRPC-web через Gateway (`CiliumGatewayClassConfig`)

Change `argocd-grpc-web-gateway`. По умолчанию `cilium-envoy` включает фильтр
`envoy.filters.http.grpc_web` — он транслирует gRPC-web в gRPC
(`content-type: application/grpc`), а кластеры бэкендов Cilium строит по
`useDownstreamProtocolConfig`; TLS-листенер Cilium не анонсирует ALPN `h2`,
поэтому до бэкенда запрос идёт по HTTP/1.1, и бэкенды с gRPC-обработчиком
(`argocd-server`) отвечают `404 page not found`. Из-за этого
`argocd login argocd.homelab.lan --grpc-web` не работал и CLI ходил только
через `kubectl port-forward`.

Манифест [`cilium-gateway-class-config.yaml`](cilium-gateway-class-config.yaml)
— `CiliumGatewayClassConfig` `cilium-homelab` (`kube-system`) с
`httpOptions.grpcWebTranslation.enabled: false`: gRPC-web-запрос уходит в
бэкенд без изменений и обрабатывается родным gRPC-web-обработчиком
`argocd-server` по HTTP/1.1. Опция действует на весь `GatewayClass cilium`
(все Gateway лаборатории); остальные LAN-входы отдают HTTP/1.1 UI/REST и не
затрагиваются. Чарт `cilium-1.20.5` `parametersRef` не поддерживает (проверено
по `/opt/offline/charts/cilium-1.20.5.tgz`), поэтому привязка — отдельным
идемпотентным патчем:

```bash
kubectl apply -f cilium-gateway-class-config.yaml
kubectl patch gatewayclass cilium --type merge -p \
  '{"spec":{"parametersRef":{"group":"cilium.io","kind":"CiliumGatewayClassConfig","name":"cilium-homelab","namespace":"kube-system"}}}'
```

При пересоздании `GatewayClass` (переустановка релиза Cilium) `parametersRef`
теряется — `patch` нужно повторить (сам `CiliumGatewayClassConfig` и
`kubectl apply` переживут).

Проверка:

```bash
kubectl -n kube-system get ciliumgatewayclassconfig cilium-homelab \
  -o jsonpath='{.spec.httpOptions.grpcWebTranslation.enabled}{"\n"}{.status.conditions[?(@.type=="Accepted")].status}'
# false
# True
kubectl get gatewayclass cilium \
  -o jsonpath='{.spec.parametersRef.name}{"\n"}{.status.conditions[?(@.type=="Accepted")].status}'
# cilium-homelab
# True
kubectl -n argocd get ciliumenvoyconfig cilium-gateway-argocd-gateway -o json \
  | jq -r '[.spec.resources[]|select(.["@type"]|test("Listener"))|.filterChains[].filters[0].typedConfig.httpFilters[].name]|unique|join(",")'
# envoy.filters.http.grpc_stats,envoy.filters.http.router
curl -s -D - -o /dev/null -X POST https://argocd.homelab.lan/session.SessionService/Create \
  -H 'Content-Type: application/grpc-web+proto' --data-binary '' | grep -iE '^HTTP|^grpc'
# HTTP/1.1 200 OK
# grpc-status: 13
# grpc-message: cardinality violation: received no request message from non-client-streaming RPC
```

Ожидаемо: `false`/`True`, в списке HTTP-фильтров Envoy нет
`envoy.filters.http.grpc_web`, gRPC-web-запрос получает `200` и `grpc-status`
(не `404 page not found`). Envoy подхватывает конфиг через несколько секунд
после патча — при первом прогоне проверку повторить через 5–10 с.

Откат (возвращает дефолт — трансляцию gRPC-web в Envoy):

```bash
kubectl patch gatewayclass cilium --type json -p '[{"op":"remove","path":"/spec/parametersRef"}]'
kubectl delete -f cilium-gateway-class-config.yaml --ignore-not-found
```

После отката `envoy.filters.http.grpc_web` возвращается в конфиг Envoy,
gRPC-web через Gateway снова отвечает `404`; Argo CD, Gateway/HTTPRoute, DNS
и сертификаты не затрагиваются (проверено 21.12.2026).

## Метрики cilium-agent (:9962)

Change `network-and-power-monitoring`: в `values.yaml` включён блок
`prometheus` (`enabled: true`, `port: 9962`, `serviceMonitor.enabled: true`,
`labels.release: monitoring`, `interval: 30s`) — чарт добавляет порт
`prometheus` в `cilium-agent`, headless Service `kube-system/cilium-agent`
(порт `metrics`) и ServiceMonitor `kube-system/cilium-agent`. VMAgent
`scraper` скрейпит цель (`job="cilium-agent"`, метка `node`) в
VictoriaMetrics; метрики нужны для алерта `CiliumDropRateHigh`
(`k8s/monitoring/network-alerts.yaml`) и дашборда «Network Health (NUC8)».

```bash
kubectl -n kube-system get servicemonitor cilium-agent
kubectl -n kube-system get svc cilium-agent          # headless, 9962/TCP
curl -s 'http://localhost:8481/select/0/prometheus/api/v1/query' \
  --data-urlencode 'query=count(up{job="cilium-agent"})'   # 3 (nuc1/nuc2/nuc3)
```

Порт 9962 — `containerPort`/`hostPort` на нодах (как `:9965` у Hubble),
снаружи не публикуется; откат — убрать блок `prometheus` из `values.yaml` и
повторить `helm upgrade --install cilium cilium/cilium --version 1.20.5 -n kube-system -f k8s/cilium/values.yaml`.

## Hubble (потоковая видимость, метрики и UI)

Change `hubble-observability`. `hubble.enabled` и mTLS (`auto.method: helm`)
были включены дефолтами чарта; `values.yaml` дополнительно включает
`hubble.relay` (2 реплики на `nuc1`/`nuc2`, PDB `minAvailable: 1`, requests
`50m/64Mi`, limits `200m/128Mi`, anti-affinity между репликами),
`hubble.ui` (1 реплика, `nuc1`/`nuc2`, requests `20m/32Mi`, limits
`100m/64Mi`), метрики `dns:query;ignoreAAAA drop tcp flow icmp http` на
`:9965` и метрики relay на `:9966`, ServiceMonitor'ы с `release=monitoring`
(их скрейпит VMAgent в VictoriaMetrics) и 4 дашборда Hubble в
`monitoring` (`grafana_dashboard=1`, sidecar Grafana).

Образы Hubble — дефолты чарта 1.20.5 (`hubble-relay:v1.20.5`,
`hubble-ui:v0.13.6`, `hubble-ui-backend:v0.13.6`); они добавлены в
[`../../images/common/images.list`](../../images/common/images.list) и должны
быть в containerd на нодах (в закрытом контуре — `crane pull` по тегу,
`ctr -n k8s.io images import` и алиасы `repo@sha256:…`/`repo:tag@sha256:…
до `helm upgrade`, иначе `ImagePullBackOff`).

Метрика `dns` (и алерт `HubbleDNSFailureRateHigh` в
[`../monitoring/hubble-alerts.yaml`](../monitoring/hubble-alerts.yaml)) без
L7-видимости не эмитится: `dns-visibility-policy.yaml` — неограничивающая
`CiliumClusterwideNetworkPolicy` с `enableDefaultDeny: false`, которая
направляет DNS к `kube-dns:53` через L7-прокси Cilium (доступ не сужается,
остальные политики действуют как раньше).

```bash
# Образы Hubble на нодах (повторить для nuc1/nuc2/nuc3), затем Cilium
sudo ctr -n k8s.io images ls -q | grep 'quay.io/cilium/hubble-'
helm upgrade --install cilium images/onprem/assets/offline/charts/cilium-1.20.5.tgz \
  --version 1.20.5 --namespace kube-system -f values.yaml
kubectl -n kube-system rollout status ds/cilium
kubectl -n kube-system rollout status deploy/hubble-relay
kubectl -n kube-system rollout status deploy/hubble-ui
kubectl apply -f dns-visibility-policy.yaml
```

Проверка:

```bash
cilium status | rg 'Hubble|Cilium:'
# Hubble Relay: OK, Cilium: OK
kubectl -n kube-system get deploy hubble-relay -o jsonpath='{.spec.replicas}{"\n"}'  # 2
kubectl -n kube-system get pods -l k8s-app=hubble-relay \
  -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase
kubectl -n kube-system get pods -l k8s-app=hubble-ui \
  -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase
kubectl -n kube-system get pdb hubble-relay -o jsonpath='{.spec.minAvailable}{"\n"}'  # 1
kubectl -n kube-system get secret hubble-server-certs hubble-relay-client-certs \
  -o jsonpath='{range .items[*]}{.metadata.name}:{.type}{"\n"}{end}'
# оба kubernetes.io/tls (mTLS relay↔agent, сертификаты генерирует чарт и переиспользует lookup)
kubectl -n kube-system get cm cilium-config -o jsonpath='{.data.hubble-metrics}{"\n"}'
# dns:query;ignoreAAAA drop tcp flow icmp http
kubectl get servicemonitors -A -l release=monitoring | rg hubble
# kube-system/hubble, kube-system/hubble-relay
kubectl -n monitoring get cm -l grafana_dashboard=1 | rg hubble
# 4 дашборда Hubble в monitoring
```

LAN-вход `https://hubble.homelab.lan` (Gateway `.212`, `hubble-tls`,
HTTPRoute `hubble` + ReferenceGrant в `kube-system`, DNS MikroTik),
алерты Hubble и дашборды — в [`../monitoring/README.md`](../monitoring/README.md).
Полный откат Hubble — там же в разделе «Удаление» (вернуть `values.yaml` без
блока `hubble`, `helm upgrade`, удалить `dns-visibility-policy.yaml`, Secret'ы
`hubble-*-certs` и образы по желанию).

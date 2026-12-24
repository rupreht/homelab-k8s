# Gateway API — L7-маршрутизация через Cilium (Gateway API v1.6.3)

**Gateway API** — преемник `Ingress` из SIG-Network: роль-ориентированные
ресурсы (`GatewayClass`, `Gateway`, `HTTPRoute`, `GRPCRoute`, …) вместо
аннотаций. В этой лаборатории реализация — **Cilium Gateway API**: контроллер
живёт в `cilium-operator`, L7-трафик обрабатывает `cilium-envoy`, внешний адрес
выдаёт Cilium LB IPAM, анонс — BGP Control Plane. Отдельный ingress-контроллер
не нужен.

Cilium 1.20.5 поддерживает **Gateway API v1.6.3** (support matrix —
[docs.cilium.io](https://docs.cilium.io/en/v1.20/network/servicemesh/gateway-api/gateway-api/)).
Версия закреплена: не поднимать без проверки совместимости с Cilium.

## Файлы

| Файл | Назначение |
| --- | --- |
| `public-gateway.yaml` | Публичный Gateway лаборатории `public-gateway` (ns `gateway-system`, LB-IP `192.168.88.214`, wildcard-listener'ы `*.homelab.rupreht.ru`, TLS Secret `raspisatr-tls`, `allowedRoutes`: `gateway-system`, `dev-raspisatr`, `monitoring`, `keycloak`) и HTTPRoute `public-http-redirect` (wildcard 80→443 301) |
| `tls/letsencrypt.yaml` | ClusterIssuer `letsencrypt-prod` (ACME DNS-01 Cloudflare) и Certificate `raspisatr-tls` в `gateway-system` (Secret `raspisatr-tls`, SAN `*.homelab.rupreht.ru`, автопродление cert-manager) |
| `httproute-example.yaml` | Namespace `gateway-demo`, nginx (Deployment + Service), `Gateway` (класс `cilium`, метка `bgp: advertise`) и `HTTPRoute` на `/` |
| `README.md` | этот файл |

Публичный Gateway `public-gateway` управляется Argo CD Application `gateway-api`
([`../../apps/gateway-api/application.yaml`](../../apps/gateway-api/application.yaml),
`directory.include: '{public-gateway.yaml,tls/letsencrypt.yaml}'`); HTTPRoute'ы
приложений живут в их namespace: `dev-raspisatr` (`k8s/raspisatr/http-routes.yaml`),
`keycloak` (`k8s/keycloak/httproute-public.yaml`), `monitoring`
(`k8s/monitoring/grafana-external-route.yaml`). History: change
`open-external-grafana-sso` — Gateway `raspisatr-gateway` перенесён из
`k8s/raspisatr` и переименован в `public-gateway`; MikroTik dst-nat/forward
(:80/:443 → `.214`) и DNS не менялись.

Проверка публичного Gateway:

```bash
kubectl -n gateway-system get gateway public-gateway \
  -o jsonpath='{.status.addresses[0].value} {.status.conditions[?(@.type=="Programmed")].status}{"\n"}'
# Ожидаемо: 192.168.88.214 True
kubectl get httproute -A | rg 'public-http-redirect|raspisatr-|keycloak-public|grafana-external'
# Ожидаемо: 5 маршрутов, все Accepted=True ResolvedRefs=True
```

CRD Gateway API отдельными файлами **не хранятся в git**: на нодах, установленных
из preseed, они лежат в `/opt/offline/gateway-api/standard-install.yaml`
(см. [`../../images/onprem/README.md`](../../images/onprem/README.md)).

## Схема

```
LAN-клиент ──► MikroTik ──BGP /32──► LB-IP 192.168.88.200–240   (клиент из другой подсети)
LAN-клиент ──ARP (L2-анонс)──────────────────────► LB-IP        (клиент из 192.168.88.0/24)
                                       │  (Cilium LB IPAM / L2-анонс)
                                       ▼
                          Service cilium-gateway-http-gateway
                          (создаёт cilium-operator по Gateway)
                                       │  eBPF/TPROXY
                                       ▼
                          cilium-envoy (L7) ──► HTTPRoute ──► Service nginx
                                       │
                              Λ cilium-operator (GatewayClass cilium, статусы)
```

Два механизма публикации LB-IP, и они не заменяют друг друга: BGP-анонс видит
только MikroTik (клиенты из **других** подсетей), а клиент из той же
`192.168.88.0/24`, что и ноды, ARP-ит LB-IP напрямую — для него нужны
**L2-анонсы** (`k8s/cilium/l2-announcement-policy.yaml`,
[`../cilium/README.md`](../cilium/README.md) → «L2-анонсы LB-IP»).

Для каждого `Gateway` Cilium создаёт `Service type=LoadBalancer` с именем
`cilium-gateway-<имя-gateway>` в namespace Gateway. Адрес берётся из пула
`192.168.88.200–240`; BGP-анонс включается меткой `bgp: advertise` на этом
Service (в примере — через `spec.infrastructure.labels`).

## Предварительные требования

1. Кластер поднят, Cilium установлен с `kubeProxyReplacement=true`
   (уже в [`../cilium/values.yaml`](../cilium/values.yaml)) — обязательное
   условие Cilium Gateway API.
2. Cilium LB IPAM и BGP Control Plane настроены
   ([`../cilium/README.md`](../cilium/README.md)): пул `192.168.88.200–240`,
   `CiliumBGPAdvertisement` с `matchLabels: bgp=advertise`.
3. Установлены **CRD Gateway API v1.6.3** (раздел «Установка», шаг 1).
4. Образы `quay.io/cilium/cilium` и `quay.io/cilium/cilium-envoy` есть в
   containerd — они уже в [`../../images/common/images.list`](../../images/common/images.list),
   отдельных образов для Gateway API не требуется.
5. Для примера: ноды должны получить образ `nginx:stable-alpine3.24` (как в
   `httproute-example.yaml`). В [`../../images/common/images.list`](../../images/common/images.list)
   его нет — либо залейте в private registry `192.168.88.210:5000`
   ([`../../k8s/registry/README.md`](../../k8s/registry/README.md)) и
   укажите в манифесте `192.168.88.210:5000/nginx:stable-alpine3.24`, либо
   оставьте имя из Docker Hub, если у нод есть выход в интернет.

## Установка

Порядок важен: **сначала CRD**, потом включение Gateway API в Cilium, потом
ресурсы.

### 1. CRD Gateway API v1.6.3

На ноде из preseed (закрытый контур, без сети):

```bash
kubectl apply --server-side -f /opt/offline/gateway-api/standard-install.yaml
```

Если CRD-файла на ноде нет (golden-образ или обычная установка) и у рабочей
машины есть интернет:

```bash
kubectl apply --server-side \
  -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.6.3/standard-install.yaml
```

### 2. Включить Gateway API в Cilium

В [`../cilium/values.yaml`](../cilium/values.yaml) уже задано
`gatewayAPI.enabled: true`. Примените релиз и перезапустите оператор/агенты,
чтобы контроллер подхватил CRD:

```bash
cd k8s/cilium
helm upgrade --install cilium cilium/cilium --version 1.20.5 \
  --namespace kube-system -f values.yaml

kubectl -n kube-system rollout restart deployment/cilium-operator
kubectl -n kube-system rollout restart ds/cilium
```

Cilium сам создаёт `GatewayClass cilium` (`gatewayClass.create: auto` — дефолт
чарта), когда CRD установлены.

### 3. Применить пример

```bash
kubectl apply -f k8s/gateway-api/httproute-example.yaml
```

## Проверка

```bash
# CRD установлены
kubectl api-resources | grep gateway.networking.k8s.io

# GatewayClass принят Cilium
kubectl get gatewayclass cilium

# Gateway получил адрес из пула и запрограммирован
kubectl -n gateway-demo get gateway http-gateway
kubectl -n gateway-demo get httproute nginx-route

# Service, созданный Cilium для Gateway
kubectl -n gateway-demo get svc cilium-gateway-http-gateway

# запрос через LB-IP (адрес — из колонки ADDRESS Gateway)
GW=$(kubectl -n gateway-demo get gateway http-gateway \
  -o jsonpath='{.status.addresses[0].value}')
curl -fsS "http://${GW}/" | head -5
```

Ожидаемо: `kubectl get gatewayclass cilium` — `ACCEPTED: True`; у Gateway
`CLASS=cilium`, `ADDRESS` из `192.168.88.200–240`, `PROGRAMMED=True`; `HTTPRoute`
принят; `curl` отдаёт стартовую страницу nginx. Если `ADDRESS` пуст или
`PROGRAMMED=False` — см. «Диагностика».

Запрос `curl` выполняйте **с машины в LAN** (`192.168.88.0/24`): ARP на LB-IP
отвечают L2-анонсы Cilium. `ping` на LB-IP может не отвечать даже при рабочем
маршруте — ICMP до LB-IP не проксируется через `cilium-envoy`, проверяйте
`curl`. Если `curl` висит, а `nodePort` отдаёт `200` — проблема в ARP/L2-анонсе,
см. «Диагностика».

## Как выдать маршрут приложению

Минимальный `HTTPRoute` к сервису в том же namespace:

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: my-app
  namespace: gateway-demo
spec:
  parentRefs:
    - name: http-gateway        # Gateway, слушающий :80
  hostnames:
    - app.homelab.local
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /
      backendRefs:
        - name: my-app           # Service в том же namespace
          port: 80
```

Требования:

- backend — обычный `Service` (ClusterIP) в namespace, разрешённом слушателем
  (`allowedRoutes.namespaces.from: Same` в примере; для других namespace —
  `from: Selector` + метка namespace);
- `parentRefs.name` — имя `Gateway`, а не `GatewayClass`;
- внешний адрес, BGP- и L2-анонс наследуются от `Gateway`; отдельный
  `Service type=LoadBalancer` приложению не нужен.

## Полезные параметры

| Объект / поле | Значение | Комментарий |
| --- | --- | --- |
| `Gateway.spec.gatewayClassName` | `cilium` | класс создаёт Cilium; другие классы не программируются |
| `Gateway.spec.listeners[].protocol/port` | `HTTP`/`80` | для HTTPS добавьте `TLS`-listener и `certificateRefs` |
| `Gateway.spec.addresses` | `IPAddress` из пула | фиксирует LB-IP (иначе LB IPAM выдаст свободный) |
| `Gateway.spec.infrastructure.labels` | `bgp: advertise` | переносится на сгенерированный Service → BGP-анонс |
| `CiliumGatewayClassConfig.spec.httpOptions.grpcWebTranslation.enabled` | `false` | `GatewayClass cilium` → `parametersRef` `cilium-homelab` (`k8s/cilium/cilium-gateway-class-config.yaml`): gRPC-web-запросы идут в бэкенд как есть (без трансляции в gRPC), нужны для `argocd login --grpc-web` — [`../cilium/README.md`](../cilium/README.md) → «gRPC-web через Gateway» |
| `HTTPRoute.spec.hostnames` | FQDN | без него маршрут матчит любой Host |
| `HTTPRoute.spec.rules[].backendRefs` | `Service:port` | backend должен существовать, иначе `ResolvedRefs=False` |

## Диагностика

| Симптом | Причина и решение |
| --- | --- |
| `cilium-operator`: `Required GatewayAPI resources are not found` | не применены CRD Gateway API — шаг 1 установки |
| `kubectl get gatewayclass cilium` → `NotFound` | CRD стоят, но Cilium без `gatewayAPI.enabled=true` или не перезапущен: `helm upgrade` + `rollout restart deployment/cilium-operator` |
| Gateway без `ADDRESS`, `PROGRAMMED=False` | LB IPAM не выдал IP или слушатель не принят: `kubectl -n gateway-demo describe gateway http-gateway`, проверьте пул `kubectl get ciliumloadbalancerippools` |
| `HTTPRoute` `ResolvedRefs=False`, `BackendNotFound` | неверное имя/порт Service или он в другом namespace без `ReferenceGrant` |
| `curl` на LB-IP → `connection refused` | IP не анонсирован по BGP: проверьте метку на Service `kubectl -n gateway-demo get svc cilium-gateway-http-gateway --show-labels`; если метки `bgp=advertise` нет — добавьте: `kubectl -n gateway-demo label svc cilium-gateway-http-gateway bgp=advertise --overwrite`; затем `kubectl get ciliumbgpadvertisements`, маршрут на MikroTik |
| `curl`/`ping` на LB-IP **висит** (`curl: (28)` timeout), `arp -n 192.168.88.200` → `(incomplete)` | клиент в той же L2-сети ARP-ит LB-IP напрямую, а **L2-анонсы выключены** — BGP-анонс `/32` видит только MikroTik и тут не помогает. Сначала убедитесь, что дело в ARP: `curl http://192.168.88.11:<nodePort>/` (порт — из `kubectl -n gateway-demo get svc cilium-gateway-http-gateway`) → `200` значит Envoy/HTTPRoute/backend исправны. Решение: `l2announcements.enabled: true` в [`../cilium/values.yaml`](../cilium/values.yaml) + `helm upgrade` + `kubectl apply -f k8s/cilium/l2-announcement-policy.yaml` — [`../cilium/README.md`](../cilium/README.md) → «L2-анонсы LB-IP»; лидер виден в `kubectl -n kube-system get leases \| grep cilium-l2announce` |
| `curl` отдаёт страницу, а `ping` на LB-IP — нет | норма: ICMP до LB-IP не проксируется через `cilium-envoy`; проверяйте `curl` (и ARP-запись), а не ICMP |
| `404` от Envoy | маршрут не совпал по host/path: `kubectl -n gateway-demo describe httproute nginx-route`, сверьте `hostnames` и `matches` |
| `404 page not found` в ответ на gRPC-web (`Content-Type: application/grpc-web+proto`) через Gateway | `cilium-envoy` транслирует gRPC-web в gRPC, а до бэкенда идёт HTTP/1.1 (TLS-листенер Cilium не согласует ALPN `h2`) — бэкенд не понимает `application/grpc` по HTTP/1.1. Решение: `CiliumGatewayClassConfig` с `httpOptions.grpcWebTranslation.enabled: false` + `GatewayClass.spec.parametersRef` — [`../cilium/README.md`](../cilium/README.md) → «gRPC-web через Gateway» |
| Под nginx `ImagePullBackOff` | образ не залит в registry — см. [`../../k8s/registry/README.md`](../../k8s/registry/README.md) или замените `image` |
| `Gateway API is not enabled` в логах агента | `gatewayAPI.enabled` не применился: `helm -n kube-system get values cilium \| grep -A2 gatewayAPI` |

## Удаление

```bash
# пример целиком (Gateway, HTTPRoute, Service, Deployment, Namespace)
kubectl delete -f k8s/gateway-api/httproute-example.yaml --ignore-not-found
kubectl delete namespace gateway-demo --ignore-not-found

# CRD Gateway API — удалит ВСЕ Gateway/HTTPRoute в кластере
kubectl delete -f /opt/offline/gateway-api/standard-install.yaml --ignore-not-found
```

Откат `CiliumGatewayClassConfig` (вернуть трансляцию gRPC-web по умолчанию):
`kubectl patch gatewayclass cilium --type json -p
'[{"op":"remove","path":"/spec/parametersRef"}]'` и `kubectl delete -f
k8s/cilium/cilium-gateway-class-config.yaml --ignore-not-found` —
[`../cilium/README.md`](../cilium/README.md).

Чтобы полностью выключить Gateway API в Cilium, уберите
`gatewayAPI.enabled: true` из [`../cilium/values.yaml`](../cilium/values.yaml),
примените релиз и перезапустите `cilium-operator`/`cilium`.

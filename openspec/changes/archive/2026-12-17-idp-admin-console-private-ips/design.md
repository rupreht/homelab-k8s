# Design: Доступ к консоли администратора IdP только из приватных сетей

## Целевая среда

- Кластер 3× Intel NUC (kubeadm; Kubernetes v1.36.8 по пину, живой v1.36.7), etcd-кворум 2/3, namespace `keycloak`.
- IdP Keycloak 26.8.1 (`Deployment/keycloak`, Service `keycloak-http`), Gateway API v1.6.3, Cilium 1.20.5 (`gatewayAPI.enabled=true`, `l7Proxy` через cilium-envoy).
- Gateway `keycloak-gateway` (`gatewayClassName: cilium`, LB-IP `192.168.88.211`, `bgp: advertise`), HTTPRoute `keycloak` на `sso.homelab.lan`.

## Пины и поставка (закрытый контур)

- Новые образы, чарты и версии не добавляются: `keycloakx 7.4.0` / Keycloak `26.8.1`, Cilium `1.20.5`, Gateway API v1.6.3.
- Добавляется только декларативный ресурс Cilium (`CiliumClusterwideNetworkPolicy`) и правка values/документации; офлайн-поставка не меняется.

## Решение

Убрать из `k8s/keycloak/values.yaml` правило `/admin` с `URLRewrite` (HTTPRoute снова маршрутизирует `/` в `keycloak-http`) и ограничить `/admin` на уровне L7-политики Cilium для `reserved:ingress`:

```yaml
apiVersion: cilium.io/v2
kind: CiliumClusterwideNetworkPolicy
metadata:
  name: keycloak-admin-private-only
spec:
  endpointSelector:
    matchExpressions:
      - key: reserved:ingress
        operator: Exists
  egress:
    - toEntities: [cluster, host]
    - toCIDRSet: [{cidr: 127.0.0.0/8}, {cidr: "::1/128"}]
  ingress:
    - fromCIDRSet: [10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 127.0.0.0/8, fc00::/7, fe80::/10, ::1/128]
      toPorts: [{ports: [80/TCP, 443/TCP, 10000-20000/TCP], rules: {http: [{path: ".*"}]}}]
    - fromEntities: [cluster, host, ingress]
      toPorts: [{ports: [80/TCP, 443/TCP, 10000-20000/TCP], rules: {http: [{path: ".*"}]}}]
    - fromEntities: [all]
      toPorts: [{ports: [80/TCP, 443/TCP, 10000-20000/TCP], rules: {http: [{path: "^/($|[^a].*|a($|[^d].*)|ad($|[^m].*)|adm($|[^i].*)|admi($|[^n].*)|admin[^/].*)$"}]}}]
```

(YAML в манифесте — в штатном многострочном виде; `ports` включает диапазон
`endPort: 20000`.) Почему так:

- Cilium Ingress/Gateway API присваивает трафику ingress identity `reserved:ingress` и применяет L7-политику по исходному IP клиента (документация Cilium «Ingress and Network Policy» / «Source IP Visibility»); `fromCIDRSet` проверяет source IP до Envoy-маршрутизации.
- Gateway API не умеет матчить source IP в `HTTPRoute`, а фильтра `deny` нет; L7-политика Cilium на `reserved:ingress` даёт allowlist по source CIDR и пути без нового прокси и образов.
- Второе правило с `fromEntities: all` и регексом, исключающим только пути `/admin` и `/admin/...` (совпадает с `pathSeparatedPrefix: /admin` в Envoy), сохраняет доступ к `/realms/...`, `/resources/...`, `/` и другим путям для всех.
- Приватный источник матчится первым правилом (`path: ".*"`) и получает обычное поведение Keycloak: `/admin` → `302` на вход, `/admin/realms/...` → `401` без токена.
- Публичный источник не матчит первое правило по CIDR и не матчит второе по пути → Envoy отвечает `403`.
- `fromCIDRSet` и `fromEntities` нельзя смешивать в одном `ingress`-правиле (Cilium 1.20.5 ставит policy `Invalid`: `combining FromCIDRSet and FromEntities is not supported yet`), поэтому правила разделены; `cluster`/`host`/`ingress` нужны для запросов с нод/подов (их IP приватные, но Cilium различает их по identity, а не CIDR).
- Политика на `reserved:ingress` включает default-deny и на egress, поэтому явно разрешены `egress` к `cluster`/`host` и loopback (`127.0.0.0/8`, `::1/128`).
- Локальные запросы с нод Cilium TPROXY перенаправляет в cilium-envoy на loopback-порт из диапазона proxy-портов `10000-20000` (`cilium-dbg status`: `10000 redirects active on ports 10000-20000`), поэтому в `toPorts` добавлен `endPort: 20000`; без него запросы с нод получают `403`.
- IPv6-аналоги приватных диапазонов: ULA `fc00::/7`, link-local `fe80::/10`, loopback `::1/128`; IPv4 loopback `127.0.0.0/8` добавлен для полноты.

## Сетевые требования

- DNS `sso.homelab.lan` → `192.168.88.211`, LB-IP, BGP/L2-анонсы, TLS-сертификат и ports 80/443 не меняются.
- HTTPRoute `keycloak` возвращается к одному правилу `/`; правило `/admin` с `URLRewrite` удаляется.
- Policy действует на `reserved:ingress` (весь Cilium Gateway/Ingress трафик) и разрешает порты 80/443; другие порты ingress при необходимости добавляются в политику явно.
- `kubectl port-forward svc/keycloak-http 18080:80` остаётся резервным внутренним доступом.

## Порядок применения

1. Обновить `k8s/keycloak/values.yaml` (убрать правило `/admin`).
2. Применить HTTPRoute без `helm upgrade` (в релизе `keycloak` StatefulSet удалён):
   ```bash
   helm template keycloak codecentric/keycloakx --version 7.4.0 \
     --namespace keycloak -f k8s/keycloak/values.yaml \
     --show-only templates/httproute.yaml | kubectl apply -f -
   ```
3. Применить политику:
   ```bash
   kubectl apply -f k8s/keycloak/ciliumnetworkpolicy-admin-private.yaml
   ```
4. Проверить из LAN: `/admin/` → `302`, `/admin/realms/homelab/events` → `401`, discovery → `200`; проверить отказ с неприватного источника (в тесте — временная политика без LAN-CIDR → `403`, затем финальная политика).

## Откат

- Удалить политику: `kubectl delete ciliumclusterwidenetworkpolicy keycloak-admin-private-only --ignore-not-found`; при необходимости вернуть правило `/admin` в `values.yaml` и применить HTTPRoute тем же `helm template --show-only`. Новых Secret/PVC/DNS-записей нет; остаётся только штатный HTTPRoute и Gateway.

## Риски

- **SNAT на MikroTik:** если WAN-трафик к `sso.homelab.lan` маскируется в приватный адрес, он будет выглядеть приватным и политика его пропустит; это ограничение IP-allowlist, вне области изменения.
- **Область действия `reserved:ingress`:** политика глобальна для всех Cilium Gateway/Ingress; правило non-admin пропускает любые хосты/пути вне `/admin`. В `toPorts` разрешены 80/443 и диапазон proxy-портов Cilium `10000-20000` (иначе локальные запросы с нод не работают); при смене `proxyPort`-диапазона в Cilium политику нужно обновить.
- **Кворум etcd/TopoLVM/ёмкость `nuc3`:** поды, тома и control-plane не меняются; политика применяется в Cilium eBPF/Envoy без рестарта подов.
- **Проверка публичного источника:** в лаборатории нет публичного IP; отказ проверяется временным сужением приватных CIDR в политике (LAN-адрес исключается → `403`) с немедленным возвратом финального манифеста.

## Проверка принципов проекта

| Гейт | Статус | Подтверждение |
| --- | --- | --- |
| Spec-First | выполнено | создан change `idp-admin-console-private-ips` с proposal/spec/design/tasks |
| Воспроизводимость и пины | выполнено | пины не меняются; новых образов/чартов нет |
| Идемпотентность и обратимость | выполнено | `kubectl apply` HTTPRoute и policy идемпотентен; откат — delete policy/вернуть правило |
| Проверяемость | выполнено | сценарии проверяются `curl` (`302`/`401`/`200`/`403`) и `kubectl get ccnp` |
| Документация на русском, без секретов | выполнено | README/plan/versions обновляются, секретов нет |
| Кворум etcd / TopoLVM / ёмкость `nuc3` | не затронуто | нет изменений подов, томов и нод |
| Учёт сложности | не требуется | одна штатная политика Cilium + откат правила HTTPRoute |

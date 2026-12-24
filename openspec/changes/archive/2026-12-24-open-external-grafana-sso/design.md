# Design

## Context

См. proposal.md — Why. Состояние на 24.12.2026 (до change):

- Cilium 1.20.5, Gateway API включён, LB IPAM пул `192.168.88.200–240`; занятые
  LB-IP: `.210` registry, `.211` `keycloak-gateway`, `.212`
  `monitoring-gateway`, `.213` `argocd-gateway`, `.214` `raspisatr-gateway`
  (в ходе change переименован в `public-gateway` и перенесён в `gateway-api`, D8).
- `raspisatr-gateway` (ns `gateway-system`, `.214`, Application `raspisatr`,
  `k8s/raspisatr/gateway.yaml`): listeners :80 и :443 с
  hostname `*.homelab.rupreht.ru`, TLS Secret `raspisatr-tls` (cert-manager
  `Certificate` с SAN `*.homelab.rupreht.ru`, ClusterIssuer `letsencrypt-prod`,
  DNS-01 Cloudflare, продление за 30 дней); `allowedRoutes.namespaces.from:
  Selector` — только `dev-raspisatr`. Wildcard-редирект `raspisatr-http-redirect`
  (`*.homelab.rupreht.ru` → 301 HTTPS) уже покрывает любой хост зоны; TLS —
  `k8s/raspisatr/tls/letsencrypt.yaml` (тоже в Application `raspisatr`).
- Публичный DNS (Cloudflare, DNS only): A `raspisatr.homelab.rupreht.ru` и
  wildcard A `*.homelab.rupreht.ru` → WAN-IP; значит `sso.homelab.rupreht.ru`
  и `grafana.homelab.rupreht.ru` уже резолвятся в WAN-IP.
- MikroTik: ровно 2 dst-nat (`<WAN-IP>:80/:443` → `.214`) и 2 forward accept
  для `.214:80/:443` (комментарий `public ingress`); остальной WAN закрыт.
  WAN-hairpin из LAN не работает (проверено: TLS handshake failure при
  подключении с ноутбука в LAN к WAN-IP).
- MikroTik LAN DNS (`192.168.88.1`, он же nameserver нод и форвардер CoreDNS):
  static A `sso.homelab.lan → .211`, `grafana.homelab.lan → .212`,
  `alertmanager.homelab.lan → .212`, `hubble.homelab.lan → .212`,
  `raspisatr.homelab.rupreht.ru → .214`.
- Keycloak (ns `keycloak`, Deployment `keycloak`, 1 реплика, под на `nuc2`):
  `--hostname=https://sso.homelab.lan`; Gateway `keycloak-gateway` (`.211`,
  `sso.homelab.lan`, TLS Secret `keycloak-tls` от `homelab-ca`); `KC_PROXY_HEADERS=forwarded`,
  `KC_HTTP_ENABLED=true`; HTTPRoute `keycloak` c фильтром
  `Forwarded: host=sso.homelab.lan;proto=https`.
- Grafana (ns `monitoring`, StatefulSet `grafana`, под на `nuc2`):
  `server.root_url: https://grafana.homelab.lan/`; `auth.generic_oauth` —
  `auth_url`/`token_url`/`api_url`/`signout_redirect_url` на
  `https://sso.homelab.lan`, `tls_client_ca =
  /etc/grafana/certs/homelab-ca.crt` (ConfigMap `grafana-oauth-ca`, ключ
  `homelab-ca.crt`); Gateway `monitoring-gateway` (`.212`, `grafana.homelab.lan`,
  TLS от `homelab-ca`).
- Argo CD (ns `argocd`): `oidc.config` issuer `https://sso.homelab.lan/realms/homelab`,
  `rootCA` — `homelab-ca`; URL `https://argocd.homelab.lan`.
- API-сервер: structured authentication `--authentication-config`
  (`/etc/kubernetes/oidc/authentication-config.yaml` на всех 3 нодах): issuer
  `https://sso.homelab.lan/realms/homelab`, `certificateAuthority` — PEM
  `homelab-ca`.
- `keycloak-admin-private-only` (CiliumClusterwideNetworkPolicy на
  `reserved:ingress`): `/admin` и `/admin/...` разрешены только приватным
  CIDR/нодам/подам, с остальных адресов — `403`; `/realms/...` разрешены всем.
  Политика глобальна для всех Cilium Gateway, значит действует и на `.214`.
- Realm `homelab` (`k8s/keycloak/realm-homelab.json` и живой): `passwordPolicy
  length(12)`, brute-force protection не включён; клиент `grafana` —
  redirect `https://grafana.homelab.lan/login/generic_oauth`,
  `post.logout.redirect.uris` `https://grafana.homelab.lan/*`.

## Goals / Non-Goals

**Goals:**

- `https://sso.homelab.rupreht.ru` и `https://grafana.homelab.rupreht.ru`
  доступны из интернета и из LAN через публичный Gateway `public-gateway` `.214`
  (бывший `raspisatr-gateway`, перенесён из `raspisatr` в `gateway-api`) с
  wildcard Let's Encrypt сертификатом; без новых LB-IP, NAT-правил, образов
  и чартов.
- Публичный Gateway принадлежит `gateway-api` (Application `gateway-api`,
  `k8s/gateway-api/`), а не `raspisatr`.
- Единый OIDC issuer `https://sso.homelab.rupreht.ru/realms/homelab` для
  kube-apiserver, kubelogin, Argo CD и Grafana; доверие TLS — ISRG Root X1.
- `/admin` Keycloak (и server-admin Grafana `/admin*`) с публичных адресов
  закрыты; LAN-доступы (`*.homelab.lan`) и break-glass учётки сохраняются.
- Воспроизводимость из git: маршруты, DNS `.rsc`, значения Helm, realm,
  authentication-config, документация, спеки.

**Non-Goals:**

- kubectl/API снаружи (остаётся VIP `192.168.88.2:6443`), VPN, allowlist IP.
- Публикация Alertmanager/Hubble/Argo CD UI; удаление `.211`/`.212`.
- Новые пины, образы, чарты, сертификаты; изменение MikroTik NAT.
- Переименование Certificate/Secret `raspisatr-tls` → `public-gateway-tls`: имя
  историческое, SAN `*.homelab.rupreht.ru` покрывает всю зону, перевыпуск
  сертификата не требуется.

## Decisions

### D1. Новые маршруты — на публичном Gateway `public-gateway` `.214`

Gateway `public-gateway` (бывший `raspisatr-gateway`, `k8s/gateway-api/public-gateway.yaml`,
D8) — единственная публичная точка входа `.214`. Расширяем `allowedRoutes` обоих
wildcard-listener'ов: селектор по метке namespace `kubernetes.io/metadata.name`
через `matchExpressions` `In` `[gateway-system, dev-raspisatr, monitoring,
keycloak]` (у `matchLabels` нельзя перечислить несколько значений). Новые
HTTPRoute размещаются в namespace своих сервисов (управляются их Argo CD
Applications):

- `k8s/keycloak/httproute-public.yaml` — `keycloak-public` в ns `keycloak`:
  hostname `sso.homelab.rupreht.ru`, parentRef `public-gateway`
  (`gateway-system`, listener `https-homelab-rupreht`), путь `/` →
  `keycloak-http:80`, фильтр `RequestHeaderModifier` `Forwarded:
  host=sso.homelab.rupreht.ru;proto=https` (как у LAN-маршрута);
- `k8s/monitoring/grafana-external-route.yaml` — `grafana-external` в ns
  `monitoring`: hostname `grafana.homelab.rupreht.ru`, тот же parentRef, путь
  `/` → `grafana:80`.

HTTP→HTTPS 301 для обоих имён даёт wildcard-маршрут `public-http-redirect`
(`gateway-system`, hostname `*.homelab.rupreht.ru` на listener
`http-homelab-rupreht`), переехавший вместе с Gateway в gateway-api. Новых
`ReferenceGrant` не нужно: backend Service в том же namespace, что HTTPRoute;
parentRef на Gateway в другой namespace разрешён при подходящем `allowedRoutes`.
`apps/keycloak/application.yaml` и `apps/monitoring-gateway/application.yaml`
получают новые файлы в `directory.include`.

Альтернативы: (а) отдельный Gateway/LB-IP под публичный мониторинг — новый
IP из пула + новые dst-nat/forward правила MikroTik + отдельный сертификат;
отклонено; (б) HTTPRoute'ы в `gateway-system` с ReferenceGrant на сервисы
`monitoring`/`keycloak` — лишняя сущность и ломает владение манифестами
приложениями; отклонено.

### D2. Каноническое имя IdP — `https://sso.homelab.rupreht.ru`

Issuer OIDC обязан быть доступен внешнему браузеру, поэтому
`--hostname=https://sso.homelab.rupreht.ru` в `k8s/keycloak/deployment.yaml` и
`k8s/keycloak/values.yaml`. Один рестарт пода Keycloak (~45 с).

- API-сервер: `k8s/access/authentication-config.yaml` — `issuer.url:
  https://sso.homelab.rupreht.ru/realms/homelab`, `certificateAuthority` — PEM
  ISRG Root X1 (`k8s/keycloak/tls/letsencrypt-root-x1.crt`); файл копируется на
  все ноды в `/etc/kubernetes/oidc/authentication-config.yaml`, apiserver'ы
  перезапускаются по одной ноде (`nuc2` → `nuc3` → `nuc1`).
- Argo CD: `k8s/argocd/values.yaml` — `oidc.config.issuer` публичный,
  `rootCA` — ISRG Root X1; redirect URI клиента `argocd`
  (`https://argocd.homelab.lan/auth/callback`) не меняется.
- kubelogin: `k8s/access/kubeconfig-dev.template.yaml` —
  `--oidc-issuer-url=https://sso.homelab.rupreht.ru/realms/homelab`.

LAN-алиас `sso.homelab.lan` (`.211`, `keycloak-gateway`, TLS `homelab-ca`)
остаётся: запросы обслуживает тот же Keycloak (URL'ы генерируются с
каноническим hostname и ведут на публичное имя, которое в LAN резолвится в
`.214` — D5). Прежние OIDC-токены с issuer `sso.homelab.lan` после смены
отклоняются — требуется перелогин.

Альтернативы: (а) оставить `--hostname=https://sso.homelab.lan` — внешний
браузер не откроет issuer, OIDC-вход Grafana невозможен; (б) два Keycloak/два
realm — новая ёмкость и БД; отклонено.

### D3. Grafana: canonical URL и OIDC-клиент

- `k8s/monitoring/kube-prometheus-stack-values.yaml`:
  `server.root_url: https://grafana.homelab.rupreht.ru/`,
  `auth_url`/`token_url`/`api_url`/`signout_redirect_url` → `sso.homelab.rupreht.ru`,
  `tls_client_ca: /etc/grafana/certs/letsencrypt-root-x1.crt`.
- ConfigMap `grafana-oauth-ca` (монтируется в `/etc/grafana/certs`) —
  ключ `letsencrypt-root-x1.crt` из `k8s/keycloak/tls/letsencrypt-root-x1.crt`
  (старый `homelab-ca.crt` можно оставить в ConfigMap до следующего
  helm upgrade; новый values ссылается только на `letsencrypt-root-x1.crt`).
- Realm `homelab` (git `realm-homelab.json` и живой realm через Admin API):
  клиент `grafana` — `redirectUris` +=
  `https://grafana.homelab.rupreht.ru/login/generic_oauth`,
  `post.logout.redirect.uris` += `https://grafana.homelab.rupreht.ru/*`
  (LAN-URI остаются для `.lan`-алиаса и отката). `post_logout_redirect_uri` в
  `signout_redirect_url` — публичный.
- LAN-маршрут `grafana.homelab.lan` на `.212` и сертификат `grafana-tls`
  остаются; после смены `root_url` Grafana строит ссылки и redirect_uri от
  публичного адреса, `.lan` работает как алиас.

### D4. TLS-доверие к IdP — ISRG Root X1 (Let's Encrypt)

Сертификат на `.214` — wildcard `*.homelab.rupreht.ru` от Let's Encrypt
(ISRG Root X1, цепочка leaf → YR2 → Root YR → ISRG Root X1), продлевается
cert-manager. Публичный корневой сертификат ISRG Root X1 (не секрет, как и
`homelab-ca.crt`) кладётся в `k8s/keycloak/tls/letsencrypt-root-x1.crt`
(источник — `/etc/ssl/certs/ISRG_Root_X1.pem` ноды, SHA-256
`96:BC:EC:06:...:08:C6`) и используется в `authentication-config.yaml`,
`oidc.config.rootCA` Argo CD и `tls_client_ca` Grafana. `homelab-ca` остаётся
для внутреннего TLS пода Keycloak (`keycloak-tls`) и LAN-гейтвеев
`.211`/`.212`/`.213`.

### D5. MikroTik LAN DNS для публичных имён

WAN-hairpin на MikroTik не работает, поэтому LAN-клиенты, ноды, CoreDNS
(форвардит на `192.168.88.1`), kube-apiserver, Grafana и Argo CD должны
резолвить публичные имена в `.214` локально. Два новых идемпотентных `.rsc` по
образцу `dns-static-raspisatr.rsc`:

- `mikrotik/dns-static-sso.rsc`: `sso.homelab.rupreht.ru → 192.168.88.214`;
- `mikrotik/dns-static-grafana-public.rsc`:
  `grafana.homelab.rupreht.ru → 192.168.88.214`.

Публичный DNS (Cloudflare wildcard) и правила MikroTik NAT/forward не
меняются.

### D6. Безопасность публичной поверхности

- `/admin` Keycloak с публичных адресов — `403` (существующая
  `keycloak-admin-private-only`; политика глобальна для `reserved:ingress`,
  ничего не меняем, только проверяем). Та же политика закрывает `/admin*` на
  Grafana для внешних IP — server-admin Grafana остаётся LAN-only, что
  соответствует ролям (`isGrafanaAdmin` через OIDC не выдаётся).
- Brute-force protection realm `homelab`: `"bruteForceProtected": true`
  (`failureFactor: 30`, `waitIncrementSeconds: 60`, `maxFailureWaitSeconds:
  900`, `maxDeltaTimeSeconds: 43200`, `permanentLockout: false`) — в
  `realm-homelab.json` и в живом realm через Admin API.
- Grafana anonymous не включён (дефолт), `role_attribute_strict: true`,
  `allow_assign_grafana_admin: false` — без изменений; локальный `admin` —
  break-glass.
- Секретов в git нет; публичные сертификаты CA — можно.

### D7. `raspisatr` не затронут

Маршруты `raspisatr.homelab.rupreht.ru` и их пути не меняются; новые хосты
получают свои HTTPRoute, чужие хосты зоны по-прежнему `404`.

### D8. Gateway перенесён из `raspisatr` в `gateway-api` и переименован в `public-gateway`

Публичный Gateway `.214` обслуживает уже три приложения (raspisatr, Keycloak,
Grafana), поэтому его владение переносится из Application `raspisatr` в новый
Application `gateway-api` (`apps/gateway-api/application.yaml`, путь
`k8s/gateway-api`, `directory.include: '{public-gateway.yaml,tls/letsencrypt.yaml}'`,
destination `gateway-system`):

- `k8s/gateway-api/public-gateway.yaml` — Gateway `public-gateway` (ns
  `gateway-system`, LB-IP `.214`, `bgp: advertise`, wildcard-listener'ы,
  `allowedRoutes` D1) и HTTPRoute `public-http-redirect` (wildcard 80→443 301,
  ns `gateway-system`);
- `k8s/gateway-api/tls/letsencrypt.yaml` — перенесённый из
  `k8s/raspisatr/tls/` ClusterIssuer `letsencrypt-prod` + Certificate
  `raspisatr-tls` (имя Certificate/Secret сохранено — D2 Non-Goals; Secret
  читает listener);
- `k8s/raspisatr/http-routes.yaml` (бывший `k8s/raspisatr/gateway.yaml`) — только
  HTTPRoute `raspisatr-webui` и `raspisatr-api` с parentRef `public-gateway`;
  `k8s/raspisatr/kustomization.yaml` больше не содержит Gateway и TLS;
- `apps/homelab-project.yaml` — комментарий про `gateway-system` (destination
  уже разрешён); `apps/raspisatr/application.yaml` — комментарий.

Живое переключение: удалить Gateway `raspisatr-gateway` (освобождает `.214`),
затем сразу применить `public-gateway.yaml`, `http-routes.yaml`,
`httproute-public.yaml`, `grafana-external-route.yaml` и удалить старый
HTTPRoute `raspisatr-http-redirect`; окно недоступности публичного входа —
секунды (Cilium LB IPAM переназначает `.214` новому Service
`cilium-gateway-public-gateway`). MikroTik NAT/forward, DNS и TLS Secret не
меняются. Альтернатива — оставить Gateway в `raspisatr` — отклонена: публичный
Gateway становится общим инфраструктурным объектом, а не частью тенанта.

## Целевая среда

3× NUC (Debian 13.8, kubeadm v1.36.8, все control-plane), Cilium 1.20.5,
cert-manager v1.21.3, Keycloak 26.8.1 (`codecentric/keycloakx` 7.4.0),
kube-prometheus-stack 96.8.1 (Grafana 13.4.0), argo-cd 10.20.12 (v3.6.6),
MikroTik RouterOS, Cloudflare DNS зоны `rupreht.ru` (DNS only).

## Пины и поставка (закрытый контур)

Новых образов, чартов и версий нет — переиспользуются установленные
(пины в `docs/versions.md`): cert-manager v1.21.3 / ClusterIssuer
`letsencrypt-prod`, Keycloak 26.8.1, Grafana 13.4.0 (kube-prometheus-stack
96.8.1), argo-cd 10.20.12, Cilium 1.20.5. ISRG Root X1 — публичный
сертификат из `/etc/ssl/certs/ISRG_Root_X1.pem` ноды (Debian ca-certificates),
не образ/чарт. Изменения конфигурации применяются `kubectl apply`/`helm
upgrade --install` из локальных чартов/репозиториев, новых загрузок из
интернета не требуется; закрытый контур не нарушается.

## Сетевые требования

- WAN: без изменений — MikroTik dst-nat `<WAN-IP>:80/:443 → .214:80/:443` и
  forward accept только для `.214:80/:443`; остальные порты и LB-IP закрыты.
- LAN DNS (MikroTik): +2 static A (`sso`/`grafana`.homelab.rupreht.ru → `.214`).
- Внутрикластерно: Envoy `.214` → `keycloak/keycloak-http:80`,
  `monitoring/grafana:80`; kube-apiserver/Argo CD/Grafana → `.214:443` по
  публичным именам (через LAN DNS).
- Ingress-политика `keycloak-admin-private-only` не меняется.

## Порядок применения

Все шаги идемпотентны; API-сервер — по одной ноде.

1. MikroTik: импортировать `mikrotik/dns-static-sso.rsc` и
   `mikrotik/dns-static-grafana-public.rsc`; проверить `getent hosts
   sso.homelab.rupreht.ru` на ноде → `192.168.88.214`.
2. Git/кластер (US1): удалить старый Gateway `kubectl -n gateway-system delete
   gateway raspisatr-gateway`, затем применить
   `k8s/gateway-api/public-gateway.yaml`, `k8s/raspisatr/http-routes.yaml`,
   `k8s/keycloak/httproute-public.yaml`,
   `k8s/monitoring/grafana-external-route.yaml`, удалить старый HTTPRoute
   `kubectl -n dev-raspisatr delete httproute raspisatr-http-redirect`, применить
   обновлённые Applications (`apps/gateway-api`, `apps/keycloak`,
   `apps/monitoring-gateway`, `apps/raspisatr`) и `apps/homelab-project.yaml`.
   Проверить: `kubectl -n gateway-system get gateway public-gateway
   -o jsonpath='{.status.addresses[0].value}'` → `192.168.88.214`;
   `curl --resolve sso.homelab.rupreht.ru:443:192.168.88.214
   https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration`
   → `200` (пока issuer ещё `.lan`); Grafana public host → `302`;
   `raspisatr.homelab.rupreht.ru/app/login` → `200`.
3. Realm (живой + git): включить brute-force protection, добавить redirect и
   post-logout URI клиенту `grafana` (Admin API через
   `https://sso.homelab.rupreht.ru` с `--resolve` на `.214`, токен
   bootstrap-админа из Secret `keycloak-admin`; в вывод не печатать).
4. TLS-доверие и конфиги в git: `k8s/keycloak/tls/letsencrypt-root-x1.crt`,
   `k8s/access/authentication-config.yaml`, `k8s/argocd/values.yaml`,
   `k8s/monitoring/kube-prometheus-stack-values.yaml`,
   `k8s/access/kubeconfig-dev.template.yaml`.
5. Разложить обновлённый `authentication-config.yaml` на все 3 ноды
   (`/etc/kubernetes/oidc/authentication-config.yaml`) — файл начнёт
   действовать после рестарта apiserver.
6. Keycloak: `kubectl apply -f k8s/keycloak/deployment.yaml` (hostname →
   публичный), дождаться rollout; discovery отдаёт issuer
   `https://sso.homelab.rupreht.ru/realms/homelab`.
7. API-сервер: перезапуск по одной ноде `nuc2` → `nuc3` → `nuc1` (атомарная
   подмена манифеста `cp`+`mv`, как в `k8s/access/README.md`), после каждой —
   `kubectl get --raw=/readyz` = `ok`, 3 ноды `Ready`, кворум etcd.
8. Argo CD: `helm upgrade --install argo-cd ... -f k8s/argocd/values.yaml`
   (issuer/rootCA), дождаться rollout `argocd-server`; проверить
   `/auth/login` → `303` на `sso.homelab.rupreht.ru`.
9. Grafana: обновить ConfigMap `grafana-oauth-ca` (ключ
   `letsencrypt-root-x1.crt`), `helm upgrade --install monitoring ... -f
   k8s/monitoring/kube-prometheus-stack-values.yaml`, дождаться rollout
   `grafana-0`; `curl https://grafana.homelab.rupreht.ru/login/generic_oauth`
   → `302` с `redirect_uri` на публичный адрес.
10. Проверки: discovery/issuer, редиректы, `/admin` (LAN `302`, с внешнего
    IP `403`), kubelogin/`kubectl auth whoami` (логин заново), Argo CD/Grafana
    вход (логин заново), WAN-закрытость (6443, `.211`/`.212`/`.213`).
11. Откат: вернуть прежние значения (issuer `sso.homelab.lan`, hostname
    Keycloak, `root_url`, CA `homelab-ca`, `allowedRoutes`/HTTPRoute удалить,
    `.rsc`-записи удалить с MikroTik: `/ip/dns/static remove [find where
    name~"homelab.rupreht.ru"]`). Что остаётся после отката: `raspisatr-tls`
    (Let's Encrypt) и правила `public ingress` `.214` — они существовали до
    change; Keycloak/Grafana/Argo CD требуют перелогина.

## Риски / Trade-offs

- [Смена issuer] → все OIDC-сессии и токены инвалидируются: kubectl, Argo CD,
  Grafana требуют повторного входа; break-glass сертификатный kubeconfig и
  локальный admin Grafana продолжают работать. Окно недоступности OIDC —
  минуты (пока обходятся apiserver'ы по одной ноде).
- [Кворум etcd] → перезапуск kube-apiserver по одной ноде, 2/3 сохраняется;
  после каждой ноды проверка `readyz` и `get nodes`.
- [Ключевой под IdP на `ncu2`] → при рестарте apiserver на ноде с подом
  Keycloak discovery может быть недоступен (ограничение из
  `k8s/access/README.md`); порядок `nuc2` → `nuc3` → `nuc1` и проверка
  готовности Keycloak перед каждым шагом; при необходимости под Keycloak
  переезжает на живую ноду.
- [Публичный IdP] → WAN-атаки/брутфорс: `passwordPolicy length(12)`,
  brute-force protection, `/admin` закрыт с публичных IP, TLS только LE;
  внешние пользователи получают доступ только к OIDC-путям и Grafana.
- [Блокировка `/admin*` на Grafana снаружи] → server-admin Grafana остаётся
  LAN-only (ролями OIDC он и не выдаётся); org Admin/Viewer работают.
- [Hairpin/WAN DNS] → без MikroTik static DNS ноды/поды ходили бы на WAN-IP и
  TLS-хендшейк бы падал; записи добавляются до смены hostname.
- [Переименование Gateway] → удаление `raspisatr-gateway` освобождает `.214`,
  новый `public-gateway` получает IP через несколько секунд: короткое окно
  недоступности публичных хостов (raspisatr/sso/grafana), поды и алертинг не
  затрагиваются; TLS Secret тот же, перевыпуска нет.
- [TopoLVM/ёмкость `nuc3`] → новых подов, PVC и томов нет; переиспользуются
  существующие Keycloak/Grafana/Envoy; ёмкость `nuc3` не затрагивается.
- [Сертификат LE] → продлевается cert-manager автоматически (за 30 дней);
  ручных действий нет; при отказе ACME действующий сертификат живёт 90 дней.

## Проверка принципов проекта

| Гейт | Статус | Комментарий |
| --- | --- | --- |
| Proposal (Why/What/Capabilities/Impact/Вне области) | выполнено | `proposal.md` |
| Specs (SHALL, сценарии с командами) | выполнено | дельты `network/public-ingress`, `access/developer-access`, `access/grafana-sso`; `openspec validate --strict` |
| Design (среда, пины, сеть, порядок/откат, риски, принципы) | выполнено | этот файл |
| Tasks (фазы, команды+ожидаемый вывод, трассировка, Доводка) | выполнено | `tasks.md` |
| Закрытый контур | соблюдено | новых образов/чартов/загрузок нет |
| Секреты вне git | соблюдено | пароли/токены не коммитятся; публичные CA — можно |
| Идемпотентность | соблюдено | `kubectl apply`, `helm upgrade --install`, `.rsc` create-if-missing, PUT realm |
| Кворум etcd 2/3 | соблюдено | apiserver по одной ноде |
| TopoLVM без репликации | не затрагивается | PVC не меняются |
| Ёмкость `nuc3` | не затрагивается | новых подов нет |
| Учёт сложности | не требуется | нарушений принципов нет |

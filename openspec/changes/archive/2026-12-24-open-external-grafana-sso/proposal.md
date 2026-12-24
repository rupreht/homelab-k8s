# Proposal

## Why

Внешним разработчикам нужен вход в Grafana (`grafana.homelab.rupreht.ru`), а
вход в Grafana идёт через Keycloak OIDC — значит снаружи должен быть доступен и
IdP (`sso.homelab.rupreht.ru`). Сейчас оба имени резолвятся в WAN-IP (wildcard
DNS `*.homelab.rupreht.ru`) и WAN :80/:443 уже ведёт на Gateway `.214`, но
Gateway пускает маршруты только из `dev-raspisatr` (`404` для sso/grafana), а
Keycloak жёстко закреплён на LAN-имени `https://sso.homelab.lan` — внешний
браузер разработчика не сможет ни открыть IdP, ни вернуться с OIDC-callback.
Публичный вход `sso.homelab.rupreht.ru` был снят 23.12.2026
(`retire-public-gateway`) вместе с отдельным Gateway `.220`; теперь публикация
делается на уже существующем публичном Gateway `.214` (wildcard
`*.homelab.rupreht.ru`, Let's Encrypt) без новых LB-IP и правил MikroTik.

## What Changes

- Публичный Gateway `.214` переносится из Application `raspisatr`
  (`k8s/raspisatr/gateway.yaml`) в Application `gateway-api`
  (`k8s/gateway-api/public-gateway.yaml`, TLS — `k8s/gateway-api/tls/letsencrypt.yaml`)
  и переименовывается `raspisatr-gateway` → `public-gateway`; wildcard-редирект
  HTTP→HTTPS переезжает туда же (`public-http-redirect`, ns `gateway-system`);
  все HTTPRoute приложений ссылаются на parentRef `public-gateway`;
  `k8s/raspisatr` хранит только маршруты raspisatr (`http-routes.yaml`).
- Gateway `public-gateway` принимает HTTPRoute из namespace `gateway-system`,
  `dev-raspisatr`, `monitoring` и `keycloak` (расширение `allowedRoutes`); новые
  маршруты: `sso.homelab.rupreht.ru → keycloak-http:80` и
  `grafana.homelab.rupreht.ru → grafana:80`; HTTP→HTTPS 301 покрыт
  wildcard-редиректом.
- Канонический hostname IdP меняется на `https://sso.homelab.rupreht.ru`:
  issuer OIDC для kube-apiserver (structured authentication), kubelogin,
  Argo CD и Grafana; Keycloak `--hostname` — новый адрес. Доверие TLS к IdP —
  Let's Encrypt (ISRG Root X1) вместо `homelab-ca`; `homelab-ca` остаётся для
  внутреннего TLS пода и LAN-гейтвея `.211`.
- Grafana: `root_url` → `https://grafana.homelab.rupreht.ru/`, redirect URI и
  post-logout в клиенте `grafana` Keycloak, `tls_client_ca` → ISRG Root X1.
- MikroTik LAN DNS: static A-записи `sso.homelab.rupreht.ru` и
  `grafana.homelab.rupreht.ru` → `192.168.88.214` (LAN-клиенты, ноды и поды
  ходят на публичные имена без WAN-hairpin, который на MikroTik не работает).
- Realm `homelab`: включить brute-force protection; обновить redirect/logout
  URI клиента `grafana` в `realm-homelab.json` и в живом realm.
- LAN-алиасы `sso.homelab.lan` (`.211`) и `grafana.homelab.lan` (`.212`)
  остаются как есть; kubectl/API (`192.168.88.2:6443`) снаружи НЕ открывается.

## Вне области

- Публикация Kubernetes API/kubectl снаружи (kubeconfig остаётся на VIP
  `192.168.88.2:6443`; публичный `kube.homelab.rupreht.ru` не возвращается).
- Публикация Alertmanager UI/API, Hubble UI и Argo CD UI из WAN.
- Allowlist по IP/географии для внешних пользователей: WAN открыт всему
  интернету, защита — аутентификация Keycloak, `passwordPolicy length(12)`,
  brute-force protection и закрытый с публичных IP `/admin` (Keycloak и
  server-admin Grafana).
- VPN/WireGuard, смена LB-IP, новые правила MikroTik dst-nat/forward, новые
  образы/чарты/сертификаты (переиспользуются `public-gateway` и
  `raspisatr-tls`); переименование Certificate/Secret `raspisatr-tls` не входит
  (имя историческое, SAN `*.homelab.rupreht.ru` покрывает всю зону).
- Удаление `keycloak-gateway` `.211` / `monitoring-gateway` `.212` или
  переезд их hostname'ов.

## Capabilities

- `network/public-ingress`: через `.214` публикуются `sso.homelab.rupreht.ru`
  и `grafana.homelab.rupreht.ru`; публично только raspisatr, IdP и Grafana;
  Gateway `.214` называется `public-gateway` и принадлежит `gateway-api`;
  WAN-правила MikroTik не меняются; LAN DNS для публичных имён.
- `access/developer-access`: IdP доступен как `https://sso.homelab.rupreht.ru`
  из LAN, с нод и из интернета; issuer и TLS-доверие API-сервера/Argo CD/
  kubelogin переведены на публичное имя и Let's Encrypt; `/admin` закрыт с
  публичных адресов; kubectl API снаружи закрыт.
- `access/grafana-sso`: Grafana доступна как `https://grafana.homelab.rupreht.ru`,
  OIDC-клиент `grafana` с новым redirect URI, CA — ISRG Root X1, logout на
  публичных адресах; роли/группы и break-glass admin без изменений.

## Impact

- пути: `k8s/gateway-api/{public-gateway.yaml,tls/letsencrypt.yaml,README.md}`,
  `apps/gateway-api/application.yaml`, `k8s/raspisatr/{http-routes.yaml,kustomization.yaml,README.md}`,
  `apps/{raspisatr,homelab-project}.yaml`, `k8s/keycloak/{deployment.yaml,values.yaml,realm-homelab.json,httproute-public.yaml,tls/letsencrypt-root-x1.crt,README.md}`,
  `k8s/monitoring/{kube-prometheus-stack-values.yaml,grafana-external-route.yaml,README.md}`,
  `k8s/access/{authentication-config.yaml,kubeconfig-dev.template.yaml,README.md}`,
  `k8s/argocd/{values.yaml,README.md}`, `apps/keycloak/application.yaml`,
  `apps/monitoring-gateway/application.yaml`,
  `mikrotik/{dns-static-sso.rsc,dns-static-grafana-public.rsc,README.md}`,
  `docs/plan.md`, `docs/versions.md`.
- внешние эффекты: WAN :443 отдаёт `sso.homelab.rupreht.ru` и
  `grafana.homelab.rupreht.ru` (существующий dst-nat `.214`, новых правил нет);
  на MikroTik добавляются две static DNS-записи; Issuer OIDC меняется — все
  существующие OIDC-токены и сессии требуют перелогина; Keycloak и Grafana
  перезапускаются по одному разу; kube-apiserver перезапускается по одной
  control-plane ноде (`nuc2` → `nuc3` → `nuc1`), кворум etcd 2/3 сохраняется;
  переименование Gateway даёт короткое (секунды) окно недоступности публичных
  хостов .214 (LB-IP переназначается новому Service).

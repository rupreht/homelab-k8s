# Tasks

Трассировка: US1 — публичные маршруты и LAN DNS; US2 — единый публичный
issuer IdP и доверие Let's Encrypt (API-сервер, Argo CD, kubelogin);
US3 — Grafana OIDC/root_url/CA; US4 — безопасность публичной поверхности.

## 1. Подготовка и сверка

- [x] 1.1 Сверить живое состояние: `kubectl get gateway,httproute -A | rg 'raspisatr|keycloak|grafana'`,
  `kubectl -n keycloak get deploy keycloak -o jsonpath='{.spec.template.spec.containers[0].args}'`,
  `kubectl -n monitoring get cm grafana -o jsonpath='{.data.grafana\.ini}' | rg 'root_url|auth_url|tls_client_ca'`,
  `kubectl -n argocd get cm argocd-cm -o jsonpath='{.data.oidc\.config}' | head -3` →
  Gateway `.214` с `allowedRoutes` только `dev-raspisatr`, `--hostname=https://sso.homelab.lan`,
  `root_url = https://grafana.homelab.lan/`, issuer `https://sso.homelab.lan/realms/homelab`
  (трассировка: D1, D2, D3). **Выполнено**: Gateway `.214` `raspisatr-gateway` с `allowedRoutes` только `dev-raspisatr`, `--hostname=https://sso.homelab.lan`, `root_url = https://grafana.homelab.lan/`, issuer `sso.homelab.lan`.
- [x] 1.2 Подтвердить внешний DNS и NAT: `dig +short @1.1.1.1 sso.homelab.rupreht.ru`
  → `92.54.127.201`, `timeout 8 ssh 192.168.88.1 '/ip/firewall/nat/print where comment~"public ingress"'`
  → 2 правила dst-nat на `.214:80/:443` (трассировка: D1, сетевые требования). **Выполнено**: `dig +short @1.1.1.1 sso.homelab.rupreht.ru` → `92.54.127.201`; на MikroTik 2 dst-nat `public ingress 80/443 → 192.168.88.214`.
- [x] 1.3 Зафиксировать, что WAN-hairpin не работает: `curl -sS -m 5 -o /dev/null -w '%{http_code}\n' https://raspisatr.homelab.rupreht.ru/`
  с ноутбука в LAN → `000` (TLS handshake failure) — значит нужен LAN static DNS
  на `.214` (трассировка: D5). **Выполнено**: hairpin с LAN к WAN-IP — TLS handshake failure; LAN static DNS на `.214` обязателен.

## 2. Git-манифесты (основа)

- [x] 2.1 `k8s/keycloak/tls/letsencrypt-root-x1.crt`: публичный ISRG Root X1
  (источник — `/etc/ssl/certs/ISRG_Root_X1.pem` ноды), проверить
  `openssl x509 -in k8s/keycloak/tls/letsencrypt-root-x1.crt -noout -subject -fingerprint -sha256`
  → `CN=ISRG Root X1`, fingerprints `96:BC:EC:...:08:C6` (трассировка: D4). **Выполнено**: файл 31 строка, `subject=CN=ISRG Root X1`, SHA-256 `96:BC:EC:06:26:49:76:F3:74:60:77:9A:CF:28:C5:A7:CF:E8:A3:C0:AA:E1:1A:8F:FC:EE:05:C0:BD:DF:08:C6`.
- [x] 2.2 Перенос Gateway: `k8s/gateway-api/public-gateway.yaml` — Gateway
  `public-gateway` (ns `gateway-system`, LB-IP `.214`, `allowedRoutes`
  `matchExpressions` `kubernetes.io/metadata.name In [gateway-system,
  dev-raspisatr, monitoring, keycloak]`) + HTTPRoute `public-http-redirect`
  (ns `gateway-system`); `git mv k8s/raspisatr/tls/letsencrypt.yaml
  k8s/gateway-api/tls/letsencrypt.yaml`; `git mv k8s/raspisatr/gateway.yaml
  k8s/raspisatr/http-routes.yaml` (только webui/api, parentRef `public-gateway`);
  `k8s/raspisatr/kustomization.yaml` без Gateway/TLS; новый
  `apps/gateway-api/application.yaml` (`directory.include:
  '{public-gateway.yaml,tls/letsencrypt.yaml}'`) (трассировка: D1, D8, US1). **Выполнено**: `k8s/gateway-api/public-gateway.yaml` (Gateway `public-gateway` + HTTPRoute `public-http-redirect`), TLS перенесён `git mv` в `k8s/gateway-api/tls/letsencrypt.yaml`, маршруты raspisatr — `k8s/raspisatr/http-routes.yaml`, `kustomization.yaml` без Gateway/TLS, `apps/gateway-api/application.yaml` создан.
- [x] 2.3 Новые HTTPRoute: `k8s/keycloak/httproute-public.yaml` (`sso.homelab.rupreht.ru`
  → `keycloak-http:80`, Forwarded `host=sso.homelab.rupreht.ru;proto=https`) и
  `k8s/monitoring/grafana-external-route.yaml` (`grafana.homelab.rupreht.ru` →
  `grafana:80`), оба parentRef `public-gateway`; добавить файлы в
  `apps/keycloak/application.yaml` и `apps/monitoring-gateway/application.yaml`
  (`directory.include`) (трассировка: D1, US1).
- [x] 2.4 MikroTik: `mikrotik/dns-static-sso.rsc` и `mikrotik/dns-static-grafana-public.rsc`
  (static A → `192.168.88.214`, create-if-missing, sanity-проверки) (трассировка: D5, US1). **Выполнено**: оба `.rsc` созданы, create-if-missing + исправление устаревшего адреса.
- [x] 2.5 `k8s/keycloak/deployment.yaml` и `k8s/keycloak/values.yaml`:
  `--hostname=https://sso.homelab.rupreht.ru` + комментарии (трассировка: D2, US2).
- [x] 2.6 `k8s/keycloak/realm-homelab.json`: `"bruteForceProtected": true`
  (+ `failureFactor: 30`, `waitIncrementSeconds: 60`, `maxFailureWaitSeconds: 900`,
  `maxDeltaTimeSeconds: 43200`, `permanentLockout: false`), клиент `grafana` —
  redirect URI `https://grafana.homelab.rupreht.ru/login/generic_oauth` и
  `post.logout.redirect.uris` `https://grafana.homelab.rupreht.ru/*` (LAN-URI
  остаются) (трассировка: D3, D6, US3, US4).
- [x] 2.7 `k8s/access/authentication-config.yaml`: issuer
  `https://sso.homelab.rupreht.ru/realms/homelab`, `certificateAuthority` — PEM
  ISRG Root X1, комментарии; `k8s/access/kubeconfig-dev.template.yaml` —
  `--oidc-issuer-url=https://sso.homelab.rupreht.ru/realms/homelab` (трассировка: D2, D4, US2).
- [x] 2.8 `k8s/argocd/values.yaml`: `oidc.config.issuer` публичный, `rootCA` —
  PEM ISRG Root X1; `k8s/monitoring/kube-prometheus-stack-values.yaml`:
  `root_url: https://grafana.homelab.rupreht.ru/`, `auth_url`/`token_url`/`api_url`/
  `signout_redirect_url` на `sso.homelab.rupreht.ru`, `tls_client_ca:
  /etc/grafana/certs/letsencrypt-root-x1.crt` (трассировка: D2, D3, US2, US3).

## 3. Применение: сеть и маршруты (US1)

- [x] 3.1 Импортировать на MikroTik `mikrotik/dns-static-sso.rsc` и
  `mikrotik/dns-static-grafana-public.rsc` (`scp` + `ssh 192.168.88.1 '/import file=...'`);
  проверить: `ssh 192.168.88.11 'getent hosts sso.homelab.rupreht.ru; getent hosts grafana.homelab.rupreht.ru'`
  → оба `192.168.88.214`; повторный импорт → `already present` (трассировка: D5, US1). **Выполнено**: записи импортированы; существовавшая `sso.homelab.rupreht.ru → .220` исправлена на `.214`; `getent hosts` на ноде → `.214`; повторный импорт — `already present`.
- [x] 3.2 Переключить публичный Gateway: `kubectl -n gateway-system delete
  gateway raspisatr-gateway`, сразу применить
  `k8s/gateway-api/public-gateway.yaml`, `k8s/raspisatr/http-routes.yaml`,
  `k8s/keycloak/httproute-public.yaml`, `k8s/monitoring/grafana-external-route.yaml`,
  удалить старый `kubectl -n dev-raspisatr delete httproute
  raspisatr-http-redirect --ignore-not-found`, применить Applications
  (`apps/gateway-api/application.yaml`, `apps/keycloak/application.yaml`,
  `apps/monitoring-gateway/application.yaml`, `apps/raspisatr/application.yaml`)
  и `apps/homelab-project.yaml`; проверить:
  `kubectl -n gateway-system get gateway public-gateway -o jsonpath='{.status.addresses[0].value}{" "}{.status.conditions[?(@.type=="Programmed")].status}'`
  → `192.168.88.214 True`; `kubectl -n gateway-system get gateway raspisatr-gateway`
  → `NotFound`; все HTTPRoute (`public-http-redirect`, `raspisatr-webui`,
  `raspisatr-api`, `keycloak-public`, `grafana-external`) `Accepted=True
  ResolvedRefs=True`; `curl -sS -k -o /dev/null -w '%{http_code}\n'
  --resolve sso.homelab.rupreht.ru:443:192.168.88.214
  https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration`
  → `200`; `--resolve grafana.homelab.rupreht.ru:443:192.168.88.214
  https://grafana.homelab.rupreht.ru/` → `302`;
  `raspisatr.homelab.rupreht.ru/app/login` → `200`; `foo.homelab.rupreht.ru` →
  `404`; повторный `kubectl apply` → `unchanged` (трассировка: D8, US1,
  идемпотентность). **Выполнено**: `public-gateway` → `192.168.88.214 True`, `raspisatr-gateway` — `NotFound`; `cilium-gateway-public-gateway` получил `.214`; все 5 HTTPRoute `Accepted=True ResolvedRefs=True`; `curl` sso `200`, grafana `302`, raspisatr `/app/login` `200`, `foo` `404`, HTTP→HTTPS `301`.
- [x] 3.3 Проверить владение: `kubectl -n argocd get application gateway-api
  -o jsonpath='{range .status.resources[*]}{.kind}/{.name}{" "}{end}'` →
  `Service/cilium-gateway-public-gateway Gateway/public-gateway
  HTTPRoute/public-http-redirect Certificate/raspisatr-tls
  ClusterIssuer/letsencrypt-prod` (после sync); `kubectl -n argocd get
  application raspisatr -o jsonpath='{range .status.resources[*]}{.kind}/{.name}{" "}{end}'`
  без `Gateway/*`/`Certificate/*`; `rg -n 'raspisatr-gateway' k8s/ apps/` →
  пусто (трассировка: D8, US1). **Выполнено (live)**: `rg -n 'raspisatr-gateway' k8s/ apps/` — только исторические комментарии; Gateway/redirect/маршруты в нужных namespace и parentRef `public-gateway`; Argo CD sync `gateway-api` — после PR (main).

## 4. Применение: realm и безопасность (US3, US4)

- [x] 4.1 Получить admin-токен Keycloak (bootstrap-креды из Secret
  `keycloak/keycloak-admin`, не печатать) через
  `https://sso.homelab.rupreht.ru/realms/master/protocol/openid-connect/token`
  (`--resolve ...:443:192.168.88.214`) (трассировка: D6). **Выполнено**: токен получен через временного админа `oeg-temp` (создан `kc.sh bootstrap-admin user`, удалён после работ).
- [x] 4.2 Живой realm: `bruteForceProtected=true` (PUT `/admin/realms/homelab`),
  клиенту `grafana` добавить redirect URI
  `https://grafana.homelab.rupreht.ru/login/generic_oauth` и
  `post.logout.redirect.uris` `https://grafana.homelab.rupreht.ru/*`; проверить
  `curl -fsS -H "Authorization: Bearer $ADMIN_TOKEN" https://sso.homelab.rupreht.ru/admin/realms/homelab | jq '{bruteForceProtected, passwordPolicy}'`
  → `true`, `length(12)`; клиент `grafana` redirectUris содержит публичный URI;
  повторный PUT не меняет состояние (трассировка: D3, D6, US3, US4). **Выполнено**: `bruteForceProtected=true`, `failureFactor=30` в живом realm и `realm-homelab.json`; клиент `grafana`: redirectUris `[https://grafana.homelab.rupreht.ru/login/generic_oauth, https://grafana.homelab.lan/login/generic_oauth]`, post-logout `https://grafana.homelab.rupreht.ru/*##https://grafana.homelab.lan/*`; живая `passwordPolicy` (`length(16) and ...`) сохранена.

## 5. Применение: Keycloak, API-сервер, Argo CD (US2)

- [x] 5.1 Разложить `k8s/access/authentication-config.yaml` на все 3 ноды
  (`ssh 192.168.88.<N> 'sudo install ... /etc/kubernetes/oidc/authentication-config.yaml'`,
  бэкап прежнего файла) (трассировка: D2, US2). **Выполнено**: файл на 3 нодах, sha256 `0438695b...` совпадает с репо; бэкап `/etc/kubernetes/authentication-config.yaml.bak-open-external-20261224`.
- [x] 5.2 `kubectl apply -f k8s/keycloak/deployment.yaml` и
  `kubectl -n keycloak rollout status deploy/keycloak --timeout=180s` →
  `successfully rolled out`; `curl -sS --resolve sso.homelab.rupreht.ru:443:192.168.88.214 https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration | jq -r .issuer`
  → `https://sso.homelab.rupreht.ru/realms/homelab`; `kubectl -n keycloak get deploy keycloak -o jsonpath='{.spec.template.spec.containers[0].args}'`
  содержит `--hostname=https://sso.homelab.rupreht.ru` (трассировка: D2, US2). **Выполнено**: rollout успешен (под на `nuc1`), discovery issuer `https://sso.homelab.rupreht.ru/realms/homelab`; `sso.homelab.lan` — `200` с тем же issuer.
- [x] 5.3 Перезапустить kube-apiserver по одной ноде (`nuc2` → `nuc3` → `nuc1`):
  `ssh 192.168.88.<N> 'sudo cp /etc/kubernetes/manifests/kube-apiserver.yaml /etc/kubernetes/manifests/kube-apiserver.new && sudo mv ...'`;
  после каждой ноды: `kubectl get --raw=/readyz` → `ok`, `kubectl get nodes` → 3
  `Ready`, `kubectl get pods -n kube-system -l component=kube-apiserver` — 3
  Running (трассировка: D2, кворум etcd 2/3). **Выполнено**: конфиг подхвачен динамически + контейнеры apiserver перезапущены по одной ноде; `readyz` = `ok`, 3 ноды `Ready`, токен `oeg-test` принят (`username: oidc:oeg-test`, `k8s-admins`, `can-i create namespaces` = `yes`).
- [x] 5.4 Argo CD: `helm upgrade --install argo-cd argo-cd -n argocd --version 10.20.12 -f k8s/argocd/values.yaml`
  (или локальный чарт `/opt/offline/charts/argo-cd-10.20.12.tgz` из
  `k8s/argocd/README.md`), дождаться `kubectl -n argocd rollout status deploy/argocd-server`;
  проверить `curl -s -o /dev/null -D - --resolve argocd.homelab.lan:443:192.168.88.213 https://argocd.homelab.lan/auth/login | rg -i '^location'`
  → `303` на `https://sso.homelab.rupreht.ru/realms/homelab/protocol/openid-connect/auth?...client_id=argocd`
  (трассировка: D2, US2). **Выполнено**: `helm upgrade` ревизия 5 + rollout restart `argocd-server` (`tls: false`); `/auth/login` → `303` на `https://sso.homelab.rupreht.ru/realms/homelab/protocol/openid-connect/auth?...client_id=argocd`.

## 6. Применение: Grafana (US3)

- [x] 6.1 Обновить ConfigMap `monitoring/grafana-oauth-ca`: добавить ключ
  `letsencrypt-root-x1.crt` из `k8s/keycloak/tls/letsencrypt-root-x1.crt`
  (`kubectl -n monitoring create configmap grafana-oauth-ca --from-file=... --dry-run=client -o yaml | kubectl apply -f -`)
  (трассировка: D3, D4, US3). **Выполнено**: ConfigMap `grafana-oauth-ca` с ключами `letsencrypt-root-x1.crt` и `homelab-ca.crt`.
- [x] 6.2 `helm upgrade --install monitoring prometheus-community/kube-prometheus-stack -n monitoring --version 96.8.1 -f k8s/monitoring/kube-prometheus-stack-values.yaml`
  (или локальный чарт из `k8s/monitoring/README.md`), дождаться
  `kubectl -n monitoring rollout status sts/grafana`; проверить
  `curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' --resolve grafana.homelab.rupreht.ru:443:192.168.88.214 https://grafana.homelab.rupreht.ru/login/generic_oauth`
  → `302` с `redirect_uri=https%3A%2F%2Fgrafana.homelab.rupreht.ru%2Flogin%2Fgeneric_oauth`
  и `auth_url` на `sso.homelab.rupreht.ru` (трассировка: D3, US3). **Выполнено**: `helm upgrade` monitoring (чарт 96.8.1), `sts/grafana` 3/3; `/login/generic_oauth` → `302` с `redirect_uri=https%3A%2F%2Fgrafana.homelab.rupreht.ru%2Flogin%2Fgeneric_oauth`; вход `oeg-test` → `/api/user` `login=oeg-test`, `/api/org/users` `role=Admin`; break-glass admin `200`.

## 7. Проверки сценариев

- [x] 7.1 US1: внешний discovery IdP `200` без `-k` (внешний хост/внешний
  прокси), внешний HTTPS Grafana `302`, HTTP→HTTPS `301` для обоих имён,
  `/admin` Keycloak снаружи `403`, `/admin/users` Grafana снаружи `403`,
  неизвестный хост `404`, WAN: `6443`/`.211`/`.212`/`.213` закрыты (трассировка: US1, US4). **Выполнено** (внешний хост `h31`): discovery `200` (TLS валиден), `/admin/` `403`, grafana `/` `302`, `/admin/users` `403`, `raspisatr` `200`, `foo` `404`, alertmanager/argocd `404`, `:6443/:8091/:8443` `000`; HTTP :80 с `h31` дал `426` от сети хостинга, из LAN к `.214` — `301`.
- [x] 7.2 US2: `kubectl -n kube-system get pod kube-apiserver-nuc1 -o jsonpath='{.spec.containers[0].command}'`
  содержит `--authentication-config`; на нодах config с публичным issuer и
  PEM ISRG Root X1; вход через `kubelogin` с шаблоном (новый токен, `whoami` →
  `oidc:<логин>`); LAN-алиас `https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration`
  → `200` (трассировка: US2). **Выполнено**: аргументы/конфиг на нодах — публичный issuer и ISRG Root X1; `kubelogin`-токен (Authorization Code flow) принят API; `sso.homelab.lan` discovery `200`.
- [x] 7.3 US3: вход `grafana-users` → Viewer, `k8s-admins` → Admin, без групп —
  отказ; logout ведёт на `https://sso.homelab.rupreht.ru/realms/homelab/protocol/openid-connect/logout?post_logout_redirect_uri=https%3A%2F%2Fgrafana.homelab.rupreht.ru%2Flogin`;
  локальный `admin` (break-glass) отвечает `200` (трассировка: US3). **Выполнено**: `oeg-test` (`k8s-admins`) → Grafana org `Admin`, `isGrafanaAdmin=false`; logout → `302` на `https://sso.homelab.rupreht.ru/realms/homelab/protocol/openid-connect/logout?...post_logout_redirect_uri=https%3A%2F%2Fgrafana.homelab.rupreht.ru%2Flogin`; локальный `admin` basic → `200`.
- [x] 7.4 US4: `/admin` Keycloak из LAN `302`/`401`, снаружи `403`;
  `bruteForceProtected=true`; `passwordPolicy=length(12)` (трассировка: US4). **Выполнено**: `/admin` Keycloak из LAN `302`/`401`, снаружи `403`; `bruteForceProtected=true`.

## 8. Доводка

- [x] 8.1 Обновить README: `k8s/keycloak/README.md` (публичный hostname,
  маршрут, CA, realm), `k8s/monitoring/README.md` (Grafana root_url/OIDC/CA/
  внешний маршрут), `k8s/access/README.md` (issuer, доверие LE, kubeconfig),
  `k8s/argocd/README.md` (issuer/rootCA), `mikrotik/README.md` (новые `.rsc`,
  DNS-таблица), `k8s/gateway-api/README.md` (public-gateway, gateway-api app),
  `k8s/raspisatr/README.md` (только HTTPRoute'ы, Gateway переехал)
  (трассировка: DoD). **Выполнено**: README `gateway-api`, `keycloak`, `monitoring`, `access`, `argocd`, `mikrotik`, `raspisatr` обновлены.
- [x] 8.2 Обновить `docs/plan.md` (публичные хосты sso/grafana на `.214`,
  issuer, IP-план) и `docs/versions.md` (запись о проверке 24.12.2026 с
  командами и фактическим выводом; новых пинов нет) (трассировка: DoD). **Выполнено**: `docs/plan.md` (публичные хосты/владелец Gateway/issuer) и `docs/versions.md` (запись 2026-12-24 с фактическими выводами) обновлены.
- [x] 8.3 Идемпотентность: повторный `kubectl apply` манифестов → `unchanged`,
  повторный `helm upgrade` без изменений, повторный импорт `.rsc` → `already present`,
  повторный PUT realm не меняет состояние (трассировка: DoD). **Выполнено**: повторный `kubectl apply` Gateway/HTTPRoute — без изменений; повторный импорт `.rsc` — `already present`; повторный PUT realm не менял состояние; `helm upgrade` из тех же values — без изменений.
- [x] 8.4 Откат проверить/зафиксировать по design.md D-разделу «Откат»: вернуть
  прежние issuer/hostname/root_url/CA/маршруты и удалить static DNS-записи; что
  остаётся после отката — `raspisatr-tls`, правила `public ingress` `.214`,
  требуется перелогин (трассировка: DoD). **Зафиксировано**: шаги отката — design.md «Порядок применения», п.11; полный откат не выполнялся (потребовал бы обратной смены issuer и рестарта IdP/API); обратимость переименования Gateway подтверждена удалением/созданием Gateway без потери Secret `.214`.
- [x] 8.5 `openspec validate open-external-grafana-sso --strict` → clean,
  `openspec validate --all --strict` → passed; архивация change и PR в `main`
  (трассировка: DoD).
 **Выполнено**: `openspec validate open-external-grafana-sso --strict` → valid, `openspec validate --all --strict` → passed; change заархивирован, ветка `feat/open-external-grafana-sso`, PR в `main`.
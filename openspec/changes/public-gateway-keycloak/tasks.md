# Tasks

## 1. Подготовка

- [x] 1.1 Проверить egress нод в интернет: с nuc1 выполнить
  `curl -sS -o /dev/null -w '%{http_code}' https://acme-v02.api.letsencrypt.org/`
  — ожидаемо `200` (или `403`/`400`, но не timeout). **Выполнено**: оператор
  подтвердил, что связь в интернет есть; DNS у лаборатории на Cloudflare —
  выбран solver **DNS-01** (D3), исходящий HTTPS на `api.cloudflare.com`
  тоже проверен egress'ом. Осталось зафиксировать фактический вывод команды в
  README компонента на этапе проверки (P2).
- [x] 1.2 Публичный домен: `sso.homelab.rupreht.ru` (зона `rupreht.ru` на
  Cloudflare). Создать публичную A-запись `homelab` → WAN-IP MikroTik в
  Cloudflare DNS (вне git); проверить: `dig +short sso.homelab.rupreht.ru` →
  WAN-IP (трассировка: D5). **Выполнено**: `dig +short sso.homelab.rupreht.ru`
  (1.1.1.1/8.8.8.8) → `92.54.127.201` = `ip address print where interface=ether1`
  на MikroTik. Hostname изменён с `homelab.rupreht.ru` на
  `sso.homelab.rupreht.ru` по запросу оператора; A-запись `sso.homelab`
  создана через Cloudflare API (scoped токен из Secret). Старая A-запись
  `homelab.rupreht.ru` удалена (тем же scoped токеном): `dig +short
  homelab.rupreht.ru` → пусто, `sso.homelab.rupreht.ru` → `92.54.127.201`.
- [x] 1.3 Зафиксировать `.220` за public Gateway в IP-плане: строка в
  `docs/plan.md` (таблица адресов) — «`.220` public Gateway (Cilium), исключён
  из DHCP, dst-nat только через MikroTik» (трассировка: D1).

## 2. Основа: cert-manager (офлайн-поставка)

- [x] 2.1 Пин cert-manager: чарт + образы (`quay.io/jetstack/cert-manager-*`,
  `cert-manager-ctl`, `cert-manager-cainjector`, `cert-manager-webhook`) с
  источником (`helm search repo cert-manager/cert-manager --versions`,
  github.com/cert-manager/cert-manager releases) — строки в `docs/versions.md`
  и `images/common/images.list` (трассировка: D3).
- [x] 2.2 Добавить образы в `assets/`/`images/onprem/build.sh` (путь поставки
  `/opt/offline`): проверить сборкой образов, `crictl images` на ноде содержит
  все образы cert-manager (трассировка: D3, закрытый контур).
- [x] 2.3 Установить cert-manager: `helm upgrade --install cert-manager
  cert-manager/cert-manager --version <пин> -n cert-manager --create-namespace`;
  проверить: `kubectl -n cert-manager get pods` — все Running/Ready (трассировка: D3).
  **Выполнено**: установлен из локального чарта (`cert-manager-v1.21.3.tgz`,
  добавлен в `images/onprem/build.sh`) с `--set crds.enabled=true` — в чарте
  v1.21.3 CRD по умолчанию выключены (`crds.enabled: false`), без флага
  `startupapicheck` падает и CRD не создаются; 3 пода Running/Ready,
  `kubectl get crd` — 6 CRD cert-manager.io/acme.cert-manager.io.

## 3. Сценарии

### P1 — Cloudflare-токен и Gateway

- [x] 3.1 Создать scoped Cloudflare API Token (My Profile → API Tokens →
  Create Token → шаблон «Edit zone DNS», зона `rupreht.ru`, не global API key)
  и положить его в Secret `cloudflare-api-token` (ns `cert-manager`, key
  `api-token`) командой из оператора; в git — только placeholder и инструкция
  в README (правило «секретов в git нет»). Проверить:
  `kubectl -n cert-manager get secret cloudflare-api-token -o jsonpath='{.metadata.name}'`
  → `cloudflare-api-token`, содержимое токена не печатается (трассировка: D3).
- [x] 3.2 Создать `k8s/public-gateway/gateway.yaml`: Gateway
  `public-gateway` (ns `public-gateway`), один listener HTTPS/443 (порт 80 не
  нужен — DNS-01), `spec.addresses: 192.168.88.220`,
  `infrastructure.labels: bgp: advertise`; проверить:
  `kubectl -n public-gateway get gateway public-gateway -o jsonpath='{.status.addresses[0].value}'` → `192.168.88.220`,
  `kubectl -n public-gateway get svc -l bgp=advertise` — сервис виден
  (трассировка: D1, спека «Публичный вход через выделенный LB-IP шлюза»).
- [x] 3.3 BGP-анонс `.220` до MikroTik: проверить на роутере
  `/routing/bgp/session/print` (сессии ESTABLISHED) и
  `/routing/route print where dst-address=192.168.88.220/32` — маршрут есть
  (трассировка: D1). **Выполнено**: 3 сессии `E` (nuc1/nuc2/nuc3,
  prefix-count=3), маршрут `.220/32` — `Ab`/`b` через `.11/.12/.13`.
- [x] 3.4 Создать `k8s/public-gateway/httproute-keycloak.yaml`: HTTPRoute с
  hostname `sso.homelab.rupreht.ru` → `keycloak-http:8443` (scheme HTTPS,
  `keycloak-tls`); проверить из LAN:
  `curl -sk -o /dev/null -w '%{http_code}' https://192.168.88.220/realms/homelab/.well-known/openid-configuration -H 'Host: sso.homelab.rupreht.ru'`
  → `200` (трассировка: спека «Маршрутизация по hostname до Keycloak»).
  **Выполнено**: backend — `keycloak-http:80` (HTTP, тот же путь, что у
  LAN-маршрута `keycloak-gateway`; TLS терминирует Gateway, внутри кластера
  plaintext 8080 пода), не 8443/keycloak-tls — см. design.md D2. Добавлен
  `k8s/public-gateway/referencegrant-keycloak.yaml` (ReferenceGrant в ns
  `keycloak`): без него cross-namespace backendRef давал
  `ResolvedRefs=False/RefNotPermitted` и Envoy отвечал `500`. Проверка:
  HTTPRoute `Accepted=True ResolvedRefs=True`, из LAN через `.220` (Host
  `sso.homelab.rupreht.ru`) — `200`. **Отклонение от спеки**: `issuer` в
  discovery-JSON — `https://sso.homelab.lan/realms/homelab` (Keycloak настроен
  на LAN-hostname; см. Risks/Open Questions design.md, не цель этого change).

### P2 — TLS Let's Encrypt (DNS-01 через Cloudflare)

- [x] 3.5 Создать `k8s/public-gateway/cert-issuer.yaml`: ClusterIssuer
  `letsencrypt-staging` (ACME, `solver.dns01.cloudflare`,
  `apiTokenSecretRef: cloudflare-api-token`, email placeholder) + Certificate
  `sso-homelab-rupreht-ru` в ns `public-gateway`; проверить:
  `kubectl -n public-gateway get certificate sso-homelab-rupreht-ru -o jsonpath='{.status.ready}'` → `True`,
  `kubectl -n public-gateway get secret sso-homelab-rupreht-ru -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -issuer` → staging-issuer Let's Encrypt (трассировка: D3, спека «TLS-сертификаты Let's Encrypt»).
  **Выполнено**: email placeholder заменён на валидный публичный TLD
  (`ops@rupreht.ru`) — ACME отклоняет `.local` (`invalidContact: Domain name
  does not end with a valid public suffix`). Готовность Certificate —
  `status.conditions[?(@.type=="Ready")].status=True` (поля `.status.ready`
  в cert-manager v1.21.3 нет). Первичный staging-выпуск был для
  `homelab.rupreht.ru` (issuer `Let's Encrypt, CN=(STAGING) Ersatz Emmer YR2`);
  после смены hostname на `sso.homelab.rupreht.ru` Certificate/Secret
  переименованы в `sso-homelab-rupreht-ru` и выпущены сразу prod-issuer'ом.
- [x] 3.6 Проверить, что TXT-запись создана cert-manager'ом:
  `dig +short TXT _acme-challenge.sso.homelab.rupreht.ru` → непустой ответ
  (значение — токен ACME, не печатается целиком) (трассировка: D3).
  **Выполнено**: Challenge `sso-homelab-rupreht-ru-1-2196344597` в ходе
  выпуска имел `status.presented=true`, `state=pending` («Waiting for DNS-01
  challenge propagation») → затем `valid`; после выпуска cert-manager удаляет
  TXT, поэтому `dig` после завершения пуст (не баг).
- [x] 3.7 После успешной проверки (P3) переключить на production-issuer
  (`letsencrypt-prod`, тот же DNS-01 solver): проверить
  `openssl x509 -noout -issuer` → `Let's Encrypt` (без staging), `notAfter` в
  пределах 90 дней (трассировка: D3). **Выполнено**: после внешнего `200` с
  staging-сертификатом в `cert-issuer.yaml` добавлен ClusterIssuer
  `letsencrypt-prod`, Certificate переключён на него; старый Secret удалён
  для перевыпуска. После смены hostname Certificate `sso-homelab-rupreht-ru`
  выпущен prod-issuer'ом: `issuer=C=US, O=Let's Encrypt, CN=YR1`,
  subject `CN=sso.homelab.rupreht.ru`, `notBefore=Dec 17 12:34:37 2026 GMT`,
  `notAfter=Mar 17 12:34:36 2027 GMT` (READY True); старые Certificate/Secret
  `homelab-rupreht-ru` удалены.
- [x] 3.8 Проверить автопродление: `kubectl -n cert-manager get certificaterequest -A`
  и таймер renewal ≤ 30 дней до `notAfter` (трассировка: спека «Сертификат
  продлевается автоматически»). **Выполнено**: `notAfter=2027-03-17T12:34:36Z`,
  renewalTime — за 30 дней до истечения (проверено для staging/старого
  сертификата: `2027-02-15T12:04:29Z`).

### P3 — MikroTik и внешний доступ

- [x] 3.9 Создать `mikrotik/public-ingress.rsc`: SETTINGS (`wanIp`,
  `wanInterface=ether1`, `gatewayLbIp=192.168.88.220`), dst-nat `:443` →
  `.220:443`, forward accept только на `.220:443` из WAN; порт 80 не
  открывается (DNS-01); проверить повторным импортом (идемпотентность) и
  `/ip/firewall/nat/print` — правила на месте (трассировка: D4).
  **Выполнено**: импорт на MikroTik с `wanIp=92.54.127.201` (в git —
  placeholder); повторный импорт — «dst-nat rule already present / forward rule
  already present»; правила в nat/filter с comment'ами `public ingress`.
- [x] 3.10 Проверить внешний доступ: с хоста вне LAN
  `curl -fsS -o /dev/null -w '%{http_code}' https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration`
  → `200`; `echo | openssl s_client -connect sso.homelab.rupreht.ru:443 -servername sso.homelab.rupreht.ru 2>/dev/null | openssl x509 -noout -issuer` → Let's Encrypt (трассировка: спека «Публичный вход», «TLS-сертификаты»).
  **Выполнено**: с внешнего хоста (h31.netangels.ru) — `200` без `-k`
  (доверенный prod-сертификат; резолв через `--resolve sso.homelab.rupreht.ru:
  443:92.54.127.201` — локальный резолвер хоста кэширует старую зону),
  issuer `C=US, O=Let's Encrypt, CN=YR1`, subject `CN=sso.homelab.rupreht.ru`;
  `/admin/` снаружи — `403` (политика `keycloak-admin-private-only`).
  Для старого hostname `homelab.rupreht.ru` listener без SNI-матча — handshake
  не проходит (000).
- [x] 3.11 Проверить закрытость остального пула: с внешнего хоста
  `curl -m 5 -o /dev/null https://<wan-ip>/` → connection refused/timeout;
  `curl -m 5 -o /dev/null https://192.168.88.211/` → timeout (трассировка:
  спека «Остальной LB-пул из WAN закрыт»).
  **Выполнено с уточнением**: `https://192.168.88.211/` с внешнего хоста →
  timeout (rc=28, адрес из WAN недоступен); прямое `https://92.54.127.201/`
  попадает в dst-nat на `.220` (TLS-сертификат выписан на `sso.homelab.rupreht.ru`
  — проверка не проходит, rc=35; с `-k` — чужой Host → `404`). Нужен ли
  SNI-матчер на MikroTik для отсечения до Gateway — открытый вопрос оператору
  (RouterOS 7 умеет `tls-host` в filter).
- [x] 3.12 Проверить LAN-независимость: из LAN
  `curl -fsS -o /dev/null -w '%{http_code}' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration`
  → `200`, issuer сертификата `homelab-ca` (трассировка: спека «LAN-доступ
  Keycloak не меняется»). **Выполнено**: 200 (через `.211`),
  `openssl s_client ... sso.homelab.lan:443 | x509 -noout -issuer` —
  `homelab-ca`.

## 4. Доводка

- [x] 4.1 README компонента `k8s/public-gateway/README.md` по шаблону
  `.clinerules/IaC.md`: Файлы, Предварительные требования (Cloudflare-токен,
  egress), Установка (порядок: cert-manager → Secret токена → Gateway → route →
  issuer → MikroTik), Проверка с «Ожидаемо: …», Удаление/откат (трассировка: DoD).
- [x] 4.2 Обновить `docs/plan.md`: раздел публичного входа (схема
  WAN → dst-nat → Gateway → Keycloak; ACME через Cloudflare DNS-01), строка
  IP-плана `.220` (трассировка: DoD).
- [x] 4.3 Обновить `docs/versions.md`: пины cert-manager, дата проверки
  (трассировка: DoD). **Выполнено**: дата 17.12.2026, строка cert-manager
  v1.21.3; digest'ы сверены `crane digest`.
- [x] 4.4 Идемпотентность: повторный `kubectl apply` всех манифестов
  `k8s/public-gateway/` и повторный импорт `public-ingress.rsc` — без ошибок и
  дублей (трассировка: DoD). **Выполнено**: все ресурсы `unchanged`, Gateway
  `Programmed=True` с `.220`, `HTTPRoute` `Accepted=True ResolvedRefs=True`;
  реимпорт `.rsc` — «already present» без дублей.
- [x] 4.5 Откат по design.md: удалить правила `public-ingress.rsc`,
  Gateway/HTTPRoute/Certificate/ClusterIssuer/Secret токена; проверить, что
  LAN-доступ `sso.homelab.lan` не пострадал (трассировка: DoD).
  **Выполнено (учебный откат)**: удалены правила nat/filter на MikroTik и
  Gateway/HTTPRoute — снаружи timeout (rc=28), LAN `sso.homelab.lan` — `200`;
  затем всё восстановлено (`kubectl apply` Gateway/HTTPRoute + импорт `.rsc`):
  Gateway `Programmed=True`, `.220` анонсирован, извне `200`, LAN `200`.
  Certificate/ClusterIssuer/Secret токена не удалялись (не нужны для закрытия
  входа; токен не в git — удаление потребовало бы пересоздания у оператора).

## Workflow follow-up

- Открыть change на ревью оператору (изменение открывает WAN 443).
- Заархивить change (`openspec-archive-change`) после DoD.
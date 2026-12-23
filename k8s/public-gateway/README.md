# Public Gateway — публичный вход в кластер (TLS Let's Encrypt + Keycloak)

**Статус 23.12.2026: WAN-доступ закрыт.** Правила MikroTik `public ingress 443 ->
gateway .220` и `public ingress forward 443` удалены (`mikrotik/close-public-ingress.rsc`);
кластерные объекты (Gateway `public-gateway` .220, HTTPRoute `keycloak-public`,
cert-manager/Certificate) по решению оператора сохранены и доступны только из LAN.

Историческое назначение (до закрытия): MikroTik принимал TCP/443 на WAN и
передавал на выделенный LB-IP `192.168.88.220` Cilium Gateway `public-gateway`;
Gateway терминирует TLS сертификатом Let's Encrypt (DNS-01 через Cloudflare,
cert-manager) и HTTPRoute'ом маршрутизирует hostname `sso.homelab.rupreht.ru`
до `keycloak-http` (IdP Keycloak). LAN-доступ `https://sso.homelab.lan` не
меняется.

## Файлы

| Файл | Назначение |
| --- | --- |
| `namespace.yaml` | Namespace `public-gateway` — граница публичного входа (Gateway, HTTPRoute, Certificate) |
| `gateway.yaml` | Gateway `public-gateway` (Cilium, `spec.addresses: 192.168.88.220`, listener HTTPS/443 `sso.homelab.rupreht.ru`, `infrastructure.labels: bgp: advertise`) |
| `httproute-keycloak.yaml` | HTTPRoute `keycloak-public` — hostname `sso.homelab.rupreht.ru` → Service `keycloak-http:80` (ns `keycloak`) |
| `referencegrant-keycloak.yaml` | ReferenceGrant в ns `keycloak` — разрешает HTTPRoute из ns `public-gateway` ссылаться на Service `keycloak-http` (без него Envoy отвечает 500, `ResolvedRefs=False/RefNotPermitted`) |
| `cert-issuer.yaml` | ClusterIssuer'ы `letsencrypt-staging` и `letsencrypt-prod` (ACME DNS-01, solver `cloudflare`, Secret `cloudflare-api-token`) + Certificate `sso-homelab-rupreht-ru` (Secret `sso-homelab-rupreht-ru`, issuerRef `letsencrypt-prod`) |
| `README.md` | Этот runbook |

Смежные файлы: `images/onprem/build.sh` (чарт cert-manager в offline-наборе),
`images/common/images.list` + `docs/versions.md` (пины образов cert-manager),
`mikrotik/close-public-ingress.rsc` (идемпотентное удаление WAN-правил на
`.220:443` и `.2:6443`), `docs/plan.md` (IP-план `.220`, схема публичного входа).

## Схема

```
WAN-клиент ──✕ MikroTik WAN:443 (92.54.127.201)   [закрыто 23.12.2026]
                 │ dst-nat WAN:443 → 192.168.88.220:443 — удалён
                 │ forward accept на .220:443 — удалён
                 │ (mikrotik/close-public-ingress.rsc)
                 ▼
           Cilium Gateway public-gateway (ns public-gateway, LB-IP .220)
                 │ TLS terminate: Let's Encrypt (Secret sso-homelab-rupreht-ru)
                 │ Host sso.homelab.rupreht.ru → 404 для чужого Host
                 ▼
           HTTPRoute keycloak-public → keycloak-http:80 (ns keycloak)
                 │ ReferenceGrant keycloak-http-public-gateway
                 ▼
           Keycloak (IdP, realm homelab)
```

ACME: cert-manager создаёт TXT `_acme-challenge.sso.homelab.rupreht.ru` через
Cloudflare API (scoped Token), входящий порт 80 не нужен.

## Предварительные требования

1. Cilium 1.20.5 с `bgpControlPlane.enabled=true`, `gatewayAPI.enabled=true`
   (Gateway API CRD v1.6.3) и L2-анонсы — см. [`../cilium/README.md`](../cilium/README.md).
2. Egress нод в интернет (подтверждён, задача 1.1): с `nuc1`
   `curl -sS -o /dev/null -w '%{http_code}' https://acme-v02.api.letsencrypt.org/`
   → `200`; `curl -sS -o /dev/null -w '%{http_code}' https://api.cloudflare.com/`
   → `301`.
3. Публичный домен: A-запись `sso.homelab.rupreht.ru` в Cloudflare DNS → WAN-IP
   MikroTik (`dig +short sso.homelab.rupreht.ru` → `92.54.127.201`); запись вне git.
4. Scoped Cloudflare API Token (My Profile → API Tokens → Create Token →
   шаблон «Edit zone DNS», зона `rupreht.ru`; НЕ global API key). В git не
   коммитится — только команда создания Secret ниже.
5. Keycloak установлен, Service `keycloak-http` в ns `keycloak` существует
   ([`../keycloak/README.md`](../keycloak/README.md)).
6. Offline-поставка cert-manager: чарт `cert-manager-v1.21.3.tgz` в
   `/opt/offline/charts` (качает `images/onprem/build.sh`), образы
   `quay.io/jetstack/cert-manager-{controller,cainjector,webhook,startupapicheck}:v1.21.3`
   — в `images/common/images.list` (пины в `docs/versions.md`).
7. Доступ к MikroTik по SSH и актуальный WAN-IP/интерфейс (`ether1`).

## Установка

Порядок важен: cert-manager → Secret токена → namespace/Gateway/HTTPRoute/
ReferenceGrant → issuer → сертификат → MikroTik.

### 1. cert-manager (в закрытом контуре — из `/opt/offline`)

```bash
helm upgrade --install cert-manager /opt/offline/charts/cert-manager-v1.21.3.tgz \
  -n cert-manager --create-namespace --version 1.21.3 \
  --set crds.enabled=true --wait --timeout 8m
```

> **Важно:** в чарте v1.21.3 CRD по умолчанию не ставятся
> (`crds.enabled: false`). Без `--set crds.enabled=true` helm-релиз падает на
> `startupapicheck` («the cert-manager CRDs are not yet installed»), ресурсы
> `cert-manager.io/v1` в кластере не появляются. При обновлении чарта
> `crds.enabled=true` оставлять.

### 2. Secret с Cloudflare API Token

```bash
# Подставьте реальный scoped token (в git и историю команд не попадает):
kubectl -n cert-manager create secret generic cloudflare-api-token \
  --from-literal=api-token='<CLOUDFLARE_API_TOKEN>'
# Идемпотентно (повторный запуск):
kubectl -n cert-manager create secret generic cloudflare-api-token \
  --from-literal=api-token='<CLOUDFLARE_API_TOKEN>' \
  --dry-run=client -o yaml | kubectl apply -f -
```

### 3. Namespace, Gateway, HTTPRoute, ReferenceGrant, issuer

```bash
kubectl apply -f k8s/public-gateway/namespace.yaml
kubectl apply -f k8s/public-gateway/gateway.yaml
kubectl apply -f k8s/public-gateway/referencegrant-keycloak.yaml
kubectl apply -f k8s/public-gateway/httproute-keycloak.yaml
kubectl apply -f k8s/public-gateway/cert-issuer.yaml
```

`referencegrant-keycloak.yaml` применяется в ns `keycloak` (namespace backend'а)
и разрешает только `HTTPRoute` из `public-gateway` на Service `keycloak-http`.
Без него HTTPRoute получает `ResolvedRefs=False/RefNotPermitted` и Envoy
отвечает `500`.

`cert-issuer.yaml` содержит оба issuer'а; Certificate изначально был на
`letsencrypt-staging`, после проверки (шаг 6) переключён на `letsencrypt-prod`
(в манифесте уже `letsencrypt-prod`). Email в ACME-контакте — валидный публичный
TLD (`ops@rupreht.ru`): `.local` Let's Encrypt отклоняет
(`invalidContact: Domain name does not end with a valid public suffix`).

### 4. MikroTik: WAN-доступ закрыт (`.220:443` не публикуется)

Прежние правила dst-nat/forward на MikroTik удалены 23.12.2026 скриптом
`mikrotik/close-public-ingress.rsc` (идемпотентное удаление по comment, без
`wanIp`); create-скрипт `mikrotik/public-ingress.rsc` удалён из репозитория.
Повторный импорт закрывающего скрипта безопасен:

```bash
scp mikrotik/close-public-ingress.rsc rupreht@192.168.88.1:close-public-ingress.rsc
ssh rupreht@192.168.88.1 '/import file=close-public-ingress.rsc'
# -> Already absent ... (4 раза), вывод правил пуст
```

Порт 80 не открывается. Кластерные объекты (Gateway/HTTPRoute/Certificate) при
этом остаются — из LAN `https://sso.homelab.rupreht.ru` через `.220` продолжает
отвечать `200`.

### 5. Переключение staging → production (после успешной проверки)

В `cert-issuer.yaml` Certificate уже на `letsencrypt-prod`; при переключении
существующего staging-сертификата удалите старый Secret, чтобы cert-manager
выпустил новый:

```bash
kubectl apply -f k8s/public-gateway/cert-issuer.yaml
kubectl -n public-gateway delete secret sso-homelab-rupreht-ru
```

## Проверка

```bash
# cert-manager и CRD
kubectl -n cert-manager get pods                  # все Running/Ready
kubectl get crd | grep -c cert-manager.io         # >0

# Gateway: адрес .220 и BGP-сервис
kubectl -n public-gateway get gateway public-gateway \
  -o jsonpath='{.status.addresses[0].value}'      # -> 192.168.88.220
kubectl -n public-gateway get svc -l bgp=advertise # cilium-gateway-public-gateway

# BGP на MikroTik: сессии ESTABLISHED и маршрут /32
#   /routing/bgp/session/print           -> 3 сессии E
#   /routing/route print where dst-address=192.168.88.220/32  -> Ab/b .220/32

# HTTPRoute и ReferenceGrant
kubectl -n public-gateway get httproute keycloak-public \
  -o jsonpath='{range .status.parents[*].conditions[*]}{.type}={.status} {end}'
# -> Accepted=True ResolvedRefs=True

# Сертификат: выпущен, issuer Let's Encrypt (не staging)
kubectl -n public-gateway get certificate sso-homelab-rupreht-ru \
  -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}{"\n"}'  # -> True
kubectl -n public-gateway get secret sso-homelab-rupreht-ru \
  -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -issuer -dates
# -> issuer=... Let's Encrypt, CN=YR1; notAfter в пределах 90 дней

# Автопродление: renewalTime ≤ 30 дней до notAfter
kubectl -n public-gateway get certificate sso-homelab-rupreht-ru \
  -o jsonpath='notAfter={.status.notAfter} renewalTime={.status.renewalTime}'
kubectl -n cert-manager get certificaterequest -A

# LAN-доступ (через .211) не пострадал: 200, issuer homelab-ca
curl -sk --resolve sso.homelab.lan:443:192.168.88.211 \
  -o /dev/null -w '%{http_code}\n' \
  https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration
# -> 200

# Из LAN через public Gateway (.220) — кластерные объекты сохранены
curl -sk --resolve sso.homelab.rupreht.ru:443:192.168.88.220 \
  -o /dev/null -w '%{http_code}\n' \
  https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration
# -> 200

# С внешнего хоста (не LAN): WAN-доступ закрыт 23.12.2026
curl -m 5 -o /dev/null -w '%{http_code}\n' \
  https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration
# -> 000 (timeout; правила dst-nat/forward на MikroTik удалены)

# На MikroTik правил публичного входа нет
ssh rupreht@192.168.88.1 '/ip/firewall/nat/print where comment~"public ingress"; /ip/firewall/filter/print where comment~"public ingress"'
# -> пусто

# Чужой Host отклоняется (404), /admin публично закрыт (403)
curl -sk -o /dev/null -w '%{http_code}\n' \
  --resolve sso.homelab.rupreht.ru:443:192.168.88.220 -H 'Host: alien.example' \
  https://sso.homelab.rupreht.ru/                     # -> 404
curl -sk -o /dev/null -w '%{http_code}\n' \
  https://sso.homelab.rupreht.ru/admin/               # -> 403

# Остальной LB-пул из WAN закрыт (с внешнего хоста)
curl -m 5 -o /dev/null https://192.168.88.211/    # -> timeout (000)
```

Ожидаемо: все поды cert-manager `Running/Ready`, Gateway `Programmed=True` с
адресом `192.168.88.220`, `HTTPRoute` `Accepted=True ResolvedRefs=True`,
сертификат `Ready=True` от Let's Encrypt (prod-issuer), discovery из LAN через
`.220` — `200`, `sso.homelab.lan` из LAN — `200`, чужой Host — `404`, `/admin`
из LAN — не `200`, а из WAN порт 443 недоступен (timeout), правил публичного
входа на MikroTik нет.

> Замечания по фактическому поведению:
> - `issuer` в discovery-документе Keycloak остаётся
>   `https://sso.homelab.lan/realms/homelab` (Keycloak настроен на LAN-hostname;
>   см. Risks в `openspec/changes/public-gateway-keycloak/design.md`) — полный
>   OIDC-флоу по публичному домену потребует отдельного change.
> - Прямое `https://92.54.127.201/` из WAN попадает в dst-nat на Gateway: TLS
>   не проходит проверку (сертификат выписан на `sso.homelab.rupreht.ru`), а с `-k`
>   чужой Host получает `404` — по Hostname Gateway обслуживает только
>   `sso.homelab.rupreht.ru`. LB-IP `.211` из WAN действительно недоступен
>   (timeout).
> - Запрос к старому hostname `homelab.rupreht.ru` / по IP без SNI
>   `sso.homelab.rupreht.ru` не проходит TLS-handshake (listener привязан к
>   hostname; после смены имени старые Certificate/Secret `homelab-rupreht-ru`
>   удалены). Старая A-запись `homelab.rupreht.ru` в Cloudflare удалена.

## Диагностика

- `HTTPRoute` `ResolvedRefs=False (RefNotPermitted)` → не применён
  `referencegrant-keycloak.yaml` в ns `keycloak` (или применён не в том ns).
- `ClusterIssuer` `Ready=False`, в логе cert-manager
  `invalidContact: Domain name does not end with a valid public suffix` → email
  ACME на `.local`; замените на валидный публичный TLD.
- `Challenge` `pending` «Waiting for DNS-01 challenge propagation» → проверьте
  `dig +short TXT _acme-challenge.sso.homelab.rupreht.ru` и права токена Cloudflare
  (`Zone → DNS → Edit` зоны `rupreht.ru`).
- Gateway `InvalidCertificateRef: Secret sso-homelab-rupreht-ru not found` →
  сертификат ещё не выпущен (или удалён Secret); дождитесь `Certificate Ready=True`
  или пересоздайте (`kubectl apply -f cert-issuer.yaml`).
- `kubectl -n cert-manager get certificaterequest -A` и
  `kubectl describe challenge -n public-gateway` — причина отказа ACME.

## Удаление / откат

```bash
# 1) MikroTik: WAN-доступ уже закрыт 23.12.2026 (идемпотентно)
scp mikrotik/close-public-ingress.rsc rupreht@192.168.88.1:close-public-ingress.rsc
ssh rupreht@192.168.88.1 '/import file=close-public-ingress.rsc'
# (или вручную)
ssh rupreht@192.168.88.1 '
  /ip firewall nat remove [find comment="public ingress 443 -> gateway .220"];
  /ip firewall filter remove [find comment="public ingress forward 443"]'

# 2) Ресурсы кластера (сертификат и Gateway)
kubectl delete -f k8s/public-gateway/httproute-keycloak.yaml --ignore-not-found
kubectl delete -f k8s/public-gateway/referencegrant-keycloak.yaml --ignore-not-found
kubectl delete -f k8s/public-gateway/cert-issuer.yaml --ignore-not-found
kubectl delete -f k8s/public-gateway/gateway.yaml --ignore-not-found
kubectl delete -f k8s/public-gateway/namespace.yaml --ignore-not-found

# 3) Secret токена Cloudflare (осторожно: токен не в git, после удаления
#    потребуется создать заново)
kubectl -n cert-manager delete secret cloudflare-api-token --ignore-not-found

# 4) Проверить, что LAN-доступ не пострадал (ожидаемо 200)
curl -sk --resolve sso.homelab.lan:443:192.168.88.211 \
  -o /dev/null -w '%{http_code}\n' \
  https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration
```

После удаления Gateway LB-IP `.220` освобождается автоматически (возвращается
в пул). cert-manager можно оставить или удалить отдельно:
`helm uninstall cert-manager -n cert-manager` (CRD и Secret'ы ACME остаются —
безвредны; при удалении CRD удалятся и Certificate/Issuer).

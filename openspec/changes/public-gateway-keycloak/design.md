# Design

## Context

См. proposal.md — Why. Текущее состояние из репозитория:

- Cilium 1.20.5, `kubeProxyReplacement=true`, `bgpControlPlane.enabled=true`,
  `gatewayAPI.enabled=true`, `l2announcements.enabled=true`
  (`k8s/cilium/values.yaml`); Gateway API CRD v1.6.3 (`docs/versions.md`).
- BGP: MikroTik AS 64512 ↔ ноды AS 64513, сессии ESTABLISHED
  (`mikrotik/bgp.rsc`); `/32` LB-IP уходят роутеру автоматически при метке
  `bgp: advertise` (`k8s/cilium/bgp-advertisement.yaml`).
- Keycloak: Deployment в ns `keycloak`, Service `keycloak-http`, LB-IP
  `192.168.88.211` (`lbipam.cilium.io/ips`), TLS сам терминирует
  (`--https-certificate-file`, `--hostname=https://sso.homelab.lan`, порт
  8443), `/admin` закрыт policy `keycloak-admin-private-only` (публичным — 403).
- LAN-доступ не зависит от MikroTik: L2-анонсы ARP-отвечают на LB-IP
  (`k8s/cilium/l2-announcement-policy.yaml`).
- Контур: ноды собираются офлайн, но egress в интернет есть — подтверждено
  оператором (задача 1.1); наружу ноды ходят через NAT MikroTik.

## Goals / Non-Goals

**Goals:**

- один публичный вход: MikroTik WAN:443 → один выделенный LB-IP Gateway;
- TLS Let's Encrypt на этом входе, автоматическое продление;
- маршрутизация по hostname до Keycloak; LAN-путь `.211` не меняется.

**Non-Goals:**

- не открывать весь пул `.200–240`;
- не менять issuer/API-сервер (`k8s/access/authentication-config.yaml` остаётся
  на `https://sso.homelab.lan/realms/homelab` — см. Risks);
- не вводить второй публичный сервис в этом change (Keycloak — пилот);
- не менять firewall LAN-сегмента и существующие policy.

## Decisions

### D1. Отдельный LB-IP для public Gateway: `.220`

Пула `.200–240` хватает; фиксируем `.220` под public Gateway
(`spec.addresses.value: 192.168.88.220`, тип `SameAddress` не нужен — задаём
адрес явно, как у `keycloak-http`). Альтернатива «отдать Gateway IP из пула
автоматически» отклонена: нужен предсказуемый адрес для dst-nat и DNS-документации.
Метка `bgp: advertise` на сгенерированном Service Gateway — через
`spec.infrastructure.labels` (паттерн из `k8s/gateway-api/httproute-example.yaml`).

### D2. TLS терминирует Cilium Gateway (Envoy), не Keycloak

Gateway Listener `HTTPS/443` с `certificateRefs` на Secret от cert-manager.
Keycloak остаётся как есть (8443, homelab-ca для LAN-входа). HTTPRoute ведёт
на Service `keycloak-http:80` (plaintext 8080 пода — внутри кластера
доверенный сегмент, внешний TLS терминирован на Gateway; тот же путь, что у
LAN-маршрута `keycloak-gateway`). Из-за cross-namespace backendRef
(`public-gateway` → `keycloak`) добавлен `ReferenceGrant`
`keycloak-http-public-gateway` в ns `keycloak` (без него Gateway API даёт
`ResolvedRefs=False/RefNotPermitted`, Envoy — 500). Альтернатива «выдать
Let's Encrypt сертификат в Keycloak» отклонена: Keycloak терминирует сам, и
один сертификат на два hostname (`sso.homelab.lan` + публичный) усложнил бы
realm/issuer и rotation; Gateway-вариант изолирован и откатываем.

### D3. cert-manager + Let's Encrypt DNS-01 через Cloudflare, образы/чарт офлайн

- чарт `cert-manager` + образы (`quay.io/jetstack/cert-manager-*`,
  `quay.io/jetstack/cert-manager-ctl`) — пин в `docs/versions.md` (источник:
  `helm search repo cert-manager/cert-manager --versions`, releases на
  github.com/cert-manager/cert-manager); добавить в `images/common/images.list`.
  Фактически в `images.list` попали только образы, которые рендерит чарт:
  `controller`, `cainjector`, `webhook`, `startupapicheck` (`cert-manager-ctl`
  не используется). Установка — с `--set crds.enabled=true` (в чарте v1.21.3
  CRD по умолчанию выключены; без флага `startupapicheck` падает). Email
  ACME-контакта — валидный публичный TLD (`ops@rupreht.ru`): `.local` Let's
  Encrypt отклоняет (`invalidContact`).
- Solver: **DNS-01** через Cloudflare (DNS у лаборатории на Cloudflare):
  cert-manager создаёт TXT-записи `_acme-challenge.sso.homelab.rupreht.ru` через
  Cloudflare API (`solver.dns01.cloudflare`). Альтернатива HTTP-01 отклонена:
  требовал бы открыть WAN 80 и держать challenge-маршрут; DNS-01 не открывает
  ни одного входящего порта, практически не упирается в rate-limit и позволяет
  позже добавить wildcard `*.sso.homelab.rupreht.ru`.
- Требуется scoped **Cloudflare API Token** (права `Zone → DNS → Edit` для зоны
  `rupreht.ru`, не global API key) — хранится в Secret кластера
  `cloudflare-api-token` (ns `cert-manager`), в git только placeholder и
  инструкция «где взять» (правило «секретов в git нет»). Исходящий HTTPS нод на
  `api.cloudflare.com` — egress подтверждён (1.1).
- `ClusterIssuer` с `staging` ACME-сервером для primera запуска (иначе
  rate-limit сгорит до проверки), затем production.

### D4. MikroTik: точечный dst-nat + forward accept

Новый `mikrotik/public-ingress.rsc` (create-if-missing, идемпотентный):
Dst-nat `WAN-IP:443 → 192.168.88.220:443` и forward accept только на
`192.168.88.220:443` из WAN-интерфейса `ether1`. Порт 80 **не** открывается —
ACME-проверка идёт через Cloudflare DNS (D3), входящий 80 не нужен. Прямых
dst-nat на `.211` нет — публичный Keycloak виден только через Gateway.
WAN-адрес и WAN-интерфейс (`ether1`) — SETTINGS-переменные в начале `.rsc`
(как в `bgp.rsc`/`dhcp-reservations.rsc`).

### D5. Публичный hostname и DNS

Hostname `sso.homelab.rupreht.ru`; публичная A-запись → WAN-IP создаётся у
провайдера домена (вне git, фиксируется в README компонента). В кластере
HTTPRoute матчит этот hostname. LAN DNS
(`mikrotik/dns-static.rsc`, `sso.homelab.lan → .211`) не меняется.

## Риски / Trade-offs

- [Keycloak `--hostname=https://sso.homelab.lan`] → redirect'ы и ссылки в
  ответах (OIDC discovery, login-формы) могут содержать LAN-адрес. Митigация:
  в этом change публичный вход — только для чтения discovery/публичных
  endpoint'ов; полноценный OIDC-флоу по публичному домену потребует отдельного
  change (`hostname`/`hostname-admin` или proxy-headers) — фиксируется в
  Open Questions.
- [Rate-limit Let's Encrypt] → primera проверка через staging issuer.
- [Cloudflare API Token] → scoped token (только `Zone → DNS → Edit` зоны
  `rupreht.ru`), хранится в Secret, ротация — пересоздание токена в Cloudflare
  и обновление Secret; в git — только placeholder.
- [Egress на `api.cloudflare.com`] → подтверждён оператором (1.1); при
  недоступности ACME-проверка падает с понятной ошибкой в
  `kubectl -n cert-manager describe certificaterequest`.
- [Кворум etcd / ёмкость nuc3] → cert-manager — один Deployment, образы
  малые; рестартов control-plane не требует.
- [Открытие наружу] → изменения доступа согласованы с оператором; LAN-доступ
  и `keycloak-admin-private-only` не трогаем; откат — removal правил в
  `public-ingress.rsc` и deletion Gateway/HTTPRoute.

## Migration Plan

Порядок применения (все шаги идемпотентны):

1. Подготовка: egress подтверждён (1.1), публичный домен `sso.homelab.rupreht.ru`,
   DNS A-запись, резерв `.220` в IP-плане (`docs/plan.md`).
2. Офлайн-поставка: чарт/образы cert-manager в `images/common/images.list`,
   `/opt/offline`, пин в `docs/versions.md`.
3. Кластер: cert-manager → Secret с Cloudflare-токеном → ClusterIssuer (staging,
   DNS-01) → Gateway (443) → HTTPRoute (hostname) → проверка сертификата.
4. MikroTik: `public-ingress.rsc` (dst-nat + forward accept) → проверка
   снаружи.
5. Production-issuer после успешной проверки.

Откат: удалить `public-ingress.rsc` правила (dst-nat/forward), удалить
Gateway/HTTPRoute/ClusterIssuer; Secret Let's Encrypt и образы cert-manager
остаются (безвредны), LB-IP `.220` возвращается в пул (освобождается
автоматически при удалении Gateway).

## Проверка принципов проекта

| Гейт (.clinerules/SDD.md) | Статус |
| --- | --- |
| Идемпотентность | да: create-if-missing в `.rsc`, kubectl apply, helm upgrade --install |
| Секреты вне git | да: ключ ACME/letsencrypt — в Secret кластера, WAN-IP/DNS — placeholders |
| Пины версий | да: cert-manager чарт+образы с источником в `docs/versions.md` |
| Закрытый контур | да: cert-manager поставляется офлайн; egress на acme-v02.api.letsencrypt.org и api.cloudflare.com подтверждён оператором (1.1); ни один входящий порт, кроме 443 на `.220`, не открывается |
| Ёмкость nuc3 | ок: один небольшой Deployment |
| Кворум etcd | ок: без рестартов control-plane |
| Откат | да: порядок отката описан выше |

## Open Questions

- Полный OIDC-флоу (логин разработчика) по публичному домену: нужен ли
  отдельный change с `--hostname-public-https`/proxy-headers? В этом change
  только доступность discovery и публичных endpoint'ов.
- WAN-IP (публичный адрес ether1) — заполняется в SETTINGS `public-ingress.rsc`
  перед импортом; в git не коммитится (placeholder).
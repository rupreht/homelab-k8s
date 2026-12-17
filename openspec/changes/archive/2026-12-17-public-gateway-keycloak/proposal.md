# Proposal

## Why

У лаборатории есть публичный WAN-адрес на MikroTik, но извне сейчас не可达ен ни
один сервис кластера: BGP-анонсы Cilium отдают LB-пул `.200–240` только
роутеру, а LAN-клиенты ходят через L2-анонсы. Нужно открыть наружу первый
публичный сервис — Keycloak (OIDC IdP, сейчас `sso.homelab.lan` /
`192.168.88.211`) — на публичном домене с доверенным TLS (Let's Encrypt), не
раскрывая весь LB-пул и не открывая весь порт 443 на все LB-адреса.

## What Changes

- Новый публичный вход: отдельный Cilium Gateway (Listener HTTPS/443) со своим
  зарезервированным LB-IP из пула `.200–240`, помеченный `bgp: advertise`
  (BGP-анонс в MikroTik уже работает — правки в `mikrotik/bgp.rsc` не нужны).
- Маршрутизация по SNI/Host через HTTPRoute: один публичный hostname Keycloak
  → существующий Service `keycloak-http`.
- TLS от Let's Encrypt на Gateway Listener (cert-manager, **DNS-01 через
  Cloudflare**: TXT-записи `_acme-challenge` создаются через Cloudflare API —
  ни один входящий порт, кроме 443, не открывается; путь поставки в закрытом
  контуре — см. design.md).
- Cloudflare API Token (scoped `Zone → DNS → Edit`) — в Secret кластера,
  вне git.
- MikroTik: один `dst-nat` rule `<WAN-IP>:443 → <gateway LB-IP>:443` и точечный
  `forward accept`; весь остальной WAN→LAN по-прежнему закрыт.
- Публичный DNS A-запись публичного hostname → WAN-IP (вне кластера, фиксируется
  в документации).
- LAN-доступ Keycloak (`sso.homelab.lan` → `192.168.88.211`) не меняется.

## Capabilities

### New Capabilities
- `network/public-ingress`: публичный вход из интернета через MikroTik в
  Cilium Gateway — правила dst-nat/forward, LB-IP шлюза, TLS-сертификаты
  Let's Encrypt, маршрутизация по hostname, поведение LAN-клиентов.

### Modified Capabilities
- `access/developer-access`: требование «IdP доступен по
  https://sso.homelab.lan из LAN и с нод» дополняется сценарием доступа к тому
  же IdP по публичному домену через public Gateway (тот же ключ
  `keycloak-http`, тот же realm) — поведение входа не меняется, меняется только
  достижимость извне.

## Impact

- затрагиваемые пути репозитория: `k8s/public-gateway/` (новый каталог:
  Gateway, HTTPRoute, манифесты cert-manager, README), `mikrotik/`
  (новый `.rsc` с dst-nat/forward), `docs/plan.md` (публичный вход, IP-план),
  `docs/versions.md` (пины cert-manager), `images/common/images.list`
  (образы cert-manager, если поставляются офлайн).
- внешние эффекты: публичный DNS A-запись `sso.homelab.rupreht.ru` → WAN-IP и
  TXT-записи `_acme-challenge` (создаёт cert-manager через Cloudflare API);
  WAN 443 открывается на один LB-IP `.220`; исходящий HTTPS нод на
  acme-v02.api.letsencrypt.org и api.cloudflare.com (egress подтверждён).
- риск: открытые наружу порты — изменение закрывает/ограничивает доступ только
  в смысле «наружу раньше ничего не было»; существующий LAN-доступ и
  `keycloak-admin-private-only` policy не трогаем. Порядок применения и откат —
  в design.md.
# Proposal

## Why

`raspisatr.homelab.rupreht.ru` сейчас живёт только в LAN (`raspisatr-gateway`
на LB-IP `192.168.88.214`), хотя публичная A-запись в Cloudflare уже указывает
на WAN-IP, а TLS-сертификат Let's Encrypt выпущен. Оператор решил открыть
raspisatr в интернет (HTTPS, с редиректом HTTP → HTTPS) и завести wildcard
`*.homelab.rupreht.ru`, чтобы будущие поддомены Stage 2 (`raspisatr-tg`,
`raspisatr-max` и др.) публиковались без правок DNS, сертификата и MikroTik.

## What Changes

- MikroTik: публичный WAN-вход для raspisatr — dst-nat `<WAN-IP>:80` и
  `<WAN-IP>:443` → `192.168.88.214` и точечные forward accept только на эти
  порты и адрес; остальной WAN→LAN (включая 6443 и остальные LB-IP) остаётся
  закрытым. DNS only, поэтому порт 80 открывается для редиректа на Envoy.
- Cloudflare DNS (вне git, через API): wildcard A-запись
  `*.homelab.rupreht.ru` → WAN-IP в режиме DNS only (`proxied=false`);
  существующая A-запись `raspisatr.homelab.rupreht.ru` (уже DNS only) остаётся.
- TLS: сертификат Let's Encrypt (`Certificate raspisatr-tls`, DNS-01 Cloudflare)
  расширяется wildcard-SAN'ом `*.homelab.rupreht.ru` (покрывает и
  `raspisatr.homelab.rupreht.ru`; точный SAN не добавляется — Let's Encrypt
  отклоняет заказ с одновременно exact- и wildcard-именем); Secret и
  автопродление — как раньше, в `gateway-system`.
- Gateway `raspisatr-gateway`: listener'ы :80 и :443 переводятся на
  wildcard-hostname `*.homelab.rupreht.ru` (TLS — wildcard-сертификат),
  HTTPRoute'ы `raspisatr-webui`/`raspisatr-api` остаются на
  `raspisatr.homelab.rupreht.ru`, редирект HTTP → HTTPS работает для любого
  хоста `*.homelab.rupreht.ru`; неизвестный хост получает `404` на Gateway.
- Из LAN raspisatr продолжает работать как раньше (LAN DNS MikroTik и LB-IP
  `.214` не меняются).

## Вне области

- Не публикуются другие сервисы (`*.homelab.lan`, argocd/grafana/hubble/keycloak,
  Kubernetes API 6443, registry) — их WAN-доступ остаётся закрытым.
- Не добавляются HTTPRoute'ы и приложения `raspisatr-tg`/`raspisatr-max` — только
  wildcard-заготовка (DNS, сертификат, listener); сами хосты — отдельными change.
- Не включается Cloudflare proxy (WAF/Always Use HTTPS) — DNS only по решению
  оператора; редирект HTTP→HTTPS делает Envoy.
- Не вводятся rate-limit/аутентификация на Gateway — публикуются существующие
  пути и существующая авторизация приложения.
- Не меняются: существующие LAN-манифесты сервисов, LAN DNS MikroTik, BGP/LB
  пул, `ClusterIssuer letsencrypt-prod`, `mikrotik/close-public-ingress.rsc`,
  правила kube-api 6443.

## Capabilities

### New Capabilities

### Modified Capabilities

- `network/public-ingress`: публичный WAN-вход raspisatr (dst-nat/forward 80 и
  443 → `.214`), wildcard DNS `*.homelab.rupreht.ru` в Cloudflare, wildcard
  сертификат Let's Encrypt и wildcard-listener'ы Gateway с редиректом
  HTTP → HTTPS для любого хоста зоны; требование «Сертификат Let's Encrypt для
  raspisatr» уточняется (wildcard SAN `*.homelab.rupreht.ru`, WAN-правила теперь
  добавляются); требование об отсутствии публичного входа Keycloak сохраняется
  (Keycloak наружу не публикуется).

## Impact

- пути репозитория: `k8s/raspisatr/gateway.yaml`,
  `k8s/raspisatr/tls/letsencrypt.yaml`, `k8s/raspisatr/README.md`;
  новый `mikrotik/public-ingress-raspisatr.rsc`, `mikrotik/README.md`;
  `docs/plan.md`, `docs/versions.md`.
- внешние эффекты: на MikroTik появляются 2 dst-nat и 2 forward accept правила
  (WAN :80/:443 → `192.168.88.214`); в Cloudflare — A-запись
  `*.homelab.rupreht.ru` (DNS only) и TXT `_acme-challenge` на время DNS-01;
  перевыпуск сертификата `raspisatr-tls` (2 SAN'а); `raspisatr` становится
  доступен из интернета по HTTPS и HTTP (редирект), остальной кластер — нет.

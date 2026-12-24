# Design

## Context

См. proposal.md — Why. Текущее состояние (проверено 24.12.2026 в кластере и
DNS):

- `gateway-system/raspisatr-gateway` (Cilium Gateway, gatewayClassName `cilium`,
  LB-IP `192.168.88.214` через `lbipam.cilium.io/ips`, метка `bgp: advertise`),
  listener'ы `http-raspisatr` (:80) и `https-raspisatr` (:443, Secret
  `raspisatr-tls`), оба с hostname `raspisatr.homelab.rupreht.ru` и
  `allowedRoutes` только из ns `dev-raspisatr`; HTTPRoute `raspisatr-webui`
  (`/app*`, `/static*`, `/calendar/*`), `raspisatr-api` (`/arrival/*`,
  `/cancel/*`, `/media/*`), `raspisatr-http-redirect` (301 → https).
- `Certificate gateway-system/raspisatr-tls` (`k8s/raspisatr/tls/letsencrypt.yaml`):
  `dnsNames: [raspisatr.homelab.rupreht.ru]`, issuer `ClusterIssuer
  letsencrypt-prod` (ACME prod, DNS-01 Cloudflare, Secret
  `cert-manager/cloudflare-api-token`), `READY=True`, `2160h/720h`; `Ready`-
  сертификат Let's Encrypt отдаётся Gateway'ем.
- Публичный DNS: `dig @1.1.1.1 raspisatr.homelab.rupreht.ru` → `92.54.127.201`
  (WAN-IP, DNS only); `foo.homelab.rupreht.ru` и `kube.homelab.rupreht.ru` — пусто.
- MikroTik: правил dst-nat/forward с comment `public ingress`/`kube api` нет,
  WAN закрыт дефолтным `drop all from WAN not DSTNATed`; WAN-интерфейс `ether1`,
  RouterOS 7.25.3.
- LAN: DNS-запись `raspisatr.homelab.rupreht.ru` → `192.168.88.214` в статике
  MikroTik (`mikrotik/dns-static-raspisatr.rsc`).

## Целевая среда

Kubernetes v1.36.8 (3 control-plane ноды `nuc1`–`nuc3`), Cilium 1.20.5 (Gateway
API, LB IPAM, BGP), cert-manager v1.21.3, Gateway API CRD v1.6.3, MikroTik
RouterOS 7.25.3 (`ether1` — WAN, `192.168.88.1`), DNS-зона `rupreht.ru` в
Cloudflare. Версии не меняются.

## Goals / Non-Goals

**Goals:**

- Публичный HTTPS-вход `https://raspisatr.homelab.rupreht.ru` из интернета;
- редирект HTTP → HTTPS для raspisatr и любого хоста `*.homelab.rupreht.ru`;
- wildcard DNS + wildcard TLS + wildcard listener'ы под будущие `raspisatr-tg`/
  `raspisatr-max` (новый поддомен = только HTTPRoute + конфиг приложения);
- LAN-доступ и остальной кластер не затронуты.

**Non-Goals:**

- публикация любых других сервисов и путей (`.lan`, `.211`/`.212`/`.213`,
  kube-api 6443, `/internal/*`, `/healthz`, `/metrics`);
- Cloudflare proxy/WAF, rate-limit на Gateway, новые HTTPRoute'ы Stage 2;
- изменение `ClusterIssuer`, cert-manager, BGP/LB-пула, LAN DNS MikroTik.

## Decisions

### D1. Единый wildcard-listener вместо трёх listener'ов

`raspisatr-gateway` получает два listener'а с hostname `*.homelab.rupreht.ru`:
`http-homelab-rupreht` (HTTP :80) и `https-homelab-rupreht` (HTTPS :443, TLS
Terminate, Secret `raspisatr-tls`); прежние `http-raspisatr`/`https-raspisatr`
удаляются (имена listener'ов меняются — `sectionName` в `parentRefs` HTTPRoute'ов
обновляется на новые). `allowedRoutes` остаётся только для ns `dev-raspisatr`.
Альтернатива «оставить listener `raspisatr.homelab.rupreht.ru` и добавить рядом
wildcard-listener на том же порту» отклонена: пересекающиеся hostname'ы на одном
порту — лишний конфликтный сценарий в SNI/filter-chain; wildcard-listener
покрывает и `raspisatr.homelab.rupreht.ru`.

Маршруты:
- `raspisatr-webui`, `raspisatr-api` — без изменений hostnames
  (`raspisatr.homelab.rupreht.ru`) и путей; вариант hostname уже listener'а
  (specific hostname на wildcard-listener); корень `/` не замаршрутизирован
  (`404`, рабочие пути — `/app*`, `/static*`, `/calendar/*`, `/arrival/*`,
  `/cancel/*`, `/media/*`);
- `raspisatr-http-redirect` — `hostnames: ["*.homelab.rupreht.ru"]`, `PathPrefix
  /` → `RequestRedirect` 301 `scheme: https` (wildcard в hostnames HTTPRoute
  допустим Gateway API v1; проверено `Accepted=True`); Envoy в `Location`
  добавляет явный порт (`https://host:443/path`);

### D2. Wildcard-сертификат в существующем `Certificate raspisatr-tls`

`dnsNames: ["*.homelab.rupreht.ru"]` в `k8s/raspisatr/tls/letsencrypt.yaml`;
Secret остаётся `gateway-system/raspisatr-tls`, продление `2160h/720h` тем же
cert-manager'ом и `ClusterIssuer letsencrypt-prod` (DNS-01 Cloudflare создаёт TXT
`_acme-challenge.homelab.rupreht.ru`, затем удаляет). Wildcard покрывает и
`raspisatr.homelab.rupreht.ru`, поэтому точный SAN в `dnsNames` НЕ добавляется:
выявлено при apply (24.12.2026) — Let's Encrypt отклоняет заказ с одновременно
exact- и wildcard-именем: `order is in "errored" state: 400
urn:ietf:params:acme:error:malformed: Domain name "raspisatr.homelab.rupreht.ru"
is redundant with a wildcard domain in the same request`.

Альтернатива «два Certificate/Secret и пересекающиеся listener'ы» отклонена:
один wildcard-listener — один сертификат, меньше объектов. Wildcard TLS покрывает
только один уровень меток (`*.homelab.rupreht.ru`), вложенные
`a.b.homelab.rupreht.ru` потребуют отдельного SAN/HTTPRoute.

### D3. MikroTik: `mikrotik/public-ingress-raspisatr.rsc`

Новый идемпотентный скрипт (create-if-missing по comment, баннер, SETTINGS,
sanity-checks, отчёт `:put`):
- SETTINGS: `wanIp` (placeholder — вписывается перед импортом), `wanInterface
  "ether1"`, `gatewayIp "192.168.88.214"`, `httpPort 80`, `httpsPort 443`;
- nat: dst-nat `<wanIp>:80` → `192.168.88.214:80` (comment
  `public ingress 80 -> raspisatr .214`), dst-nat `<wanIp>:443` →
  `192.168.88.214:443` (comment `public ingress 443 -> raspisatr .214`),
  `in-interface=ether1`, `protocol=tcp`;
- filter: forward accept `in-interface=ether1 dst-address=192.168.88.214
  protocol=tcp dst-port=80` (comment `public ingress forward 80 raspisatr`) и
  аналогично `443` (comment `public ingress forward 443 raspisatr`),
  `connection-state=new`; остальное режет существующее дефолтное правило
  `drop all from WAN not DSTNATed`.
- sanity: `wanIp` не пуст и не из LAN `192.168.88.0/24`, `gatewayIp` из LAN,
  меню `/ip/firewall/nat` и `/ip/firewall/filter` доступны, не создавать правил
  при пустом `wanIp`.

Порт 80 открывается, потому что выбран DNS only (D4): редирект HTTP → HTTPS
делает Envoy (`RequestRedirect` 301), а не Cloudflare. Отдельных правил для
`6443`, `.2`, `.211`/`.212`/`.213` нет. Комментарии `public ingress` выбраны,
чтобы старые/новые проверки и удаление по comment работали единообразно
(`close-public-ingress.rsc` не меняется).

### D4. DNS: Cloudflare, DNS only

Cloudflare API (scoped token из Secret `cert-manager/cloudflare-api-token`, вызов
с `nuc1`, токен в git не попадает): создать A-запись `*.homelab.rupreht.ru` →
WAN-IP, `proxied=false` (idempotent: если запись есть — сверить content/proxied).
Существующая A-запись `raspisatr.homelab.rupreht.ru` → `92.54.127.201` уже
DNS only — не меняется. DNS only выбран оператором (решение 2): нет зависимости
от тарифа Cloudflare для proxied wildcard, TLS end-to-end Let's Encrypt, редирект
на Envoy.

### D5. Будущие хосты `raspisatr-tg`, `raspisatr-max`

Wildcard DNS `*.homelab.rupreht.ru` + SAN `*.homelab.rupreht.ru` + wildcard-
listener'ы уже покрывают `raspisatr-tg.homelab.rupreht.ru` и
`raspisatr-max.homelab.rupreht.ru`: в будущем change достаточно HTTPRoute с этими
hostname'ами (в ns `dev-raspisatr`/новом разрешённом namespace) и конфига
приложения; DNS, сертификат, MikroTik не меняются. Сейчас HTTPRoute'ов для них
нет → `404`.

### Порядок применения

Все шаги идемпотентны; порядок — сначала кластер/сертификат, потом MikroTik, потом
wildcard DNS (чтобы каждый шаг не ломал уже работающее):

1. Git/кластер: правки `k8s/raspisatr/tls/letsencrypt.yaml` и
   `k8s/raspisatr/gateway.yaml`; `kustomize build k8s/raspisatr | kubectl apply
   -f -` (или `argocd app sync raspisatr`); дождаться
   `certificate/raspisatr-tls` `Ready=True` с двумя SAN'ами, проверить
   `Accepted=True`/`ResolvedRefs=True` у всех HTTPRoute; проверить LAN
   `--resolve` (cert, redirect, 404).
2. MikroTik: `mikrotik/public-ingress-raspisatr.rsc` импорт с `wanIp`; проверить
   правила и повторный импорт (`already present`).
3. Внешняя проверка: HTTPS `200 0`/`302 0`, HTTP `301` на HTTPS, остальной WAN
   закрыт (6443, прочие порты).
4. Cloudflare: A `*.homelab.rupreht.ru` → WAN-IP, `proxied=false`; проверка
   `dig`, wildcard-TLS через `openssl s_client -servername foo...`, HTTP-редирект
   и `404`/`404` на foo-хосте.
5. Документация (`docs/plan.md`, `docs/versions.md`, README), закрытие tasks,
   `openspec validate --all --strict`, архивация change.

### Откат

1. MikroTik: удалить правила по comment (`/ip/firewall/nat remove [find where
   comment~"public ingress"]`, аналогично filter) — WAN закрывается сразу,
   LAN-доступ остаётся.
2. Cloudflare: удалить A-запись `*.homelab.rupreht.ru` (через API/UI).
3. Git/кластер: вернуть `gateway.yaml` (listener'ы `raspisatr`/http/https) и
   `letsencrypt.yaml` (один SAN `raspisatr.homelab.rupreht.ru`) — cert-manager
   перевыпускает сертификат, лишний SAN/Secret-данные уходят; удалить
   `mikrotik/public-ingress-raspisatr.rsc`; `kubectl apply`.
Остаётся после отката: `Certificate raspisatr-tls`/Secret, cert-manager,
ClusterIssuer, LAN-доступ `.214`, A-запись `raspisatr.homelab.rupreht.ru` в
Cloudflare (не даёт доступа при закрытом WAN — как было до change). LB-IP `.214`
продолжает использоваться (не освобождается).

## Риски / Trade-offs

- [Публикация панели владельца и api] → наружу доступны `/app*`, `/static*`,
  `/calendar/*`, `/arrival/*`, `/cancel/*`, `/media/*`; авторизация — существующая
  (сессия владельца, токены arrival/cancel). Внутренние контуры `/internal/*`,
  `/healthz`, `/metrics` не замаршрутизированы → `404`. Rate-limit/WAF в этом
  change нет (осознанный выбор оператора, DNS only); откат — снятие WAN-правил.
- [DNS only] → WAN-IP выдан публично (как у `kube`), нет Cloudflare WAF/DDoS;
  поверхность ограничена одним LB-IP `.214` и портами 80/443.
- [Wildcard TLS = один уровень меток] → `a.b.homelab.rupreht.ru` не входит в SAN
  (DNS wildcard может резолвить) → TLS-ошибка; вложенные хосты — отдельный change.
- [Rate-limit Let's Encrypt] → один перевыпуск на wildcard SAN; при ошибке
  смотреть `kubectl -n cert-manager describe order/challenge` (именно так выявлен
  `400 malformed` про redundant exact+wildcard SAN — исправлено в D2).
- [Пересечение listener'ов/маршрутов] → D1 убирает пересечение (один wildcard
  listener); wildcard hostname в HTTPRoute проверяется `Accepted=True`, fallback —
  пустой `hostnames` у redirect-маршрута.
- [Sync Argo CD ручной] → изменение Gateway/HTTPRoute применится только после
  `argocd app sync raspisatr` (или ручного `kubectl apply`); без `--prune`.
- [Кворум etcd / TopoLVM / ёмкость `nuc3`] → change не рестартует control-plane
  ноды и поды состояния, не создаёт томов/PV, не повышает заметно нагрузку
  (`nuc3` не затронут): риска для кворума/данных нет.

## Проверка принципов проекта

| Гейт (.clinerules/SDD.md) | Статус |
| --- | --- |
| Идемпотентность | да: create-if-missing по comment в `.rsc`, `kubectl apply`, idempotent Cloudflare API-вызов (сверка/обновление записи) |
| Секреты вне git | да: Cloudflare token берётся из Secret кластера, `wanIp` — placeholder в `SETTINGS`, реальные значения — в README/применении |
| Пины версий | новых версий нет: используются Cilium 1.20.5, cert-manager v1.21.3, RouterOS 7.25.3, Gateway API CRD v1.6.3 из `docs/versions.md` |
| Закрытый контур | да: новых образов/чартов нет |
| Сеть по плану | да: только `192.168.88.214` из LB-пула `.200–240`; новых подсетей/VIP нет |
| Кворум etcd / TopoLVM / ёмкость `nuc3` | ок: control-plane не перезапускается, томов не добавляется, `nuc3` не затрагивается |
| Откат | да: порядок и остаточные объекты описаны выше |

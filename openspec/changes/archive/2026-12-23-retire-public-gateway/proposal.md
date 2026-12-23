# Proposal

## Why

WAN-доступ к IdP `sso.homelab.rupreht.ru` уже закрыт (`close-public-ingress`,
23.12.2026), но кластерные объекты публичного входа оставлены временно. Теперь
оператор решил удалить `keycloak-public` и всё связанное с ним: HTTPRoute,
ReferenceGrant, Gateway `public-gateway` (LB-IP `.220`), Certificate/Secret и
ClusterIssuer'ы, Argo CD Application `public-gateway`, манифесты в git, DNS-запись
Cloudflare, а также вернуть Keycloak к одному штатному hostname
`https://sso.homelab.lan` (убрать костыль `--hostname-strict=false`, нужный только
для второго — публичного — входа).

cert-manager (ns `cert-manager`) и его Secret'ы (`cloudflare-api-token`,
ACME-ключи) по решению оператора **остаются** установленными (используются для
будущих сертификатов).

## What Changes

- Кластер: удалить HTTPRoute `public-gateway/keycloak-public`, ReferenceGrant
  `keycloak/keycloak-http-public-gateway`, Gateway `public-gateway` + его Service
  `cilium-gateway-public-gateway` (LB-IP `.220` освобождается), Certificate/Secret
  `sso-homelab-rupreht-ru`, ClusterIssuer'ы `letsencrypt-prod`/`letsencrypt-staging`,
  namespace `public-gateway`; удалить Argo CD Application `public-gateway`.
  ReferenceGrant `keycloak-tls` и cert-manager не затрагиваются.
- Git: удалить `k8s/public-gateway/` и `apps/public-gateway/application.yaml`,
  убрать namespace `public-gateway` из `apps/homelab-project.yaml`; обновить
  `mikrotik/close-public-ingress.rsc` (оставить только фактически удаляемое —
  правила kube-api 6443, комментарий про 443 — исторический), документацию и
  спеки.
- Cloudflare (вне git): удалить A-запись `sso.homelab.rupreht.ru` (и возможные
  TXT `_acme-challenge.sso.homelab.rupreht.ru`) токеном из Secret'а
  `cert-manager/cloudflare-api-token` (сам Secret остаётся).
- Keycloak: в `k8s/keycloak/deployment.yaml` вернуть
  `--hostname=https://sso.homelab.lan` вместо `--hostname-strict=false`; один
  рестарт пода Keycloak, проверка issuer/discovery и OIDC-входа Argo CD.

## Вне области

- Удаление cert-manager, Secret'ов `cloudflare-api-token`/ACME-ключей и
  ClusterRole/CRD cert-manager — остаются.
- Удаление ReferenceGrant `keycloak-tls`, Keycloak TLS-сертификата, LAN-входов
  `*.homelab.lan` (`.211`/`.212`/`.213`) и VIP API `192.168.88.2:6443`.
- Изменение MikroTik LAN DNS (`sso.homelab.lan`), правил kube-api (уже закрыты) и
  BGP/LB-пула (`.220` просто перестаёт использоваться).
- Обновление offline-набора образов cert-manager в `images/` (оставляем как есть).

## Capabilities

- `network/public-ingress`: объекты публичного входа Keycloak удалены из кластера
  и репозитория; LAN-доступ `https://sso.homelab.lan` не меняется.
- `cluster/gitops-delivery`: список Applications без `public-gateway`.
- `access/developer-access`: Keycloak работает с фиксированным hostname
  `https://sso.homelab.lan` (issuer не зависит от Host/Forwarded).

## Impact

- пути: `k8s/public-gateway/` (удаляется), `apps/public-gateway/` (удаляется),
  `apps/homelab-project.yaml`, `k8s/keycloak/deployment.yaml`,
  `mikrotik/close-public-ingress.rsc`, `mikrotik/README.md`,
  `k8s/kube-api-public-ingress/README.md`, `k8s/argocd/README.md`,
  `k8s/keycloak/README.md`, `docs/plan.md`, `docs/versions.md`.
- внешние эффекты: LB-IP `.220` освобождён; A-запись `sso.homelab.rupreht.ru`
  удалена из Cloudflare; Keycloak перезапущен один раз (короткий разрыв OIDC);
  LAN-входы и API не меняются.

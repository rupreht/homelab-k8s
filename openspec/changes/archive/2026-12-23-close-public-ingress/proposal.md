# Proposal

## Why

Оператор решил убрать публикацию сервисов лаборатории в интернет: внешний
доступ к IdP Keycloak (`sso.homelab.rupreht.ru`, WAN:443 → `192.168.88.220`) и
к Kubernetes API (`kube.homelab.rupreht.ru:6443`, WAN:6443 → VIP `192.168.88.2`)
больше не нужен. Доступ должен остаться только из LAN: `*.homelab.lan`
(`sso.homelab.lan`, `argocd.homelab.lan`, мониторинг) и VIP API-сервера
`192.168.88.2:6443`.

Живая проверка 23.12.2026 показала, что на MikroTik всё ещё присутствуют
правила публичного входа на портах 443 и 6443 (несмотря на запись в
`docs/plan.md` о снятии публичного API 21.12.2026), поэтому WAN-доступ нужно
закрыть фактически — на MikroTik.

## What Changes

- MikroTik: удалить 4 правила — dst-nat `WAN:443 → 192.168.88.220:443`
  (comment `public ingress 443 -> gateway .220`), forward accept
  `public ingress forward 443`, dst-nat `WAN:6443 → 192.168.88.2:6443`
  (comment `kube api 6443 -> vip .2`), forward accept `kube api forward 6443`.
- Скрипты создания правил `mikrotik/public-ingress.rsc` и
  `mikrotik/kube-api-public-ingress.rsc` заменяются одним идемпотентным
  скриптом закрытия `mikrotik/close-public-ingress.rsc` (повторный импорт
  безопасен, правила удаляются по comment), чтобы повторный импорт старых
  скриптов не открыл доступ заново.
- Спецификации `network/public-ingress`, `network/kube-api-public-ingress` и
  сценарий WAN-проверки в `cluster/gitops-delivery` приводятся к состоянию
  «WAN-доступ закрыт на MikroTik, LAN-доступы сохранены».
- Документация: `mikrotik/README.md`, `k8s/public-gateway/README.md`,
  `k8s/kube-api-public-ingress/README.md`, `docs/plan.md`, `docs/versions.md`.

## Вне области

- Кластерные объекты публичного входа не удаляются (решение оператора):
  Gateway `public-gateway` (`.220`), HTTPRoute `keycloak-public`,
  ReferenceGrant, ClusterIssuer'ы Let's Encrypt, Certificate/Secret
  `sso-homelab-rupreht-ru`, `certSANs`/apiserver (уже без публичного SAN) —
  остаются как есть; `public-gateway` в Argo CD остаётся `Synced`.
- DNS-записи Cloudflare (`sso.homelab.rupreht.ru`, `kube.homelab.rupreht.ru`
  → WAN-IP) не меняются (вне git; порты на WAN закрыты).
- Удаление `cert-manager`, Secret `cloudflare-api-token`, Gateway/HTTPRoute,
  правки `kube-apiserver` и LAN DNS (`*.homelab.lan`) не выполняются.
- Публикация чего-либо ещё из WAN (VPS/WireGuard, kube-api) — отдельные
  изменения.

## Capabilities

### New Capabilities

<!-- нет: меняются существующие спеки network/public-ingress,
network/kube-api-public-ingress, cluster/gitops-delivery -->

### Modified Capabilities

- `network/public-ingress`: WAN-публикация через MikroTik закрыта; кластерные
  объекты сохранены; LAN-доступ к IdP не меняется.
- `network/kube-api-public-ingress`: WAN-доступ к API на 6443 закрыт; LAN-VIP
  `192.168.88.2:6443` сохранён.
- `cluster/gitops-delivery`: сценарий проверки отсутствия WAN-публикации Argo CD
  формулируется без ссылки на удаляемый `mikrotik/public-ingress.rsc`.

## Impact

- затрагиваемые пути репозитория: `mikrotik/close-public-ingress.rsc` (новый),
  `mikrotik/public-ingress.rsc` и `mikrotik/kube-api-public-ingress.rsc`
  (удаляются), `mikrotik/README.md`, `k8s/public-gateway/README.md`,
  `k8s/kube-api-public-ingress/README.md`, `k8s/argocd/argocd-gateway.yaml`
  (комментарий), `docs/plan.md`, `docs/versions.md`,
  `openspec/changes/close-public-ingress/`.
- внешние эффекты: на MikroTik исчезают правила dst-nat/forward на WAN:443 и
  WAN:6443 (WAN-порты закрываются немедленно); LB-IP `.220` и VIP `.2`
  остаются в кластере; LAN-доступы `sso.homelab.lan`, `argocd.homelab.lan`,
  `grafana/alertmanager/hubble.homelab.lan` и VIP `.2:6443` не меняются.

# Proposal

## Why

Dev-стенд raspisatr опубликован из LAN по `https://raspisatr.homelab.rupreht.ru`
(Cilium Gateway `raspisatr-gateway`, LB-IP `192.168.88.214`), но TLS-сертификат
`raspisatr-tls` выпущен лабораторным CA `homelab-ca`. Браузеры и клиенты, не
доверяющие этому CA, получают ошибку сертификата, а ручной скрипт
`k8s/raspisatr/tls/issue-cert.sh` не продлевает сертификат автоматически (срок
365 дней, перевыпуск руками).

Нужен публично доверенный сертификат Let's Encrypt с автоматическим продлением
— без открытия публичного входа в кластер (WAN-доступ закрыт 23.12.2026, change
`retire-public-gateway` / `close-public-ingress`).

## What Changes

- `ClusterIssuer letsencrypt-prod` (cert-manager ACME, DNS-01 через Cloudflare
  API-токен из существующего Secret'а `cert-manager/cloudflare-api-token`,
  ACME-ключ аккаунта — `cert-manager/letsencrypt-prod-account-key`): публичного
  входа не требует, сертификат подтверждается TXT-записью в зоне `rupreht.ru`.
- `Certificate raspisatr-tls` в namespace `gateway-system` для домена
  `raspisatr.homelab.rupreht.ru`; cert-manager сам создаёт и продлевает Secret
  `gateway-system/raspisatr-tls`, на который уже ссылается listener
  `https-raspisatr` Gateway `raspisatr-gateway`.
- Манифесты в git: `k8s/raspisatr/tls/letsencrypt.yaml` + ресурс в
  `k8s/raspisatr/kustomization.yaml` (Argo CD Application `raspisatr`;
  AppProject уже разрешает `cert-manager.io/ClusterIssuer` и ns
  `gateway-system`).
- `homelab-ca`-скрипт `k8s/raspisatr/tls/issue-cert.sh` остаётся как аварийный
  fallback; README и спека `network/public-ingress` обновляются.

## Capabilities

### New Capabilities

<!-- нет: новых capability не вводится -->

### Modified Capabilities

- `network/public-ingress`: разрешается `ClusterIssuer letsencrypt-prod` для
  DNS-01-выпуска сертификата raspisatr (публичный вход и WAN-порты при этом
  по-прежнему отсутствуют); добавляется требование о действующем сертификате
  Let's Encrypt на `raspisatr.homelab.rupreht.ru` с авто-продлением.

## Impact

- затрагиваемые пути репозитория: `k8s/raspisatr/tls/letsencrypt.yaml` (новый),
  `k8s/raspisatr/kustomization.yaml`, `k8s/raspisatr/README.md`,
  `k8s/raspisatr/tls/issue-cert.sh` (комментарий/назначение),
  `openspec/specs/network/public-ingress/spec.md` (после архивации),
  `docs/plan.md`, `docs/versions.md`.
- внешние эффекты: транзакции ACME к Let's Encrypt (`acme-v02.api.letsencrypt.org`)
  и временные TXT-записи `_acme-challenge.raspisatr.homelab.rupreht.ru` в
  Cloudflare (создаёт и удаляет solver cert-manager'а); WAN-порты не
  открываются, правила MikroTik не меняются, LB-IP `.214` уже занят Gateway
  `raspisatr-gateway`; новые образы/чарты не ставятся (закрытый контур не
  затрагивается; cert-manager уже установлен).
- доступ: не закрывается и не ограничивается; LAN-вход
  `https://raspisatr.homelab.rupreht.ru` продолжает работать, меняется только
  издатель TLS-сертификата (краткое окно замены Secret'а — секунды, Gateway
  перечитывает Secret без рестарта).

## Вне области

- Публикация raspisatr в WAN (dst-nat / WAN-правила MikroTik, HTTPRoute из
  внешнего Gateway, публичный LB-IP) — не требуется, DNS-01 работает без входа.
- Изменение/удаление существующей публичной A-записи
  `raspisatr.homelab.rupreht.ru → 92.54.127.201` в Cloudflare (для DNS-01 не
  нужна; при необходимости снимается отдельно).
- `ClusterIssuer letsencrypt-staging` и перевыпуск сертификатов других сервисов
  (`homelab-ca` для `*.homelab.lan`, Keycloak, Argo CD, monitoring, registry).
- Удаление `k8s/raspisatr/tls/issue-cert.sh` и переход остальных приложений с
  `homelab-ca` на Let's Encrypt.
- Изменения Keycloak/SSO для raspisatr, конфигурации приложения и образов.

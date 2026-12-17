# Proposal

## Why

Kubernetes API-сервер кластера доступен только из LAN по VIP `192.168.88.2:6443`
(kube-vip). Снаружи `kubectl`, `helm` и CI/CD-клиенты до API не доходят: MikroTik
принимает из WAN только TCP/443 и направляет его в публичный Cilium Gateway
(`network/public-ingress`). Нужен внешний вход именно в API по публичному имени
`kube.homelab.rupreht.ru` (порт 6443), не открывая остальные порты и адреса LAN.

## What Changes

- MikroTik: отдельное правило `dst-nat <WAN-IP>:6443 → 192.168.88.2:6443` и
  точечный `forward accept` с WAN-интерфейса на VIP API-сервера (новый `.rsc`,
  create-if-missing, идемпотентный). NAT указывает на VIP, поэтому HA kube-vip
  сохраняется: при failover адрес переезжает, правило не меняется.
- TLS: сертификат kube-apiserver получает DNS SAN `kube.homelab.rupreht.ru`
  через `apiServer.certSANs` в `kube-system/kubeadm-config`; перевыпуск
  сертификата на каждой control-plane ноде по одной (`kubeadm certs renew
  apiserver`), прежние SAN (`192.168.88.2`, `kubernetes*`, имена нод, `10.96.0.1`)
  сохраняются. TLS терминирует сам API-сервер (без Gateway/cert-manager).
- DNS: публичная A-запись `kube.homelab.rupreht.ru` → WAN-IP MikroTik (DNS only,
  без прокси Cloudflare).
- Внешний kubeconfig и runbook: `server: https://kube.homelab.rupreht.ru:6443`,
  CA и клиентская аутентификация — как в существующих способах (клиентские
  сертификаты CA / OIDC-токены Keycloak), без `insecure-skip-tls-verify`.
- Спека `network/public-ingress`: требование «публичный вход только через
  выделенный LB-IP шлюза» дополняется документированным исключением для
  Kubernetes API на отдельном порту 6443.

## Capabilities

### New Capabilities

- `network/kube-api-public-ingress`: публикация Kubernetes API-сервера (VIP
  `192.168.88.2:6443`) из WAN по `kube.homelab.rupreht.ru:6443` — правила
  MikroTik, сертификат apiserver с публичным hostname, аутентификация и аудит,
  DNS и внешний kubeconfig.

### Modified Capabilities

- `network/public-ingress`: публичный вход сервисов кластера (HTTP/HTTPS через
  порт 443) остаётся только через выделенный LB-IP публичного Gateway; правило
  дополняется явным исключением — Kubernetes API публикуется отдельным
  правилом на порту 6443 прямо на VIP `.2` (не через пул `.200–240`).

## Impact

- затрагиваемые пути репозитория: `mikrotik/kube-api-public-ingress.rsc`
  (новый), `mikrotik/README.md`, `k8s/kube-api-public-ingress/README.md`
  (новый runbook), `k8s/kube-vip/README.md` (ссылка на публичный вход),
  `docs/plan.md`, `docs/versions.md` (фактическая прошивка RouterOS 7.25.3),
  спеки `openspec/specs/network/…`.
- внешние эффекты: A-запись `kube.homelab.rupreht.ru` → WAN-IP `92.54.127.201`
  (Cloudflare, DNS only); на MikroTik открывается WAN `6443/tcp` только на
  `192.168.88.2:6443`; перевыпуск сертификата apiserver на трёх нодах
  (кратковременный рестарт kube-apiserver по одной ноде); новых LB-IP, подов,
  образов и пакетов нет.
- риск: API-сервер становится доступен из интернета (анонимный доступ ограничен
  `system:public-info-viewer`, аудит уже включён); сужение источников
  (`src-address-list` на MikroTik) — отдельное решение оператора.

## Вне области

- OIDC-вход в API из интернета: issuer Keycloak остаётся LAN-hostname
  `https://sso.homelab.lan/realms/homelab`, публичный issuer — отдельный change
  (для внешнего доступа используется клиентский сертификат CA / break-glass).
- Allowlist источников WAN по IP (`src-address` / firewall address-list) —
  сейчас порт 6443 открыт всему интернету; сужение — по решению оператора.
- Порт 443 и TLS-passthrough через Cilium Gateway (`TLSRoute`): API публикуется
  на 6443; порт 443 остаётся за публичным Gateway (`sso.homelab.rupreht.ru`).
- Отключение анонимного доступа (`--anonymous-auth=false`) и прочие изменения
  флагов kube-apiserver: поведение аутентификации не меняется.
- Публикация SSH (`22/tcp`) и прочих портов нод, etcd (`2379–2380/tcp`),
  kubelet; доступ к подам и Service'ам кластера из WAN.
- Автоматическая выдача клиентских сертификатов и хранение kubeconfig в git.

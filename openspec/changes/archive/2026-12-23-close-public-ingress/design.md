# Design

## Context

См. proposal.md — Why. Состояние на 23.12.2026 (сверено с MikroTik и кластером):

- MikroTik `192.168.88.1`, RouterOS 7.25.3, WAN `ether1` = `92.54.127.201`:
  - `/ip/firewall/nat`: `chain=dstnat dst-address=92.54.127.201 dst-port=443
    → 192.168.88.220:443` (comment `public ingress 443 -> gateway .220`) и
    `dst-port=6443 → 192.168.88.2:6443` (comment `kube api 6443 -> vip .2`);
  - `/ip/firewall/filter`: `chain=forward in-interface=ether1 dst-address=
    192.168.88.220 dst-port=443 accept` (`public ingress forward 443`) и
    `dst-address=192.168.88.2 dst-port=6443 accept` (`kube api forward 6443`).
- Кластер: Gateway `public-gateway` (ns `public-gateway`, LB-IP `.220`,
  `Programmed=True`, Argo CD Application `public-gateway` Synced/Healthy),
  HTTPRoute `keycloak-public` → `keycloak-http:80`, Certificate/Secret
  `sso-homelab-rupreht-ru`; `kubeadm-config` без `DNS:kube.homelab.rupreht.ru`
  в `certSANs`, `apiserver.crt` без публичного SAN (снято 21.12.2026).
- LAN-доступы: `sso.homelab.lan` (`.211`, `homelab-ca`), `argocd.homelab.lan`
  (`.213`), `grafana/alertmanager/hubble.homelab.lan` (`.212`), VIP API
  `192.168.88.2:6443` — работают.
- Cloudflare DNS (вне git): A-записи `sso.homelab.rupreht.ru` и
  `kube.homelab.rupreht.ru` указывают на `92.54.127.201`.

## Goals / Non-Goals

**Goals:**

- фактически закрыть WAN-доступ к 443 (public-gateway) и 6443 (VIP API) на
  MikroTik;
- не затронуть LAN-доступы `*.homelab.lan` и VIP `192.168.88.2:6443`;
- привести репозиторий к фактическому состоянию: идемпотентный скрипт закрытия
  вместо create-скриптов, обновлённые README/спеки/docs.

**Non-Goals:**

- удаление кластерных объектов `public-gateway` / cert-manager / Certificate
  (решение оператора: оставить);
- удаление DNS-записей Cloudflare и Secret `cloudflare-api-token`;
- изменение `kube-apiserver` (`certSANs`, loopback-kubeconfig уже сделаны
  21.12.2026);
- возврат/публикация каких-либо иных WAN-входов.

## Decisions

### D1. Удаление правил на MikroTik по comment (идемпотентно)

Правила удаляются по уникальному comment, а не по позиции в списке:
`public ingress 443 -> gateway .220`, `public ingress forward 443`,
`kube api 6443 -> vip .2`, `kube api forward 6443`. Команда на RouterOS:

```text
/ip/firewall/nat remove [find where comment="public ingress 443 -> gateway .220"]
/ip/firewall/nat remove [find where comment="kube api 6443 -> vip .2"]
/ip/firewall/filter remove [find where comment="public ingress forward 443"]
/ip/firewall/filter remove [find where comment="kube api forward 6443"]
```

Повторное выполнение безопасно: `remove` пустого списка — no-op. После удаления
dst-nat правил входящий с WAN трафик на 443/6443 отбрасывается дефолтным
правилом `drop all from WAN not DSTNATed`; отдельные forward accept больше не
нужны и тоже удаляются.

Альтернатива — отключить (`disable`) правила вместо удаления: отклонена, потому
что оставляет «спящий» публичный вход, который включается одной командой или
импортом старого скрипта.

### D2. Кластерные объекты `public-gateway` остаются

Gateway `public-gateway` (`.220`), HTTPRoute, ReferenceGrant, ClusterIssuer'ы и
Certificate остаются в кластере и в Argo CD Application `public-gateway`.
LB-IP `.220` остаётся за Gateway; из LAN (`192.168.88.0/24`) он по-прежнему
отвечает `200` на discovery Keycloak (Host `sso.homelab.rupreht.ru`), из WAN —
недоступен. Это осознанное решение оператора: закрывается только WAN-вход.

### D3. Create-скрипты заменяются идемпотентным скриптом закрытия

`mikrotik/public-ingress.rsc` и `mikrotik/kube-api-public-ingress.rsc`
удаляются из репозитория, вместо них — `mikrotik/close-public-ingress.rsc`:
удаляет четыре правила по comment (create-if-present / remove-if-present),
не требует `wanIp` и WAN-адреса, печатает результат и остатки правил.
Причина: импорт старого create-скрипта после закрытия снова открыл бы доступ.

### D4. DNS-записи Cloudflare не трогаем

A-записи `sso.homelab.rupreht.ru` и `kube.homelab.rupreht.ru` → `92.54.127.201`
остаются в Cloudflare (вне git, правка требует токена). При закрытых портах
WAN они не дают доступа: 443 и 6443 отбрасываются на MikroTik. Удаление
DNS-записей — опциональное действие оператора в Cloudflare UI.

### D5. Спеки и документация синхронизируются с закрытым состоянием

- `network/public-ingress`: требования о WAN-публикации/Let's Encrypt/маршрутизации
  из WAN удаляются, добавляется требование «WAN-доступ к публичному Gateway
  закрыт на MikroTik» (проверка: нет правил на MikroTik, внешний curl → timeout,
  LAN `sso.homelab.lan` → `200`, кластерные объекты на месте).
- `network/kube-api-public-ingress`: требования о публикации API из WAN и DNS/
  внешнем kubeconfig удаляются, добавляется требование «WAN-доступ к Kubernetes
  API закрыт» (нет правил на MikroTik, внешний curl:6443 → timeout, LAN VIP
  `.2:6443` → `ok`, 3 ноды `Ready`).
- `cluster/gitops-delivery`: сценарий «Адрес Argo CD не опубликован в WAN»
  проверяется без удаляемого файла — по выводу MikroTik (нет dst-nat на 443).

## Порядок применения

1. Удалить 4 правила на MikroTik (закрывает WAN-доступ сразу) и проверить
   отсутствие правил и сохранность LAN-доступов.
2. Добавить `mikrotik/close-public-ingress.rsc`, удалить create-скрипты,
   обновить README, `docs/plan.md`, `docs/versions.md`, комментарий в
   `k8s/argocd/argocd-gateway.yaml`.
3. Обновить дельты спек и отметить задачи в `tasks.md`;
   `openspec validate close-public-ingress --strict`.

## Откат

Возврат WAN-доступа (если понадобится) — вернуть create-скрипты из истории git
(`git show <commit>:mikrotik/public-ingress.rsc` и
`kube-api-public-ingress.rsc`), заполнить `wanIp` в локальной копии и
импортировать; кластерные объекты и Certificate уже на месте, повторная правка
кластера не требуется. При откате вернуть прежние дельты спек и документацию.

## Risks / Trade-offs

- **Внешние клиенты IdP и API теряют доступ** — подтверждено оператором
  23.12.2026; LAN-входы и VIP не затрагиваются.
- **DNS-записи остаются** — безвредны при закрытых портах; при желании оператор
  удаляет их в Cloudflare.
- **Скрипт удаления не требует WAN-IP** — нельзя случайно «переоткрыть» порт
  при импорте.
- **`public-gateway` в Argo CD продолжает синхронизироваться** — сертификат
  Let's Encrypt продолжит продлеваться, но снаружи не используется.

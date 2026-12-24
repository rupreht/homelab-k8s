# MikroTik RouterOS 7.25.3 — конфигурация для k8s-лаборатории

Здесь лежат готовые import-скрипты для MikroTik, обслуживающие лабораторию на Intel NUC
с Cilium (BGP + LB IPAM). Все три ноды (`nuc1`–`nuc3`) в кластере, поэтому ветки под
`nuc3` в скриптах заполнены и активны: три статических lease и три eBGP-сессии.

## Схема адресов

| Адрес / диапазон | Назначение | Как закрепляется |
| --- | --- | --- |
| `192.168.88.1` | шлюз (MikroTik), router-id | статически на роутере |
| `192.168.88.2` | VIP API server (kube-vip) | **исключён из DHCP** |
| `192.168.88.11` / `.12` / `.13` | ноды `nuc1` / `nuc2` / `nuc3` | статические DHCP-leases |
| `192.168.88.100–199` | динамический DHCP-pool | раздаётся клиентам |
| `192.168.88.200–240` | пул LoadBalancer (Cilium) | **исключён из DHCP** |
| `192.168.88.211` | IdP Keycloak `sso.homelab.lan` (Service `keycloak-http`) | статически в пуле: аннотация `lbipam.cilium.io/ips` + DNS A-запись `dns-static.rsc` |

> Ключевое правило: адреса `.2`, `.11–13` и `.200–240` **не должны выдаваться DHCP**,
> иначе получите ARP-конфликты для VIP и LB-адресов. Сейчас `.103`/`.105`, которые
> ноды получили при установке, возвращены в динамический пул.

## Файлы

- `dhcp-reservations.rsc` — сужение DHCP-pool + статические leases для нод.
- `bgp.rsc` — BGP-инстанс (AS 64512) и eBGP-сессии к трём нодам (AS 64513):
  `nuc1`–`nuc3`, все `ESTABLISHED`.
- `ntp.rsc` — NTP-сервер для LAN: источник времени для `chrony` на нодах
  (`server 192.168.88.1`); по умолчанию на RouterOS выключен.
- `dns-static.rsc` — статическая A-запись `sso.homelab.lan` → `192.168.88.211`
  (LB-IP IdP Keycloak из пула `.200–240`).
- `dns-static-grafana.rsc`, `dns-static-alertmanager.rsc`, `dns-static-hubble.rsc`
  — статические A-записи `*.homelab.lan` → `192.168.88.212` (LAN-вход мониторинга:
  один Cilium Gateway `monitoring-gateway`).
- `dns-static-argocd.rsc` — статическая A-запись `argocd.homelab.lan` → `192.168.88.213`
  (LAN-вход Argo CD, Cilium Gateway `argocd-gateway`; в WAN не публикуется).
- `close-public-ingress.rsc` — закрытие публичного WAN-входа Kubernetes API:
  идемпотентно удаляет правила dst-nat/forward `WAN:6443 → 192.168.88.2:6443`
  (VIP kube-vip). Публичный Gateway
  (`WAN:443 → .220`, `sso.homelab.rupreht.ru`) и его объекты удалены 23.12.2026;
  create-скрипты `public-ingress.rsc` и `kube-api-public-ingress.rsc` удалены из
  репозитория (история git).
- `dns-static-raspisatr.rsc` — LAN A-запись `raspisatr.homelab.rupreht.ru` →
  `192.168.88.214` (Gateway `public-gateway`, ex-`raspisatr-gateway`; не меняется при публичном входе).
- `dns-static-sso.rsc`, `dns-static-grafana-public.rsc` — LAN A-записи
  `sso.homelab.rupreht.ru` и `grafana.homelab.rupreht.ru` → `192.168.88.214`
  (change `open-external-grafana-sso`: публичные имена на `public-gateway`, в
  LAN резолвятся в `.214`, чтобы не уходить на WAN-IP без hairpin; скрипты
  create-if-missing + исправляют устаревший адрес записи).
- `public-ingress-raspisatr.rsc` — **публичный WAN-вход** (change
  `raspisatr-public-ingress`, 24.12.2026; с change `open-external-grafana-sso`
  через него же публикуются `sso.homelab.rupreht.ru` и
  `grafana.homelab.rupreht.ru`): 2 dst-nat (`<WAN-IP>:80` и
  `<WAN-IP>:443` → `192.168.88.214`) + 2 точечных forward accept для `.214`;
  `wanIp` — placeholder в SETTINGS; остальной WAN (6443, `.211`/`.212`/`.213`)
  остаётся закрытым.

## Предварительные требования

1. RouterOS **7.25.3** (проверить: `/system/resource/print`).
2. Известны MAC-адреса нод (на ноде: `ip -br link` и `cat /sys/class/net/<iface>/address`).
   MAC `nuc3` уже известен и вписан в `n3mac` (в git коммитим заглушку, рабочая копия —
   реальный MAC).
3. Известны имена DHCP-сервера и пула:

```text
/ip/dhcp-server/print
/ip/pool/print
```

Имя пула зависит от версии прошивки и дефолтной конфигурации (`dhcp_pool0`,
`dhcp_pool1`, `dhcp` и т. п.) — подставьте фактическое из вывода `/ip/pool/print`.

## Применение `dhcp-reservations.rsc`

1. Отредактируйте блок `SETTINGS` в начале файла:
   - `dhcpServer`, `poolName` — подставьте свои;
   - `poolRanges` — диапазон динамики (по умолчанию `192.168.88.100-192.168.88.199`);
   - `n1mac`/`n2mac` — реальные MAC нод `nuc1`/`nuc2`;
   - `n3mac` — MAC ноды `nuc3` (заполнен; пустое значение = резервация `.13`
     пропускается, это поведение сохранено).

   Если оставить MAC-заглушку в `n1mac`/`n2mac` или (при непустом) в `n3mac`, скрипт
   упадёт с ошибкой — это защита от «пустой» резервации.

   > В git реальные MAC не коммитим (правило IaC 1.5): перед коммитом замените
   > значения в `SETTINGS` на заглушки `AA:BB:CC:DD:EE:11` / `AA:BB:CC:DD:EE:22` /
   > `AA:BB:CC:DD:EE:33` (на них и рассчитан sanity-check), а рабочие MAC держите
   > в своей локальной копии.

> **Комментарии в `.rsc` пишутся отдельной строкой.** RouterOS не поддерживает
> `#` в конце строки: `/import` падает с `expected end of command`. Поэтому
> в скриптах этого каталога все пояснения стоят над командами.

2. Winbox → **New Terminal** либо SSH:

```text
/import file=dhcp-reservations.rsc
```

Скрипт:

- сузит диапазон пула (чтобы `.2`, `.11–13`, `.200–240` не выдавались);
- удалит старые/динамические lease для MAC нод;
- создаст статические lease (адрес жёстко закреплён за MAC ноды);
- выведет результат.

> Уже работающая нода останется на прежнем адресе до продления аренды:
> после импорта её нужно перезагрузить или выполнить `dhclient -r/-v`
> (см. раздел «Смена IP уже установленной ноды»).

## Применение `bgp.rsc`

Запускать **после** поднятия нод и включения BGP в Cilium
(`bgpControlPlane.enabled=true` и применённые `CiliumBGPClusterConfig`/`CiliumBGPPeerConfig`).

1. При необходимости поправьте `SETTINGS` (`routerAS`, `nodesAS`, `routerID`, `bgpInstance`, IP нод).
2. Выполните:

```text
/import file=bgp.rsc
```

Скрипт создаст/обновит BGP-инстанс `default` и идемпотентно пересоздаст сессии
`nuc1`, `nuc2`, `nuc3` — сейчас все три активны и в состоянии `ESTABLISHED`
(чтобы убрать сессию выведенной ноды, очистите её `n3ip`).

> `bgp.rsc` создаёт сессию **к** ноде, но она поднимется только когда на ноде
> заработает Cilium BGP Control Plane. Поэтому для новой ноды импортировать скрипт
> нужно **после** `kubeadm join` и запуска Cilium — полный порядок в
> [`../docs/add-nodes.md`](../docs/add-nodes.md). Сейчас на всех трёх нодах Cilium
> работает, поэтому пересоздание сессий скриптом даёт кратковременный разрыв BGP
> (секунды), LB-адреса восстанавливаются сами.

## Применение `ntp.rsc`

Ноды синхронизируют время через `chrony` с `192.168.88.1`
(`images/onprem/late-command.sh`, `images/cloud/scripts/01-base.sh`), а NTP-сервер
на RouterOS по умолчанию выключен. Без этого скрипта в закрытом контуре у нод нет
источника времени, а etcd чувствителен к расхождению часов.

1. Поправьте `SETTINGS` при необходимости: `ntpNetwork` (по умолчанию
   `192.168.88.0/24`), `useLocalClock` (`yes` — отдавать часы роутера, когда
   внешнего источника нет; в закрытом контуре это норма).
2. Выполните:

```text
/import file=ntp.rsc
```

Скрипт включает `/system/ntp/server`, добавляет разрешённую сеть `192.168.88.0/24`
(create-if-missing) и печатает состояние. Повторный импорт ничего не дублирует.

> Если в контуре есть интернет, синхронизируйте сам роутер:
> `/system/ntp/client/set enabled=yes` (сервер отдаёт уже синхронизированное
> время). На старых сборках RouterOS свойство `use-local-clock` может
> отсутствовать — тогда достаточно `enabled=yes`.

## Применение `dns-static.rsc`

Keycloak (IdP для OIDC-входа разработчиков) опубликован Service'ом
`LoadBalancer` на адресе `192.168.88.211` (пул `.200–240`, `docs/plan.md`).
Ноды и ноутбуки резолвят имена через роутер (`nameserver 192.168.88.1`),
поэтому без этой записи не работает `https://sso.homelab.lan/realms/homelab`.

1. При необходимости поправьте `SETTINGS`: `dnsName` (`sso.homelab.lan`),
   `dnsAddress` (`192.168.88.211`), `dnsTtl` (`1d`).
2. Скопируйте файл на роутер и импортируйте:

```text
/import file=dns-static.rsc
```

Скрипт проверяет наличие меню `/ip/dns/static` и принадлежность адреса LAN,
создаёт запись (create-if-missing) и печатает её состояние. Повторный импорт
ничего не дублирует; если запись уже есть — она не меняется.

## Закрытие публичного WAN-входа (`close-public-ingress.rsc`)

WAN-доступ к Kubernetes API (WAN:6443 →
`192.168.88.2:6443`) закрыт 23.12.2026: правила dst-nat/forward удалены на
MikroTik. Публичный Gateway `public-gateway` (`WAN:443 → .220`,
`sso.homelab.rupreht.ru`) и его DNS-запись удалены тогда же (change
`retire-public-gateway`). Скрипт идемпотентен и не требует `wanIp` (удаляет по
comment):

```text
scp mikrotik/close-public-ingress.rsc 192.168.88.1:close-public-ingress.rsc
ssh 192.168.88.1 '/import file=close-public-ingress.rsc'
```

Ожидаемо: `Already absent ...` (после первого запуска — `Removed ...`), выводы
`/ip/firewall/nat/print where comment~"public ingress"` и
`/ip/firewall/filter/print where comment~"public ingress"` пусты. LAN-доступы
`*.homelab.lan` и VIP `192.168.88.2:6443` не затрагиваются (правила `public ingress` 24.12.2026 снова есть — вход
raspisatr на `.214` :80/:443, см. следующий раздел).

## Публичный WAN-вход raspisatr (`public-ingress-raspisatr.rsc`)

Открыт 24.12.2026 (change `raspisatr-public-ingress`): из интернета доступен
только `raspisatr.homelab.rupreht.ru` (и wildcard-зона `*.homelab.rupreht.ru`)
через Cilium Gateway `public-gateway` (LB-IP `192.168.88.214`). Почему :80 и
:443: DNS в Cloudflare — **DNS only** (`proxied=false`), редирект HTTP → HTTPS
(301) делает Envoy на Gateway, поэтому WAN-порт 80 тоже DNAT'ится.

```bash
# wanIp в SETTINGS — фактический WAN-IP (в git — placeholder "")
sed 's|^:local wanIp ""$|:local wanIp "<WAN-IP>"|' mikrotik/public-ingress-raspisatr.rsc \
  > /tmp/public-ingress-raspisatr.rsc
scp /tmp/public-ingress-raspisatr.rsc 192.168.88.1:public-ingress-raspisatr.rsc
ssh 192.168.88.1 '/import file=public-ingress-raspisatr.rsc'
```

Ожидаемо: `dst-nat: ... added` ×2, `forward accept: ... added` ×2;
повторный импорт — `already present` ×4 (идемпотентно). Проверка на роутере:

```text
/ip/firewall/nat/print where comment~"public ingress"
# → 2 dst-nat: 80 и 443 → to-addresses=192.168.88.214, in-interface=ether1
/ip/firewall/filter/print where comment~"public ingress"
# → 2 accept: dst-address=192.168.88.214, dst-port=80/443, in-interface=ether1
```

Откат (действует сразу, LAN-доступ не затрагивается):

```bash
ssh 192.168.88.1 '/ip/firewall/nat remove [find where comment~"public ingress"]'
ssh 192.168.88.1 '/ip/firewall/filter remove [find where comment~"public ingress"]'
```

Из LAN хайрпин на WAN-IP не работает (dst-nat только `in-interface=ether1`) —
внешние проверки — с внешнего хоста; LAN-проверки — `--resolve ...:443:192.168.88.214`.
Runbook: [`../k8s/raspisatr/README.md`](../k8s/raspisatr/README.md).

## Проверка

```text
# пул не содержит зарезервированных адресов
/ip/pool/print

# ноды — статические lease (без флага D), с комментарием
/ip/dhcp-server/lease/print where comment~"k8s"

# BGP-сессии с каждой ноды должны быть ESTABLISHED
/routing/bgp/session/print

# полученные от Cilium /32 маршруты LB-адресов
/ip/route/print where dst-address~"192.168.88"

# публичный WAN-вход: 4 правила raspisatr (80/443 → .214), kube api — нет
/ip/firewall/nat/print detail where comment~"public ingress|kube api"
/ip/firewall/filter/print where comment~"public ingress|kube api"
```

Ожидаемо: 3× `ESTABLISHED` в `/routing/bgp/session` (по одной сессии на ноду),
маршруты `/32` на LB-IP с несколькими nexthop (ECMP) после того, как сервис
`LoadBalancer` будет анонсирован; в правилах публичного входа — 2 dst-nat и 2
forward accept только для `192.168.88.214` :80/:443 (правила kube api 6443 и
старого `.220` отсутствуют — закрыты 23.12.2026, см. `close-public-ingress.rsc`).

NTP (на роутере и на ноде):

```text
/system/ntp/server/print
```

```bash
chronyc sources -v        # ^*192.168.88.1 — выбранный источник
chronyc tracking          # System time: ... , Stratum < 16
```

DNS IdP:

```text
/ip/dns/static/print where name="sso.homelab.lan"
```

```bash
# на каждой ноде и на ноутбуке
getent hosts sso.homelab.lan     # ожидаемо: 192.168.88.211 sso.homelab.lan
```

## Смена IP уже установленной ноды (`.103`/`.105` → `.11`/`.12`)

Инсталлятор Debian получает адрес по DHCP, поэтому только что поставленные ноды
могли оказаться в динамическом пуле (`.103`/`.105`). Переводим их на резервации
`.11`/`.12` по одной ноде, чтобы не потерять доступ сразу к обеим.

1. На ноде узнать имя интерфейса и его MAC:

   ```bash
   ssh 192.168.88.103
   ip -br link
   cat /sys/class/net/<iface>/address
   ```

2. Вписать MAC в `SETTINGS` (`nuc1` → `n1mac`, `nuc2` → `n2mac`) и импортировать
   `dhcp-reservations.rsc` на MikroTik. Старый lease ноды удалится, появится резервация
   `.11`/`.12`.

3. На ноде сбросить аренду — или просто перезагрузить (для свежей ноды проще):

   ```bash
   sudo dhclient -r <iface>
   sudo dhclient -v <iface>
   # альтернатива: sudo reboot
   ```

4. Проверить новый адрес и связность:

   ```bash
   ip -4 addr show <iface>
   ping -c 2 192.168.88.1
   ```

5. Зайти по новому адресу. Старый ключ хоста на рабочей машине надо забыть,
   иначе `ssh` выдаст `REMOTE HOST IDENTIFICATION HAS CHANGED`:

   ```bash
   ssh-keygen -R 192.168.88.103
   ssh 192.168.88.11
   ```

6. Прописать все ноды в `/etc/hosts` (на каждой ноде и на рабочей машине):

   ```text
   192.168.88.11  nuc1 nuc1.homelab.local
   192.168.88.12  nuc2 nuc2.homelab.local
   192.168.88.13  nuc3 nuc3.homelab.local
   ```

> Если нода настроена со **статическим** адресом, а не по DHCP, резервация ей не нужна:
> меняйте `address` в `/etc/network/interfaces` и выполняйте
> `sudo systemctl restart networking`. В этой лаборатории принят DHCP + резервации,
> поэтому основной путь — шаги выше.

## Особые случаи

- **`Script Error: expected end of command (line N column M)`** — почти всегда это
  `#`-комментарий в конце строки: RouterOS допускает `#` только как первый символ
  строки, поэтому inline-комментарий после команды обрывает `/import`. Правьте
  скрипт так, чтобы пояснение стояло строкой выше. Колонка `M` в ошибке указывает
  ровно на `#` — по ней удобно найти виновника.
- **`Script Error: expected end of command` на строке `... /lease add ...`** — в RouterOS 7
  у `/ip/dhcp-server/lease` нет параметра `add-arp` (он был в ROS 6), поэтому аргумент
  после `comment=...` не принимается. Скрипт его не использует; ARP-записи создаются
  динамически. Если копируете конфиг из ROS 6 — уберите `add-arp=yes`.
- **`missing argument instance` в `bgp.rsc`** — в RouterOS 7 у `/routing/bgp/connection`
  параметр `instance` обязателен. Скрипт подставляет его из `SETTINGS` (`bgpInstance`,
  по умолчанию `default`); свою BGP-сессию добавляйте так же:
  `/routing/bgp/connection add name=... instance=default remote.address=... remote.as=... local.role=ebgp`.
- **DHCP-pool начинается с `.2`** (типично для дефолтной прошивки): после импорта `ranges`
  будет перезаписан на `192.168.88.100-192.168.88.199`, что автоматически исключит VIP и LB-зону.
  Если нужен широкий пул — задайте несколько диапазонов через запятую, например:
  `ranges=192.168.88.100-192.168.88.199,192.168.88.241-192.168.88.254`.
- **Пировый ASN не поднимается** — проверьте, что на нодах реально включён BGP Control Plane
  и `CiliumBGPClusterConfig` указывает на `192.168.88.1` как peer.
- **VIP `.2` не пингуется до старта kube-vip** — это нормально; kube-vip поднимет адрес
  (ARP) после инициализации control-plane. Установка и проверка —
  [`../k8s/kube-vip/README.md`](../k8s/kube-vip/README.md).

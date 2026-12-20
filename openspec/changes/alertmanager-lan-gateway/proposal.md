# Proposal

## Why

Интерфейс Alertmanager (`monitoring-kube-prometheus-alertmanager.monitoring:9093`)
сейчас доступен только изнутри кластера — оператору для разбора инцидентов
приходится каждый раз поднимать `kubectl port-forward`. Grafana уже опубликована
в LAN по `https://grafana.homelab.lan` (Cilium Gateway + `homelab-ca`), а
Alertmanager — часть того же контура наблюдаемости и нуждается в таком же
LAN-входе: посмотреть активные алерты, молчания (silences) и статус доставки.

Чтобы не плодить LB-IP в пуле `.200–240`, все LAN-входы мониторинга вешаются на
один уже выделенный адрес — `192.168.88.212` (сейчас там Grafana): один Cilium
Gateway с SNI/Host-маршрутизацией по `grafana.homelab.lan` и
`alertmanager.homelab.lan`.

## What Changes

- Единый Cilium Gateway `monitoring-gateway` в namespace `monitoring` на LB-IP
  `192.168.88.212` (метка `bgp: advertise`; BGP-анонс в MikroTik уже работает —
  `mikrotik/bgp.rsc` не меняется): listener'ы HTTP/80 и два HTTPS/443
  (по hostname, разные TLS-сертификаты `grafana-tls` и `alertmanager-tls`).
- HTTPRoute'ы: `https://grafana.homelab.lan` → `grafana:80`,
  `https://alertmanager.homelab.lan` →
  `monitoring-kube-prometheus-alertmanager:9093`, редирект HTTP :80 → HTTPS 301
  для обоих hostname. Прежние `grafana-gateway.yaml` и `alertmanager-gateway.yaml`
  заменяются одним `monitoring-gateway.yaml`; LB-IP `192.168.88.213` не
  используется и остаётся свободным в пуле.
- TLS терминирует Gateway сертификатами от лабораторного CA `homelab-ca`
  (Secret'ы `grafana-tls`, `alertmanager-tls`; ключи вне git).
- MikroTik: A-запись `alertmanager.homelab.lan → 192.168.88.212` в LAN DNS
  (`mikrotik/dns-static-alertmanager.rsc`); A-запись `grafana.homelab.lan → .212`
  не меняется; в WAN не публикуется.
- Документация: `k8s/monitoring/README.md`, `docs/plan.md` (IP-план),
  `docs/versions.md` (запись проверки).

## Capabilities

### New Capabilities

<!-- нет: меняется существующая спека observability/centralized-telemetry -->

### Modified Capabilities

- `observability/centralized-telemetry`: добавляется требование LAN-доступа к
  интерфейсу Alertmanager по `https://alertmanager.homelab.lan` и требование
  единого LB-IP/единого Gateway для LAN-входов мониторинга (`grafana` и
  `alertmanager` на `192.168.88.212`); сценарий неизменности доставки алертов.

## Impact

- затрагиваемые пути репозитория: `k8s/monitoring/monitoring-gateway.yaml`
  (новый единый манифест вместо `grafana-gateway.yaml` и
  `alertmanager-gateway.yaml`), `k8s/monitoring/tls/issue-cert.sh` (выпуск
  сертификата для произвольного DNS-имени), `mikrotik/dns-static-alertmanager.rsc`
  (новый скрипт), `k8s/monitoring/README.md`, `docs/plan.md`,
  `docs/versions.md`.
- внешние эффекты: LB-IP `192.168.88.212` обслуживает оба hostname (новых
  адресов из пула `.200–240` не занимается, `.213` свободен); A-запись LAN DNS
  на MikroTik (оператор импортирует `.rsc`); новых портов в WAN не открывается,
  новых образов и чартов нет (закрытый контур не затрагивается).
- доступ: UI Alertmanager не имеет собственной аутентификации, поэтому вход
  только из LAN (как Grafana); WAN-доступ не добавляется. Переключение Gateway
  на общий манифест — короткое окно (секунды) недоступности Grafana/Alertmanager
  в LAN, LAN-доступ к IdP (`sso.homelab.lan`, `.211`) и публичный вход (`.220`)
  не затрагиваются.

## Вне области

- Перенос на `.212` LAN-входа IdP (`sso.homelab.lan`, `.211`) и публичного
  `public-gateway` (`.220`) — отдельные изменения (у IdP свой TLS-сертификат и
  cross-namespace маршрут, у публичного входа — Let's Encrypt и dst-nat WAN).
- Перенос registry (`192.168.88.210:5000`, не HTTP) на `.212`.
- Аутентификация/авторизация Alertmanager UI (SSO-прокси перед ним).
- Изменение конфигурации Alertmanager (receiver'ы, правила, шаблоны Telegram).
- Изменения `mikrotik/bgp.rsc`, DHCP-резерваций, `keycloak-gateway`.

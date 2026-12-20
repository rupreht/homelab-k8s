# Proposal

## Why

Интерфейс Alertmanager (`monitoring-kube-prometheus-alertmanager.monitoring:9093`)
сейчас доступен только изнутри кластера — оператору для разбора инцидентов
приходится каждый раз поднимать `kubectl port-forward`. Grafana уже опубликована
в LAN по `https://grafana.homelab.lan` (Cilium Gateway + `homelab-ca`), а
Alertmanager — часть того же контура наблюдаемости и нуждается в таком же
LAN-входе: посмотреть активные алерты, молчания (silences) и статус доставки.

## What Changes

- Новый Cilium Gateway `alertmanager-gateway` в namespace `monitoring` с
  выделенным LB-IP `192.168.88.213` из пула `.200–240`, метка `bgp: advertise`
  (BGP-анонс в MikroTik уже работает — `mikrotik/bgp.rsc` не меняется).
- HTTPRoute: `https://alertmanager.homelab.lan` → существующий Service
  `monitoring-kube-prometheus-alertmanager:9093`; редирект HTTP :80 → HTTPS 301.
- TLS терминирует Gateway сертификатом `alertmanager.homelab.lan` от
  лабораторного CA `homelab-ca` (Secret `alertmanager-tls`, ключи вне git).
- MikroTik: A-запись `alertmanager.homelab.lan → 192.168.88.213` в LAN DNS
  (`mikrotik/dns-static-alertmanager.rsc`); в WAN не публикуется (dst-nat не
  настраивается).
- Документация: `k8s/monitoring/README.md`, `docs/plan.md` (IP-план),
  `docs/versions.md` (запись проверки).

## Capabilities

### New Capabilities

<!-- нет: меняется существующая спека observability/centralized-telemetry -->

### Modified Capabilities

- `observability/centralized-telemetry`: добавляется требование LAN-доступа к
  интерфейсу Alertmanager по `https://alertmanager.homelab.lan` (аналогично
  требованию к Grafana) и сценарий неизменности существующих LAN-входов
  (Grafana) и доставки алертов.

## Impact

- затрагиваемые пути репозитория: `k8s/monitoring/alertmanager-gateway.yaml`
  (новый манифест), `k8s/monitoring/tls/issue-cert.sh` (выпуск сертификата для
  произвольного DNS-имени), `mikrotik/dns-static-alertmanager.rsc` (новый
  скрипт), `k8s/monitoring/README.md`, `docs/plan.md`, `docs/versions.md`.
- внешние эффекты: LB-IP `192.168.88.213` закрепляется за Gateway (пул
  `.200–240`, исключён из DHCP); A-запись LAN DNS на MikroTik (оператор
  импортирует `.rsc`); новых портов в WAN не открывается, новых образов и
  чартов нет (закрытый контур не затрагивается).
- доступ: UI Alertmanager не имеет собственной аутентификации, поэтому вход
  только из LAN (как Grafana); WAN-доступ не добавляется.

## Вне области

- Аутентификация/авторизация Alertmanager UI (SSO-прокси перед ним) — отдельный
  change, если понадобится.
- Публикация через `public-gateway` / WAN (`sso.homelab.rupreht.ru`-подобный
  вход) — не делается.
- Изменение конфигурации Alertmanager (receiver'ы, правила, шаблоны Telegram),
  перенос сервиса на другой DNS-суффикс или переименование Service.
- Изменения `grafana-gateway`, `mikrotik/bgp.rsc`, DHCP-резерваций.

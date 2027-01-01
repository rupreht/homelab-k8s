# Spec Delta

## ADDED Requirements

### Requirement: LAN-доступ к интерфейсу Alertmanager

Интерфейс Alertmanager SHALL быть доступен из LAN по адресу
`https://alertmanager.homelab.lan` на LB-IP `192.168.88.212` (общий с Grafana) с
сертификатом `homelab-ca`; HTTP :80 SHALL редиректить на HTTPS (301); в WAN
Alertmanager SHALL не публиковаться (dst-nat на MikroTik для `.212`
не настраивается).

#### Scenario: UI и API Alertmanager отвечают из LAN

- **WHEN** из LAN выполняют
  `curl -sk -o /dev/null -w '%{http_code}' --resolve alertmanager.homelab.lan:443:192.168.88.212 https://alertmanager.homelab.lan/`
  и `curl -sk -o /dev/null -w '%{http_code}' --resolve alertmanager.homelab.lan:443:192.168.88.212 https://alertmanager.homelab.lan/api/v2/status`
- **THEN** обе команды печатают `200`, а `getent hosts alertmanager.homelab.lan`
  на ноде указывает на `192.168.88.212`

#### Scenario: Сертификат выдан лабораторным CA

- **WHEN** выполняют
  `echo | openssl s_client -connect 192.168.88.212:443 -servername alertmanager.homelab.lan 2>/dev/null | openssl x509 -noout -subject -issuer`
- **THEN** `subject` содержит `CN=alertmanager.homelab.lan`, а `issuer` — `CN=homelab-ca`

#### Scenario: HTTP перенаправляется на HTTPS

- **WHEN** выполняют
  `curl -s -o /dev/null -w '%{http_code} %{redirect_url}' --resolve alertmanager.homelab.lan:80:192.168.88.212 http://alertmanager.homelab.lan/`
- **THEN** ответ начинается с `301`, а `redirect_url` — `https://alertmanager.homelab.lan:443/`

#### Scenario: Alertmanager недоступен из WAN и по чужому Host

- **WHEN** запрашивают Gateway с чужим Host
  (`curl -sk -o /dev/null -w '%{http_code}' --resolve alertmanager.homelab.lan:443:192.168.88.212 https://alertmanager.homelab.lan/ -H 'Host: чужой.example'`)
  и проверяют доступ из WAN (на MikroTik нет dst-nat на `.212`)
- **THEN** запрос с чужим Host возвращает `400` (не `200`), а соединение из WAN
  к `.212:443` не устанавливается (timeout)

### Requirement: Единый LB-IP для LAN-входов мониторинга

LAN-входы Grafana и Alertmanager SHALL обслуживаться одним Cilium Gateway
(`monitoring-gateway`) на одном LB-IP `192.168.88.212` с маршрутизацией по
hostname/SNI и раздельными TLS-сертификатами; отдельные LB-IP для них SHALL не
выделяться.

#### Scenario: Оба hostname отвечают на одном адресе

- **WHEN** выполняют
  `kubectl -n monitoring get gateway monitoring-gateway -o jsonpath='{.status.addresses[0].value}'`
  и запрашивают оба hostname через `--resolve <host>:443:192.168.88.212`
  (`grafana.homelab.lan/login`, `alertmanager.homelab.lan/`)
- **THEN** Gateway имеет адрес `192.168.88.212`, оба запроса возвращают `200`, а
  `kubectl -n monitoring get httproute` показывает `Accepted=True`
  `ResolvedRefs=True` у `grafana`, `alertmanager` и обоих редиректов

#### Scenario: Отдельный LB-IP для Alertmanager не выделен

- **WHEN** выполняют
  `kubectl get gateway -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,ADDR:.status.addresses[0].value'`
  и
  `kubectl get svc -A -o json | jq -r '.items[]|select(.status.loadBalancer.ingress[0].ip=="192.168.88.213")|"\(.metadata.namespace)/\(.metadata.name)"'`
- **THEN** Gateway `monitoring`/`monitoring-gateway` имеет адрес `192.168.88.212` и
  обслуживает оба hostname, а `.213` занят только `argocd`/`argocd-gateway` (по
  `docs/plan.md`); отдельного LB-IP/Gateway для Alertmanager нет, HTTPRoute
  `monitoring/alertmanager` и `monitoring/alertmanager-http-redirect` привязаны
  только к `monitoring-gateway`.

### Requirement: Доставка алертов не меняется

Публикация интерфейса Alertmanager SHALL не менять конфигурацию Alertmanager и
доставку алертов.

#### Scenario: Алёрты продолжают доходить до Alertmanager

- **WHEN** применяют тестовое правило `ObservabilitySmokeTestAlert` из README и
  через ~60–90 с запрашивают
  `curl -s --resolve alertmanager.homelab.lan:443:192.168.88.212 https://alertmanager.homelab.lan/api/v2/alerts`
- **THEN** в ответе есть алерт с `alertname=ObservabilitySmokeTestAlert`, а
  `alertmanager_notifications_failed_total` отсутствует

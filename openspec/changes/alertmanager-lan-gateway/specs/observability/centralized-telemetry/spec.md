# Spec Delta

## ADDED Requirements

### Requirement: LAN-доступ к интерфейсу Alertmanager

Интерфейс Alertmanager SHALL быть доступен из LAN по адресу
`https://alertmanager.homelab.lan` на LB-IP `192.168.88.213` с сертификатом
`homelab-ca`; HTTP :80 SHALL редиректить на HTTPS (301); в WAN Alertmanager SHALL
не публиковаться (dst-nat на MikroTik для `.213` не настраивается).

#### Scenario: UI и API Alertmanager отвечают из LAN

- **WHEN** из LAN выполняют
  `curl -sk -o /dev/null -w '%{http_code}' --resolve alertmanager.homelab.lan:443:192.168.88.213 https://alertmanager.homelab.lan/`
  и `curl -sk -o /dev/null -w '%{http_code}' --resolve alertmanager.homelab.lan:443:192.168.88.213 https://alertmanager.homelab.lan/api/v2/status`
- **THEN** обе команды печатают `200`, а `getent hosts alertmanager.homelab.lan`
  на ноде указывает на `192.168.88.213`

#### Scenario: Сертификат выдан лабораторным CA

- **WHEN** выполняют
  `echo | openssl s_client -connect 192.168.88.213:443 -servername alertmanager.homelab.lan 2>/dev/null | openssl x509 -noout -subject -issuer`
- **THEN** `subject` содержит `CN=alertmanager.homelab.lan`, а `issuer` — `CN=homelab-ca`

#### Scenario: HTTP перенаправляется на HTTPS

- **WHEN** выполняют
  `curl -s -o /dev/null -w '%{http_code} %{redirect_url}' --resolve alertmanager.homelab.lan:80:192.168.88.213 http://alertmanager.homelab.lan/`
- **THEN** ответ начинается с `301`, а `redirect_url` — `https://alertmanager.homelab.lan:443/`
  (так же, как у `grafana-gateway`)

#### Scenario: Alertmanager недоступен из WAN

- **WHEN** из WAN проверяют доступ к `192.168.88.213` (нет dst-nat на MikroTik,
  порт `443` проброшен только на `.220`) и к самому Gateway по чужому Host
- **THEN** соединение к `.213` из WAN не устанавливается (timeout), а запрос с
  чужим Host
  (`curl -sk -o /dev/null -w '%{http_code}' --resolve alertmanager.homelab.lan:443:192.168.88.213 https://alertmanager.homelab.lan/ -H 'Host: чужой.example'`)
  возвращает `400` (не `200`), до backend'а не доходит

### Requirement: LAN-доступ Grafana и доставка алертов не меняются

Публикация интерфейса Alertmanager SHALL не менять существующий LAN-вход
Grafana (`https://grafana.homelab.lan`, LB-IP `192.168.88.212`) и доставку
алертов в Telegram (receiver `alerts` через релей `tg-relay`).

#### Scenario: Grafana по-прежнему доступна из LAN

- **WHEN** из LAN выполняют
  `curl -sk -o /dev/null -w '%{http_code}' --resolve grafana.homelab.lan:443:192.168.88.212 https://grafana.homelab.lan/login`
- **THEN** возвращается `200`, сертификат по-прежнему от `homelab-ca`

#### Scenario: Алёрты продолжают доходить до Alertmanager

- **WHEN** применяют тестовое правило `ObservabilitySmokeTestAlert` из README и
  через ~60–90 с запрашивают
  `curl -s https://alertmanager.homelab.lan/api/v2/alerts` (через
  `--resolve alertmanager.homelab.lan:443:192.168.88.213` или port-forward)
- **THEN** в ответе есть алерт с `alertname=ObservabilitySmokeTestAlert`, а
  счётчик `alertmanager_notifications_total{integration="telegram"}` не падает

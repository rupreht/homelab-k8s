# Spec Delta

## MODIFIED Requirements

### Requirement: LAN-вход в Argo CD по HTTPS на LB-IP 192.168.88.213

Argo CD UI/API SHALL быть опубликован только из LAN по адресу
`https://argocd.homelab.lan` на LB-IP `192.168.88.213` (пул `.200–240`) с
TLS-сертификатом от лабораторного CA `homelab-ca`; HTTP `:80` MUST
перенаправляться на HTTPS (301), а WAN-публикации (dst-nat) MUST NOT быть.

#### Scenario: Gateway получил адрес и отвечает по HTTPS

- **WHEN** из LAN выполняют
  `kubectl -n argocd get gateway argocd-gateway -o jsonpath='{.status.addresses[0].value}'`
  и
  `curl -s -o /dev/null -w '%{http_code}\n' --resolve argocd.homelab.lan:443:192.168.88.213 https://argocd.homelab.lan/`
- **THEN** Gateway отдаёт `192.168.88.213`, а `curl` возвращает код `200` или
  `302` (редирект на `/applications`)

#### Scenario: HTTP редиректит на HTTPS, сертификат от homelab-ca

- **WHEN** выполняют
  `curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' --resolve argocd.homelab.lan:80:192.168.88.213 http://argocd.homelab.lan/`
  и `echo | openssl s_client -connect 192.168.88.213:443 -servername argocd.homelab.lan 2>/dev/null | openssl x509 -noout -subject -issuer`
- **THEN** HTTP отвечает `301` с `Location` на `https://argocd.homelab.lan/...`,
  а у сертификата `subject` содержит `CN=argocd.homelab.lan`, `issuer` —
  `CN=homelab-ca`

#### Scenario: Адрес Argo CD не опубликован в WAN

- **WHEN** проверяют `mikrotik/close-public-ingress.rsc` и вывод
  `/ip/firewall/nat/print where dst-port=443` на MikroTik
- **THEN** правил dst-nat на порт 443 нет (в том числе на `192.168.88.220` и
  `192.168.88.213`); закрытие WAN-входа — в `mikrotik/close-public-ingress.rsc`,
  а в LAN DNS есть A-запись `argocd.homelab.lan → 192.168.88.213`
  (проверка: `getent hosts argocd.homelab.lan`)

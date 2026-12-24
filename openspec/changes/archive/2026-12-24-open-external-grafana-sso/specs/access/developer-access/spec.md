# Spec Delta

## REMOVED Requirements

### Requirement: IdP доступен по https://sso.homelab.lan из LAN и с нод

**Reason**: канонический адрес IdP сменён на публичный `https://sso.homelab.rupreht.ru` (change `open-external-grafana-sso`); LAN-имя `sso.homelab.lan` остаётся алиасом.

**Migration**: заменено требованием «IdP доступен по https://sso.homelab.rupreht.ru из LAN, с нод и из интернета» (ниже).

### Requirement: Keycloak закрепляет hostname https://sso.homelab.lan

**Reason**: issuer OIDC должен быть доступен внешнему браузеру разработчика; hostname закреплён на `https://sso.homelab.rupreht.ru`.

**Migration**: заменено требованием «Keycloak закрепляет hostname https://sso.homelab.rupreht.ru» (ниже).

## MODIFIED Requirements

### Requirement: Приём токенов только от настроенного issuer

API-сервер SHALL принимать токены только от issuer
`https://sso.homelab.rupreht.ru/realms/homelab` с audience `kubernetes`;
TLS до issuer проверяется по корневому сертификату Let's Encrypt ISRG Root X1
(`k8s/keycloak/tls/letsencrypt-root-x1.crt`), встроенному в structured
authentication; токены с чужим issuer/audience, просроченные или подписанные
неизвестным ключом отклоняются.

#### Scenario: Токен с чужим audience

- **WHEN** к API обращаются с токеном, у которого audience не `kubernetes`
- **THEN** запрос отклоняется с `Unauthorized`, и `kubectl` не получает доступа к кластеру

#### Scenario: Просроченный токен

- **WHEN** срок действия токена истёк
- **THEN** API отвечает `Unauthorized`, и `kubectl` инициирует повторный вход через браузер

#### Scenario: Issuer и CA в конфигурации API-сервера

- **WHEN** выполняют
  `kubectl -n kube-system get pod kube-apiserver-nuc1 -o jsonpath='{.spec.containers[0].command}'`
  и на ноде `rg -n 'url:|BEGIN CERTIFICATE' /etc/kubernetes/oidc/authentication-config.yaml | head -3`
- **THEN** аргументы содержат `--authentication-config`, а конфиг — `url: https://sso.homelab.rupreht.ru/realms/homelab` и PEM ISRG Root X1; `kubectl auth can-i create pods -n dev-alice --as=oidc:alice` работает по группе из токена нового issuer

### Requirement: Один шаблон kubeconfig для разработчиков

Разработчик SHALL получать один копируемый шаблон kubeconfig (без персональных данных), который использует exec-плагин `kubelogin`, CA кластера и issuer `https://sso.homelab.rupreht.ru/realms/homelab`; сервер API остаётся приватным `https://192.168.88.2:6443` (kubectl из WAN недоступен).

#### Scenario: Шаблон работает без правок

- **WHEN** разработчик копирует шаблон kubeconfig из репозитория и выполняет `kubectl get pods -n dev-alice`
- **THEN** команда запускает вход через `kubelogin`, открывается форма IdP по публичному адресу (в LAN резолвится в `192.168.88.214`), и команда выполняется — без ручной правки путей и сертификатов

#### Scenario: Issuer в шаблоне публичный

- **WHEN** выполняют `rg -n 'oidc-issuer-url' k8s/access/kubeconfig-dev.template.yaml`
- **THEN** вывод содержит `--oidc-issuer-url=https://sso.homelab.rupreht.ru/realms/homelab` и не содержит `sso.homelab.lan`

### Requirement: Консоль администратора IdP недоступна с публичного адреса

Публичный адрес IdP `https://sso.homelab.rupreht.ru` SHALL обслуживать консоль
администратора и Admin REST API по пути `/admin` только для источников из
приватных диапазонов (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`,
`127.0.0.0/8`, `fc00::/7`, `fe80::/10`, `::1/128`); запросы к `/admin` и
`/admin/...` с остальных адресов SHALL получать `403`, а OIDC-пути
`/realms/...` SHALL оставаться доступными всем источникам.

#### Scenario: Консоль и Admin REST API закрыты с публичного адреса

- **WHEN** запрос к `https://sso.homelab.rupreht.ru/admin/` или
  `https://sso.homelab.rupreht.ru/admin/realms/homelab/events` выполняют с
  IP-адреса вне приватных диапазонов (например, публичный адрес клиента)
- **THEN** Gateway отвечает `403` (не `200` и не `302`)

#### Scenario: Доступ к консоли и Admin REST API из приватной сети сохранён

- **WHEN** с ноутбука в LAN (`192.168.88.0/24`) выполняют
  `curl -sk -o /dev/null -w '%{http_code}' https://sso.homelab.lan/admin/` и
  `curl -sk -o /dev/null -w '%{http_code}' https://sso.homelab.lan/admin/realms/homelab/events`
- **THEN** первая команда печатает `302` (редирект Keycloak на вход в консоль),
  вторая — `401` (Admin REST API доступен без токена только как `401`), а не
  `403` и не `404`

#### Scenario: OIDC-вход и discovery не затронуты

- **WHEN** выполняют
  `curl -sS -o /dev/null -w '%{http_code}' https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration`
  и `curl -sS -o /dev/null -w '%{http_code}' https://sso.homelab.rupreht.ru/realms/homelab/account/`
- **THEN** обе команды печатают `200`, а браузер разработчика открывает форму
  входа IdP

#### Scenario: Администратор сохраняет внутренний доступ к Admin REST API

- **WHEN** администратор выполняет `kubectl -n keycloak port-forward svc/keycloak-http 18080:80` и затем `curl -sS -H 'Host: sso.homelab.lan' -o /dev/null -w '%{http_code}' http://127.0.0.1:18080/admin/realms/homelab/events`
- **THEN** команда печатает `401` (Admin REST API доступен, требуется токен), а не `403` и не `404`

### Requirement: Плановый перевыпуск сертификата IdP без перенастройки доверия

Публичный сертификат IdP (`*.homelab.rupreht.ru`) SHALL продлеваться
автоматически cert-manager (ClusterIssuer `letsencrypt-prod`, DNS-01
Cloudflare, `renewBefore: 720h`) без ручных действий и без перенастройки
доверия у клиентов (корень ISRG Root X1 в системных/встроенных trust store);
внутренний сертификат пода Keycloak (`keycloak-tls`) SHALL перевыпускаться тем
же `homelab-ca` (ключ CA вне git).

#### Scenario: Автопродление сертификата настроено

- **WHEN** выполняют
  `kubectl -n gateway-system get certificate raspisatr-tls -o jsonpath='{.spec.duration}{" "}{.spec.renewBefore}{" "}{.status.conditions[?(@.type=="Ready")].status}'`
- **THEN** вывод — `2160h0m0s 720h0m0s True`

#### Scenario: Вход после перевыпуска сертификата

- **WHEN** сертификат перевыпущен cert-manager (Secret `raspisatr-tls` обновлён),
  и выполняют
  `curl -fsS -o /dev/null -w '%{http_code}' https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration`
  и `kubectl auth whoami` после входа через `kubelogin`
- **THEN** discovery — `200` без предупреждений о сертификате, а `whoami`
  показывает `oidc:<логин>`

## ADDED Requirements

### Requirement: IdP доступен по https://sso.homelab.rupreht.ru из LAN, с нод и из интернета

IdP SHALL быть доступен по каноническому адресу
`https://sso.homelab.rupreht.ru/realms/homelab` из интернета, из LAN и с нод
кластера через публичный Gateway `.214` с сертификатом Let's Encrypt
(`*.homelab.rupreht.ru`); в LAN имя резолвится в `192.168.88.214` (MikroTik
static DNS); LAN-имя `sso.homelab.lan` (LB-IP `192.168.88.211`, TLS
`homelab-ca`) остаётся доступным алиасом.

#### Scenario: Discovery-документ отвечает из интернета, LAN и с нод

- **WHEN** выполняют
  `curl -fsS -o /dev/null -w '%{http_code}' https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration`
  с внешнего хоста (не LAN), с ноутбука в LAN и с каждой ноды
- **THEN** во всех случаях возвращается `200`, а `jq -r .issuer` discovery —
  `https://sso.homelab.rupreht.ru/realms/homelab`

#### Scenario: Сертификат выдан Let's Encrypt

- **WHEN** выполняют
  `openssl s_client -connect 192.168.88.214:443 -servername sso.homelab.rupreht.ru </dev/null | openssl x509 -noout -issuer -ext subjectAltName`
- **THEN** issuer содержит `Let's Encrypt`, `subjectAltName` — `DNS:*.homelab.rupreht.ru`

#### Scenario: LAN-алиас sso.homelab.lan работает

- **WHEN** с ноутбука в LAN выполняют
  `curl -sk -o /dev/null -w '%{http_code}' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration`
- **THEN** ответ — `200` (редиректы Keycloak ведут на канонический публичный адрес)

### Requirement: Keycloak закрепляет hostname https://sso.homelab.rupreht.ru

Keycloak SHALL запускаться с фиксированным
`--hostname=https://sso.homelab.rupreht.ru` (и MUST NOT использовать
`--hostname-strict=false`); issuer OIDC SHALL быть
`https://sso.homelab.rupreht.ru/realms/homelab` и MUST NOT зависеть от
заголовков Host/Forwarded; Argo CD и Grafana используют этот же issuer.

#### Scenario: Аргументы Deployment фиксируют hostname

- **WHEN** выполняют
  `kubectl -n keycloak get deploy keycloak -o jsonpath='{.spec.template.spec.containers[0].args}'`
- **THEN** вывод содержит `--hostname=https://sso.homelab.rupreht.ru` и не
  содержит `--hostname-strict=false`

#### Scenario: Discovery отдаёт публичный issuer

- **WHEN** выполняют
  `curl -sS https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration | jq -r .issuer`
- **THEN** возвращается `https://sso.homelab.rupreht.ru/realms/homelab`

#### Scenario: OIDC-редирект Argo CD ведёт на публичный hostname

- **WHEN** выполняют
  `curl -s -o /dev/null -D - --resolve argocd.homelab.lan:443:192.168.88.213 https://argocd.homelab.lan/auth/login | rg -i '^location'`
- **THEN** возвращается `303` с
  `Location: https://sso.homelab.rupreht.ru/realms/homelab/protocol/openid-connect/auth?...client_id=argocd...`

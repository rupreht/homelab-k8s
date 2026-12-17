# network/kube-api-public-ingress Specification

## Purpose

Публикация Kubernetes API-сервера лаборатории (VIP `192.168.88.2:6443`, kube-vip)
в интернет по публичному имени `kube.homelab.rupreht.ru:6443`: отдельное правило
MikroTik, сертификат API-сервера с публичным hostname, сохранение существующей
аутентификации и аудита.

## Requirements

### Requirement: Публикация Kubernetes API из WAN на порту 6443

Kubernetes API SHALL быть доступен из интернета по `https://kube.homelab.rupreht.ru:6443`:
MikroTik SHALL выполнять dst-nat `<WAN-IP>:6443 → 192.168.88.2:6443` и разрешать
forward только с WAN-интерфейса на этот адрес и порт. NAT SHALL указывать на VIP
(не на адрес ноды), чтобы HA kube-vip сохранялся; прочие порты и адреса LAN из
WAN остаются закрыты.

#### Scenario: Внешний клиент достигает API-сервер [US1]

- **WHEN** с внешнего хоста (не LAN) выполняют `curl -sS -o /dev/null -w '%{http_code}' https://kube.homelab.rupreht.ru:6443/livez`
- **THEN** возвращается `200` (`ok`), TLS проверяется без `-k`, соединение не висит до таймаута

#### Scenario: LAN-доступ через VIP не меняется [US1]

- **WHEN** из LAN выполняют `curl -k https://192.168.88.2:6443/livez` и `kubectl get nodes`
- **THEN** `livez` возвращает `ok`, `kubectl` показывает 3 ноды `Ready`; существующий kubeconfig с `server: https://192.168.88.2:6443` работает без правок

#### Scenario: Прочие порты WAN закрыты [US1]

- **WHEN** с внешнего хоста выполняют `curl -m 5 -o /dev/null http://kube.homelab.rupreht.ru/` (порт 80) и `curl -m 5 -o /dev/null https://kube.homelab.rupreht.ru:2379/`
- **THEN** соединение не устанавливается (timeout или refuse); из WAN открыт только TCP/443 на публичный Gateway и TCP/6443 на VIP API-сервера

### Requirement: Сертификат API-сервера с публичным hostname

kube-apiserver на каждой control-plane ноде SHALL предъявлять сертификат с DNS SAN
`kube.homelab.rupreht.ru` (certSANs закреплён в `kube-system/kubeadm-config`), при
сохранении прежних SAN (`192.168.88.2`, `192.168.88.11–13`, `10.96.0.1`,
`kubernetes*`); перевыпуск SHALL выполняться по одной ноде, без потери кворума etcd.

#### Scenario: SAN содержит публичный hostname [US2]

- **WHEN** выполняют `echo | openssl s_client -connect kube.homelab.rupreht.ru:6443 -servername kube.homelab.rupreht.ru 2>/dev/null | openssl x509 -noout -ext subjectAltName`
- **THEN** вывод содержит `DNS:kube.homelab.rupreht.ru` и `IP Address:192.168.88.2`

#### Scenario: Все три ноды отдают сертификат с новым SAN [US2]

- **WHEN** для каждого адреса `192.168.88.11`, `.12`, `.13` выполняют `echo | openssl s_client -connect <ip>:6443 2>/dev/null | openssl x509 -noout -ext subjectAltName`
- **THEN** в выводе каждой ноды есть `DNS:kube.homelab.rupreht.ru`

#### Scenario: certSAN закреплён в kubeadm-config [US2]

- **WHEN** выполняют `kubectl -n kube-system get cm kubeadm-config -o jsonpath='{.data.ClusterConfiguration}' | grep -c 'kube.homelab.rupreht.ru'`
- **THEN** результат ≥ `1`

#### Scenario: kubectl по публичному hostname проходит проверку TLS [US2]

- **WHEN** выполняют `kubectl --kubeconfig <внешний kubeconfig> get --raw=/version`
- **THEN** возвращается JSON версии API-сервера; ошибки проверки сертификата нет (без `tls-server-name` и `insecure-skip-tls-verify`)

### Requirement: Аутентификация и аудит при публичном доступе к API

Публичный доступ SHALL требовать аутентификации: анонимные запросы к `/api`
отклоняются с `403`, способы входа остаются прежними (клиентские сертификаты CA,
OIDC-токены Keycloak); аудит уровня Metadata SHALL фиксировать запросы в
`/var/log/kubernetes/audit/audit.log`, тела запросов и Secret'ы в лог не попадают.

#### Scenario: Анонимный запрос к API отклоняется [US3]

- **WHEN** выполняют `curl -s -o /dev/null -w '%{http_code}' https://kube.homelab.rupreht.ru:6443/api`
- **THEN** возвращается `403`

#### Scenario: Аутентифицированный клиент работает через публичный hostname [US3]

- **WHEN** выполняют `kubectl --kubeconfig <внешний kubeconfig> get nodes`
- **THEN** вывод содержит 3 строки, все ноды в состоянии `Ready`

#### Scenario: Запрос попадает в аудит [US3]

- **WHEN** после `kubectl --kubeconfig <внешний kubeconfig> get nodes` на лидере VIP выполняют `sudo tail -n 50 /var/log/kubernetes/audit/audit.log | grep -c '"verb":"list"'`
- **THEN** результат ≥ `1`; запись уровня Metadata (`grep -c requestObject` в файле → `0`)

### Requirement: DNS и внешний kubeconfig

A-запись `kube.homelab.rupreht.ru` SHALL указывать на WAN-IP MikroTik
`92.54.127.201` (placeholder `<WAN-IP>`) в режиме DNS only; внешний kubeconfig
SHALL использовать `server: https://kube.homelab.rupreht.ru:6443`, CA кластера и
аутентификацию без `insecure-skip-tls-verify`.

#### Scenario: Имя резолвится в WAN-IP [US4]

- **WHEN** выполняют `dig +short kube.homelab.rupreht.ru`
- **THEN** возвращается один адрес `92.54.127.201`

#### Scenario: Внешний kubeconfig описан в runbook [US4]

- **WHEN** выполняют `grep -c 'https://kube.homelab.rupreht.ru:6443' k8s/kube-api-public-ingress/README.md`
- **THEN** результат ≥ `1`, а `grep -c 'insecure-skip-tls-verify' k8s/kube-api-public-ingress/README.md` → `0`

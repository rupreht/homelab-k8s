# cluster/k8s-version Specification

## Purpose

Фактическая версия Kubernetes на нодах кластера соответствует закреплённому
патч-пину, а патч-апгрейд выполняется безопасно (по одной control-plane, без
потери кворума etcd и VIP) и проверяемо (пакеты, API, OIDC/аудит, Cilium,
TopoLVM).

## Requirements

### Requirement: Ноды кластера работают на закреплённой патч-версии Kubernetes
Все ноды кластера SHALL работать на закреплённой патч-версии Kubernetes
(v1.36.8) с пакетами `kubeadm`/`kubelet`/`kubectl` версии `1.36.8-1.1`,
удерживаемыми `apt-mark hold`; версия в `kubeadm-config` SHALL совпадать с
фактической версией нод.

#### Scenario: Все ноды сообщают целевую версию
- **WHEN** оператор выполняет `kubectl get nodes -o wide`
- **THEN** вывод содержит три ноды `nuc1`, `nuc2`, `nuc3` в статусе `Ready` с
  `VERSION` = `v1.36.8`

#### Scenario: Пакеты установлены из пина и удерживаются
- **WHEN** оператор выполняет на каждой ноде
  `dpkg-query -W -f='${Package} ${Version}\n' kubeadm kubelet kubectl` и
  `apt-mark showhold`
- **THEN** все три пакета имеют версию `1.36.8-1.1`, а `apt-mark showhold`
  содержит `kubeadm`, `kubelet`, `kubectl`, `cri-tools`, `containerd.io`,
  `kubernetes-cni`

### Requirement: Апгрейд не теряет кворум etcd и VIP API-сервера
Патч-апгрейд SHALL выполняться по одной control-plane ноде за раз
(`kubeadm upgrade apply` один раз, затем `kubeadm upgrade node` на остальных),
сохраняя кворум etcd ≥ 2 из 3 и доступность API через VIP `192.168.88.2:6443`.

#### Scenario: Кворум etcd сохранён после апгрейда
- **WHEN** оператор выполняет
  `kubectl -n kube-system exec etcd-nuc1 -- etcdctl member list -w table`
  (с ключами etcd)
- **THEN** все три участника `nuc1`, `nuc2`, `nuc3` в статусе `started`

#### Scenario: API доступен через VIP после апгрейда
- **WHEN** оператор выполняет `curl -k https://192.168.88.2:6443/livez` и
  `kubectl get --raw='/readyz?verbose' | tail -3`
- **THEN** `livez` возвращает `ok`, а `readyz` — `readyz check passed`;
  `kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}'`
  возвращает имя одной из нод

### Requirement: После апгрейда сохранены OIDC-аутентификация, аудит и certSAN
`kubeadm upgrade` SHALL сохранять параметры API-сервера из `kubeadm-config`
(`authentication-config`, аудит, `certSANs`), а сертификат API-сервера SHALL
оставаться валидным для `kube.homelab.rupreht.ru`.

#### Scenario: Параметры API-сервера сохранены
- **WHEN** оператор выполняет
  `kubectl -n kube-system get cm kubeadm-config -o jsonpath='{.data.ClusterConfiguration}'`
- **THEN** вывод содержит `authentication-config:
  /etc/kubernetes/oidc/authentication-config.yaml`, `audit-log-path:
  /var/log/kubernetes/audit/audit.log`, `audit-policy-file:
  /etc/kubernetes/audit/policy.yaml`, `certSANs` с `kube.homelab.rupreht.ru`

#### Scenario: OIDC discovery и аудит работают после апгрейда
- **WHEN** оператор выполняет
  `curl -sk -o /dev/null -w '%{http_code}' --resolve sso.homelab.lan:443:192.168.88.211 https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration`
  и проверяет `sudo tail -1 /var/log/kubernetes/audit/audit.log` на ноде
- **THEN** discovery возвращает `200`, а в аудит-логе появляются новые записи
  после апгрейда; `openssl s_client -connect 192.168.88.2:6443 -servername
  kube.homelab.rupreht.ru` показывает SAN `DNS:kube.homelab.rupreht.ru`

### Requirement: Сетевой слой и хранилище здоровы после апгрейда
После патч-апгрейда SHALL сохраняться здоровье Cilium (агенты и BGP-пиры),
доступность LB-IP и статус `Bound` у PVC на TopoLVM.

#### Scenario: Cilium и BGP здоровы на всех нодах
- **WHEN** оператор выполняет для каждого пода
  `kubectl -n kube-system get pod -l k8s-app=cilium -o name` команды
  `cilium-dbg status` и `cilium-dbg bgp peers` внутри пода
- **THEN** на всех трёх нодах агент здоров, BGP-пир до `192.168.88.1` в
  состоянии `established` (на MikroTik — 3× `ESTABLISHED`)

#### Scenario: PVC и LB-IP доступны
- **WHEN** оператор выполняет `kubectl get pvc -A` и
  `curl -sS -o /dev/null -w '%{http_code}' http://192.168.88.200/`
- **THEN** все PVC в статусе `Bound`, а LB-IP из пула `.200–.240` отвечает
  (HTTP-код не `000`/`502`, для развёрнутого gateway-demo — `200`)

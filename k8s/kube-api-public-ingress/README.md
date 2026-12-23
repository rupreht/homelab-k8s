# kube-api-public-ingress — публикация Kubernetes API (`kube.homelab.rupreht.ru:6443`)

**Статус 23.12.2026: WAN-доступ закрыт.** Правила MikroTik `kube api 6443 -> vip .2`
и `kube api forward 6443` удалены (`mikrotik/close-public-ingress.rsc`); внешний
вход `kube.homelab.rupreht.ru:6443` из интернета недоступен. API-сервер доступен
только из LAN через VIP `192.168.88.2:6443`. Аналогично закрыт WAN-доступ к
публичному Gateway ([`../public-gateway/README.md`](../public-gateway/README.md),
`sso.homelab.rupreht.ru`). DNS-запись Cloudflare остаётся, но порт 6443 на WAN
закрыт. Разделы ниже — исторический runbook публикации/отката.

Историческое назначение: MikroTik принимал TCP/6443 на WAN-IP и dst-nat'ил на
VIP `192.168.88.2:6443` (kube-vip); TLS терминировал kube-apiserver
сертификатом с DNS SAN `kube.homelab.rupreht.ru`.

## Файлы

| Файл | Назначение |
| --- | --- |
| `mikrotik/close-public-ingress.rsc` | MikroTik: идемпотентное удаление правил `kube api 6443 -> vip .2` и `kube api forward 6443` (а также правил public-gateway 443) |
| `k8s/kube-api-public-ingress/README.md` | Этот runbook (историческое описание публикации, проверка, откат) |

Смежные файлы: [`../../mikrotik/close-public-ingress.rsc`](../../mikrotik/close-public-ingress.rsc)
(закрытие WAN-входа 443 и 6443), [`../kube-vip/README.md`](../kube-vip/README.md) (VIP
`192.168.88.2` и HA), [`../access/README.md`](../access/README.md) (OIDC-вход и
аудит), [`../../docs/plan.md`](../../docs/plan.md) (IP-план).

## Схема

```
внешний клиент ──✕ https://kube.homelab.rupreht.ru:6443   [закрыто 23.12.2026]
                     │ DNS A → 92.54.127.201 (Cloudflare, DNS only)
                     ▼
               MikroTik WAN:6443
                     │ dst-nat → 192.168.88.2:6443 — удалён
                     │ forward accept на .2:6443 — удалён
                     │ (mikrotik/close-public-ingress.rsc)
                     ▼
               VIP 192.168.88.2:6443 (kube-vip, держит лидер Lease plndr-cp-lock)
                     ▼
               kube-apiserver (LAN-доступ; OIDC + аудит Metadata)
```

NAT указывает на **VIP**, а не на адрес ноды: failover kube-vip (ARP + Lease)
переносит VIP без правки правил MikroTik. TLS проверяется кластерным CA
(`certificate-authority-data` из `kubeconfig`), а не системным store: CA
лаборатории приватный.

## Предварительные требования

1. Кластер работает, VIP `192.168.88.2:6443` отвечает: `curl -k https://192.168.88.2:6443/livez`
   → `ok`; kube-vip v1.3.2 на всех трёх нодах ([`../kube-vip/README.md`](../kube-vip/README.md)).
2. MikroTik RouterOS 7.25.3, WAN-интерфейс `ether1`, фактический WAN-IP известен
   (`/ip/address/print`; в git не коммитим — в репозитории placeholder).
3. DNS-зона `rupreht.ru` в Cloudflare; A-запись `kube.homelab.rupreht.ru` →
   WAN-IP создаётся в режиме **DNS only** (`proxied=false`): прокси Cloudflare
   (оранжевое облако) не пропускает нестандартный порт 6443 и ломает TCP до
   apiserver.
4. Scoped Cloudflare API token (`Zone → DNS → Edit`, зона `rupreht.ru`) — в
   Secret `cert-manager/cloudflare-api-token` (тот же, что у cert-manager; в git
   не коммитится). Для ручного создания записи — команда в шаге 1 ниже
   (placeholder `<TOKEN>`).
5. Доступ к нодам по ssh с `sudo` и к MikroTik (`ssh rupreht@192.168.88.1`).
6. Существующие способы входа в API не меняются: OIDC-токены Keycloak и
   клиентские сертификаты CA. Для внешнего клиента без OIDC-issuer'а в интернете
   (issuer остаётся LAN-hostname `https://sso.homelab.lan/realms/homelab`)
   используется клиентский сертификат — break-glass из `admin.conf`.

## Установка

Порядок важен: DNS и сертификат apiserver готовятся **до** открытия порта, чтобы
внешний клиент ни в какой момент не попадал на сертификат без нужного SAN.

### 1. DNS-запись `kube.homelab.rupreht.ru` → WAN-IP (Cloudflare, DNS only)

Создаётся через API токеном из Secret `cert-manager/cloudflare-api-token`:

```bash
# zone id зоны rupreht.ru
CF_TOKEN=$(kubectl -n cert-manager get secret cloudflare-api-token \
  -o jsonpath='{.data.api-token}' | base64 -d)
ZONE=$(curl -sS -H "Authorization: Bearer $CF_TOKEN" \
  'https://api.cloudflare.com/client/v4/zones?name=rupreht.ru' \
  | python3 -c 'import sys,json; print(json.load(sys.stdin)["result"][0]["id"])')

# A-запись (идемпотентно: upsert по результату проверки имени)
curl -sS -X POST -H "Authorization: Bearer $CF_TOKEN" \
  -H 'Content-Type: application/json' \
  "https://api.cloudflare.com/client/v4/zones/$ZONE/dns_records" \
  -d '{"type":"A","name":"kube.homelab.rupreht.ru","content":"92.54.127.201","ttl":1,"proxied":false}'
```

> В git реальный WAN-IP не коммитим: в команде выше подставьте фактический адрес
> `ether1` с MikroTik (`/ip/address/print`). Запись уже должна отсутствовать
> (повторный POST вернёт ошибку «record already exists» — это безопасно).

Проверка: `dig +short kube.homelab.rupreht.ru` → `92.54.127.201`.

### 2. `certSANs` в `kube-system/kubeadm-config`

```bash
kubectl -n kube-system get cm kubeadm-config -o jsonpath='{.data.ClusterConfiguration}' \
  > /tmp/kubeadm-cc.yaml
```

В `data.ClusterConfiguration` в секцию `apiServer` добавить:

```yaml
apiServer:
  certSANs:
  - kube.homelab.rupreht.ru
```

> **Формат `extraArgs` в kubeadm v1beta4 — список `name`/`value`, не map.** В
> репозитории этой настройки не было, а живой ConfigMap до этого change хранил
> `extraArgs` в map-формате (`audit-log-maxage: '30'` и т. д.), который kubeadm
> v1.36.7 отклоняет (`cannot unmarshal object into Go struct field
> APIServer.apiServer.ControlPlaneComponent.extraArgs of type []v1beta4.Arg`).
> При правке ConfigMap `extraArgs` приведены к списку:

```yaml
apiServer:
  extraArgs:
  - name: audit-log-maxage
    value: '30'
  # ... остальные 5 аргументов и extraVolumes (oidc-config, audit-policy, audit-logs) без изменений
  certSANs:
  - kube.homelab.rupreht.ru
```

Патч идемпотентен (повторный `patch` → `no change`):

```bash
kubectl -n kube-system patch cm kubeadm-config --type merge \
  -p "$(jq -n --rawfile cc /tmp/kubeadm-cc.yaml '{data:{ClusterConfiguration:$cc}}')"
```

Проверка: `kubectl -n kube-system get cm kubeadm-config -o jsonpath='{.data.ClusterConfiguration}' | grep -c 'kube.homelab.rupreht.ru'` → `1`.

### 3. Перевыпуск сертификата kube-apiserver по одной ноде

`kubeadm certs renew apiserver` **не добавляет** SAN из конфига — он берёт
атрибуты из существующего сертификата («SANs will be based on the existing
file/certificates»). Поэтому сертификат перегенерируется фазой
`kubeadm init phase certs apiserver` с конфигом, в `certSANs` которого кроме
публичного имени стоят имя и IP **этой** ноды (сохраняем прежние SAN каждой
ноды).

Порядок: сначала standby-ноды, лидер VIP — **последним** (лидер определяется
`kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}'`;
на 17.12.2026 лидер — `nuc2`, порядок был `nuc1 → nuc3 → nuc2`). На каждой ноде
после перевыпуска — рестарт kube-apiserver (static pod поднимает kubelet), затем
проверка готовности, **только потом** следующая нода.

```bash
# 0) определить лидера VIP (его — последним) и адрес/имя ноды
LEADER=$(kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}')
# для ноды <node> (<ip>): собрать /tmp/kubeadm-certsans-<node>.yaml из
# ClusterConfiguration (шаг 2) с certSANs:
#   - kube.homelab.rupreht.ru
#   - <node>
#   - <ip>
scp /tmp/kubeadm-certsans-<node>.yaml <ip>:/tmp/kubeadm-certsans-<node>.yaml

# 1) на ноде: бэкап, перегенерация, проверка SAN до рестарта
ssh <ip> '
  sudo cp -a /etc/kubernetes/pki/apiserver.crt /tmp/apiserver.crt.bak
  sudo cp -a /etc/kubernetes/pki/apiserver.key /tmp/apiserver.key.bak
  sudo chmod 600 /tmp/apiserver.key.bak
  sudo rm -f /etc/kubernetes/pki/apiserver.crt /etc/kubernetes/pki/apiserver.key
  sudo kubeadm init phase certs apiserver --config /tmp/kubeadm-certsans-<node>.yaml
  sudo openssl x509 -in /etc/kubernetes/pki/apiserver.crt -noout -ext subjectAltName
'
# ожидаемо в SAN: DNS:kube.homelab.rupreht.ru, DNS:kubernetes*, DNS:<node>,
# IP:10.96.0.1, IP:192.168.88.<ip>, IP:192.168.88.2

# 2) рестарт kube-apiserver на этой ноде
ssh <ip> 'for id in $(sudo crictl ps --name kube-apiserver -q); do sudo crictl stop "$id"; done'

# 3) проверка перед следующей нодой
until [ "$(curl -sk -o /dev/null -w '%{http_code}' https://<ip>:6443/readyz)" = 200 ]; do sleep 5; done
kubectl get nodes                     # ожидаемо 3 ноды Ready
curl -sk https://192.168.88.2:6443/livez   # ожидаемо ok
```

Если SAN в новом сертификате не содержит `kube.homelab.rupreht.ru` — вернуть
бэкап (`sudo cp /tmp/apiserver.crt.bak /etc/kubernetes/pki/apiserver.crt`,
аналогично ключ) и разобраться с конфигом до рестарта.

> Факт 17.12.2026: бэкапы оригинальных `apiserver.{crt,key}` сняты на `nuc1` и
> `nuc2` (`/tmp/apiserver.{crt,key}.bak`); на `nuc3` перегенерация выполнена без
> бэкапа (SAN проверены до рестарта, сертификат подписан тем же CA).

### 4. MikroTik: WAN-доступ закрыт (`6443` не публикуется)

Правила MikroTik `kube api 6443 -> vip .2` и `kube api forward 6443` удалены
23.12.2026 скриптом `mikrotik/close-public-ingress.rsc` (идемпотентное удаление по
comment); create-скрипт `mikrotik/kube-api-public-ingress.rsc` удалён из
репозитория (история git). Повторный импорт закрывающего скрипта безопасен:

```bash
scp mikrotik/close-public-ingress.rsc rupreht@192.168.88.1:close-public-ingress.rsc
ssh rupreht@192.168.88.1 '/import file=close-public-ingress.rsc'
# -> Already absent ... (4 раза), вывод правил пуст
```

## Проверка

```bash
# MikroTik: правила на месте (и только они)
ssh rupreht@192.168.88.1 '/ip firewall nat/print detail where comment~"kube api"; /ip firewall/filter/print where comment~"kube api"'
# -> 1 dst-nat WAN:6443 → 192.168.88.2:6443 и 1 forward accept ether1 → .2:6443

# DNS
dig +short kube.homelab.rupreht.ru            # -> 92.54.127.201

# kubeadm-config
kubectl -n kube-system get cm kubeadm-config -o jsonpath='{.data.ClusterConfiguration}' \
  | grep -c 'kube.homelab.rupreht.ru'         # -> 1

# SAN на каждой ноде (все три отдают сертификат с публичным именем)
for ip in 11 12 13; do
  printf '192.168.88.%s: ' "$ip"
  echo | openssl s_client -connect 192.168.88.$ip:6443 2>/dev/null \
    | openssl x509 -noout -ext subjectAltName | tr '\n' ' ' \
    | grep -o 'DNS:kube.homelab.rupreht.ru'
done
# -> три строки с DNS:kube.homelab.rupreht.ru

# LAN-доступ через VIP не изменился
curl -sk https://192.168.88.2:6443/livez    # -> ok
kubectl get nodes                           # -> 3 ноды Ready (kubeconfig с 192.168.88.2:6443)
curl -sk --resolve sso.homelab.lan:443:192.168.88.211 -o /dev/null -w '%{http_code}\n' \
  https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration   # -> 200

# Внешний клиент (хост с интернетом, НЕ из LAN; здесь — через ssh на внешний VPS)
CA=$(kubectl config view --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > /tmp/homelab-ca.crt)
scp /tmp/homelab-ca.crt <external>:/tmp/homelab-ca.crt
ssh <external> '
  curl -sS --cacert /tmp/homelab-ca.crt https://kube.homelab.rupreht.ru:6443/livez; echo
  curl -sS --cacert /tmp/homelab-ca.crt -o /dev/null -w "livez=%{http_code}\n" https://kube.homelab.rupreht.ru:6443/livez
  curl -sS --cacert /tmp/homelab-ca.crt -o /dev/null -w "anon-api=%{http_code}\n" https://kube.homelab.rupreht.ru:6443/api
  curl -m 5 -o /dev/null http://kube.homelab.rupreht.ru/ ; echo "port80=$?"
  curl -ks -m 5 -o /dev/null https://kube.homelab.rupreht.ru:2379/ ; echo "port2379=$?"
'
# -> livez: ok, livez=200, anon-api=403, port80/port2379: timeout (28)
```

**Факт 17.12.2026** (внешний хост `91.201.52.209`, не LAN):

- `curl -sS --cacert homelab-ca.crt https://kube.homelab.rupreht.ru:6443/livez` → `ok`
  (`200`), TLS против кластерного CA проходит без `-k`;
- анонимный `GET /api` → `403` (`system:anonymous`, `system:unauthenticated`);
- с клиентским сертификатом CA: `GET /api/v1/nodes` → JSON с `nuc1`/`nuc2`/`nuc3`,
  все `Ready=True`;
- `openssl s_client -connect kube.homelab.rupreht.ru:6443 -servername kube.homelab.rupreht.ru`
  → SAN: `DNS:kube.homelab.rupreht.ru, DNS:kubernetes, DNS:kubernetes.default,
  DNS:kubernetes.default.svc, DNS:kubernetes.default.svc.cluster.local, DNS:nuc2,
  IP Address:10.96.0.1, IP Address:192.168.88.12, IP Address:192.168.88.2`
  (через VIP отвечает лидер `nuc2`);
- порт 80 и 2379 с WAN → timeout; `https://kube.homelab.rupreht.ru/` (443) попадает
  в dst-nat публичного Gateway `.220` и обрывается на TLS (listener только
  `sso.homelab.rupreht.ru`) — API по 443 недоступен;
- `https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration`
  → `200` (публичный Gateway не затронут);
- аудит на лидере VIP (`nuc2`, `/var/log/kubernetes/audit/audit.log`): запись с
  `"requestURI":"/api/v1/nodes"`, `verb":"list"`, `user: kubernetes-admin`,
  `"sourceIPs":["91.201.52.209"]` (реальный внешний IP); запись анонимного
  `GET /api` → `403`; `grep -c '"requestObject"'` → `0` (уровень Metadata).

> **Проверка из LAN по публичному имени не работает** (и для
> `sso.homelab.rupreht.ru` тоже): MikroTik dst-nat без hairpin-NAT (ответ ноды
> идёт клиенту LAN напрямую с адреса `.2`, минуя роутер) — это нормальное
> поведение текущей схемы; для проверки из LAN используйте
> `curl --resolve kube.homelab.rupreht.ru:6443:192.168.88.2` (VIP) или внешний
> хост.

### Внешний kubeconfig

`server` — публичный hostname; CA и клиентская пара берутся из
`/etc/kubernetes/admin.conf` на любой control-plane ноде (в git и в README не
коммитим — только placeholder):

```yaml
apiVersion: v1
kind: Config
clusters:
  - name: homelab-public
    cluster:
      server: https://kube.homelab.rupreht.ru:6443
      certificate-authority-data: <base64 CA из admin.conf>
contexts:
  - name: homelab-public
    context:
      cluster: homelab-public
      user: homelab-admin
current-context: homelab-public
users:
  - name: homelab-admin
    user:
      client-certificate-data: <base64 client-cert из admin.conf>
      client-key-data: <base64 client-key из admin.conf>
```

Проверка: `kubectl --kubeconfig <файл> get --raw=/version` → JSON версии;
`kubectl --kubeconfig <файл> get nodes` → 3 ноды `Ready` (hostname проверяется по
SAN сертификата, без `-k`).

OIDC-вход (`kubelogin`) из интернета в этом change не работает: issuer в
`authentication-config.yaml` — LAN-hostname `https://sso.homelab.lan/realms/homelab`,
внешний клиент не резолвит его; публичный issuer — отдельный change.

## Полезные параметры

| Параметр | Значение | Зачем |
| --- | --- | --- |
| `:local wanIp` в `.rsc` (исторически) | `<WAN-IP>` (факт 17.12.2026: `92.54.127.201`) | create-скрипт удалён из репозитория; `close-public-ingress.rsc` `wanIp` не требует |
| `:local vipIp` / `:local apiPort` | `192.168.88.2` / `6443` | VIP kube-vip и порт API; NAT на VIP → failover без правок NAT |
| DNS A-запись | `kube.homelab.rupreht.ru` → `<WAN-IP>`, `proxied=false` | порт 6443 — нестандартный, прокси Cloudflare не подходит |
| `apiServer.certSANs` в `kubeadm-config` | `kube.homelab.rupreht.ru` | SAN для `kubectl`/client-go без обхода проверки TLS |
| Порядок перевыпуска сертификата | standby → лидер VIP | API остаётся доступным: рестарт по одной ноде |

## Диагностика

| Симптом | Причина и решение |
| --- | --- |
| `curl` с внешнего хоста: TLS timeout/refuse | ожидаемо: WAN-доступ закрыт 23.12.2026 (`public ingress 6443 -> vip .2` и `forward` удалены); проверьте `/ip/firewall/nat/print detail`, `/ip/firewall/filter/print` → правил `kube api` нет |
| `curl` из LAN по `kube.homelab.rupreht.ru` — timeout | это dst-nat без hairpin; проверяйте через VIP `192.168.88.2:6443` |
| `x509: certificate is valid for ... not kube.homelab.rupreht.ru` | на ноде, отвечающей через VIP, старый сертификат без SAN — повторить перевыпуск на этой ноде (`kubeadm init phase certs apiserver --config ...` + рестарт apiserver) |
| `unable to get local issuer certificate` | используется системный store вместо кластерного CA: укажите `certificate-authority-data` (или `--cacert`) из `admin.conf` |
| `kubeadm certs renew apiserver` не добавил SAN | так и задумано: renew берёт SAN из старого сертификата; перегенерируйте через `kubeadm init phase certs apiserver --config` (шаг 3) |
| `cannot unmarshal object into Go struct field ... extraArgs ... []v1beta4.Arg` | `ClusterConfiguration.apiServer.extraArgs` в map-формате; приведите к списку `- name: ... value: ...` (шаг 2) |
| `401 Unauthorized` при подключении внешним клиентом | нет клиентского сертификата/токена: аутентификация не менялась (CA-сертификат или OIDC-токен) |
| `403 Forbidden` на `/api` | это ожидаемое поведение анонимного запроса (`system:public-info-viewer`); нужен kubeconfig с учётными данными |

## Удаление / откат

WAN-доступ закрыт 23.12.2026: dst-nat и forward accept для 6443 на MikroTik удалены
(`mikrotik/close-public-ingress.rsc`); `certSANs`/apiserver уже без публичного SAN
(21.12.2026). DNS A-запись `kube.homelab.rupreht.ru` в Cloudflare оставлена (при
закрытом порте доступа не даёт; удаление — опционально вручную в Cloudflare UI).
Повторное закрытие (идемпотентно):

```bash
# 1) MikroTik: закрыть доступ (действует сразу)
scp mikrotik/close-public-ingress.rsc rupreht@192.168.88.1:close-public-ingress.rsc
ssh rupreht@192.168.88.1 '/import file=close-public-ingress.rsc'
# проверка: в /ip/firewall/nat и /ip/firewall/filter нет comment~"kube api";
# с внешнего хоста: curl -m 5 -o /dev/null https://kube.homelab.rupreht.ru:6443/ -> timeout

# 2) DNS: удалить A-запись kube.homelab.rupreht.ru (Cloudflare, зона rupreht.ru)
curl -sS -X DELETE -H "Authorization: Bearer $CF_TOKEN" \
  "https://api.cloudflare.com/client/v4/zones/$ZONE/dns_records/$RECORD_ID"

# 3) Опционально: убрать certSAN из kubeadm-config и перевыпустить сертификаты
#    тем же порядком (шаг 3 установки). Безвредно и можно оставить.
```

**Что остаётся после отката**: `certSANs` в `kubeadm-config` и SAN в
сертификатах apiserver (если шаг 3 не откатывали — это только расширяет
сертификат); история change в git и обновлённая спека. Новых объектов в
кластере (PV, Secret, поды, маршруты) нет; LAN-доступ к API (`192.168.88.2:6443`)
и `sso.homelab.lan` не затрагивались.

Откат проверен 17.12.2026: после удаления правил внешний `livez` → timeout,
повторный `/import` вернул доступ (`livez` → `200 ok`), повторный импорт →
`already present`.

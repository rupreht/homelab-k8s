# kube-vip — HA control-plane (VIP `192.168.88.2`, ARP + leader election)

kube-vip держит **один** виртуальный адрес `192.168.88.2`, по которому клиенты и
ноды обращаются к API-серверу (`--control-plane-endpoint`). Адрес «висит» только
на одной control-plane ноде — лидере, выбранном через Kubernetes Lease
(`kube-system/plndr-cp-lock`). При падении лидера VIP переезжает на другую ноду,
а сеть узнаёт об этом по gratuitous ARP.

> **kube-vip здесь отвечает только за control-plane.** Service `type=LoadBalancer`
> выдаёт Cilium LB IPAM + BGP ([`../cilium/README.md`](../cilium/README.md)),
> поэтому в манифесте **нет** `svc_enable`. Если включить оба механизма, они
> начнут конкурировать за одни и те же Service.

## Файлы

| Файл | Назначение |
|---|---|
| `kube-vip.yaml` | static pod: VIP `192.168.88.2`, ARP, leader election (`/etc/kubernetes/manifests/`) |
| `rbac.yaml` | ServiceAccount + ClusterRole + Binding — нужен только для DaemonSet-режима; static pod работает под `admin.conf` |

## Схема

```
        LAN / MikroTik 192.168.88.1 (ARP-таблица указывает на лидера)
                         │
        VIP 192.168.88.2:6443  ── держит ровно ОДНА нода
                         │
   ┌─────────────────────┼─────────────────────┐
   │                     │                     │
 nuc1 .11              nuc2 .12              nuc3 .13
 control-plane         control-plane         control-plane
 kube-vip (leader)     kube-vip (standby)    kube-vip (standby)
   │                     │                     │
   └──── Lease kube-system/plndr-cp-lock ──────┘
         (leader election, leaseDuration 15s)
```

Лидер определяется арендой (Lease): кто её продлевает — тот и держит VIP.
Остальные kube-vip-поды работают, но адрес не добавляют. Если лидер не продлил
аренду за `renewDeadline` (10 с) — аренда достаётся другому, тот вешает VIP и
шлёт gratuitous ARP; MikroTik и клиенты обновляют ARP-запись. Типичный failover —
**~10–20 секунд**.

## Предварительные требования

1. Ноды подготовлены по [`../../docs/bootstrap-nodes.md`](../../docs/bootstrap-nodes.md):
   containerd 2.4.2, kubeadm/kubelet/kubectl v1.36.8, swap off, `br_netfilter`.
2. VIP `192.168.88.2` **исключён из DHCP** на MikroTik
   ([`../../mikrotik/README.md`](../../mikrotik/README.md)): иначе DHCP отдаст `.2`
   клиенту и получится ARP-конфликт с VIP.
3. Известно имя физического интерфейса на каждой ноде:

   ```bash
   ip -br link
   ```

   В `kube-vip.yaml` env `vip_interface` = `wlp0s20f3` — типичное имя для
   onboard-сети NUC8i5BEK2 в Debian 13. Если у вас другое (например `eno1`,
   `eth0`), поправьте манифест на **каждой** ноде: с пустым/несуществующим
   интерфейсом kube-vip не стартует (`could not get link for interface ...`).
4. Порты между control-plane нодами открыты: `6443/tcp` (API), `2379–2380/tcp` (etcd).
5. Кластер ещё не инициализирован (или вы добавляете новую control-plane ноду).

## Установка

Команды ниже выполняются из каталога `k8s/kube-vip`.

Порядок важен: манифест кладётся в `/etc/kubernetes/manifests/` **до**
`kubeadm init`. Если положить его после, `kubeadm` уже запишет в kubeconfig
endpoint `192.168.88.2`, которого никто не держит, и `kubectl` не подключится,
пока kube-vip не запустится вручную.

> Для нод, установленных по [`images/onprem`](../../images/onprem/README.md),
> шаг с `scp` не нужен: `nuc-kube-vip` определяет интерфейс по default route
> (`ip route show default`) и кладёт манифест в `/etc/kubernetes/manifests/`
> автоматически (юнит `nuc-kube-vip.service`, вызов из `nuc-wifi`). Ручной
> `scp` ниже — для нод, установленных иначе ([`../../docs/bootstrap-nodes.md`](../../docs/bootstrap-nodes.md)).

### 1. Проверить/перегенерировать манифест

Файл `kube-vip.yaml` уже сгенерирован официальным генератором kube-vip **v1.3.2**
(вывод генератора без изменений). Перегенерировать нужно при смене интерфейса,
VIP или версии:

```bash
docker run --rm ghcr.io/kube-vip/kube-vip:v1.3.2 \
  manifest pod \
  --interface wlp0s20f3 \
  --address 192.168.88.2 \
  --controlplane \
  --arp \
  --leaderElection \
  --image ghcr.io/kube-vip/kube-vip:v1.3.2
```

Без Docker — тем же бинарником из образа через `ctr` (на ноде):

```bash
sudo ctr image pull ghcr.io/kube-vip/kube-vip:v1.3.2
sudo ctr run --rm --net-host ghcr.io/kube-vip/kube-vip:v1.3.2 vip \
  /kube-vip manifest pod --interface wlp0s20f3 --address 192.168.88.2 \
  --controlplane --arp --leaderElection \
  --image ghcr.io/kube-vip/kube-vip:v1.3.2
```

Проверьте в выводе: `vip_interface` — ваше имя интерфейса, `address` —
`192.168.88.2`, `svc_enable` **отсутствует** (LB — у Cilium).

> **Важно:** официальный генератор kube-vip v1.3.2 печатает `resources: {}` и не
> выводит `priorityClassName`. После перегенерации вручную верните блок
> `resources` (`requests: cpu: 20m, memory: 64Mi`; `limits: cpu: 200m,
> memory: 128Mi`) и `priorityClassName: system-node-critical` в `spec` — иначе
> под снова станет `BestEffort` с приоритетом `0` (см. «Полезные параметры»).

### 2. Положить манифест на первую control-plane ноду (`nuc1`)

```bash
scp kube-vip.yaml 192.168.88.11:/tmp/kube-vip.yaml

ssh 192.168.88.11 \
  'sudo mkdir -p /etc/kubernetes/manifests && \
   sudo cp /tmp/kube-vip.yaml /etc/kubernetes/manifests/kube-vip.yaml'
```

До `kubeadm init` kubelet ещё не настроен, поэтому под не стартует — файл просто
лежит и ждёт.

### 3. Инициализировать кластер

```bash
sudo kubeadm init \
  --pod-network-cidr=10.42.0.0/16 \
  --service-cidr=10.96.0.0/12 \
  --control-plane-endpoint=192.168.88.2:6443 \
  --upload-certs \
  --skip-phases=addon/kube-proxy
```

- `--control-plane-endpoint=192.168.88.2:6443` — kubeadm запишет VIP во все
  kubeconfig-файлы (включая `admin.conf`, который монтирует kube-vip) и добавит
  его в SAN сертификата API-сервера.
- `--skip-phases=addon/kube-proxy` — kube-proxy не нужен, Cilium ставится с
  `kubeProxyReplacement=true`.

Короткое окно в процессе init: kube-vip может писать в лог `leases is forbidden` —
`admin.conf` в kubeadm ≥ 1.29 входит в группу `kubeadm:cluster-admins`, а её
ClusterRoleBinding создаётся уже после подъёма API-сервера. Под перезапускается
сам; через несколько секунд после init VIP поднимается. Отдельных действий не
требуется.

### 4. Проверить VIP

```bash
ping -c 3 192.168.88.2
curl -k https://192.168.88.2:6443/livez
```

Ожидаемо: `ping` отвечает, `livez` возвращает `ok`.

### 5. Настроить `kubectl` на рабочей машине

`admin.conf` уже содержит нужный endpoint (VIP):

```bash
mkdir -p ~/.kube
scp 192.168.88.11:.kube/config ~/.kube/config
kubectl get nodes -o wide
```

### 6. Добавить control-plane ноду (`nuc2`/`nuc3`)

Сначала `join` (VIP уже держит лидер, `192.168.88.2:6443` доступен):

```bash
sudo kubeadm join 192.168.88.2:6443 \
  --token <token> \
  --discovery-token-ca-cert-hash sha256:<hash> \
  --control-plane --certificate-key <key>
```

Затем — kube-vip на этой ноде (kubelet сам подхватит новый файл из manifests):

```bash
scp kube-vip.yaml 192.168.88.12:/tmp/kube-vip.yaml

ssh 192.168.88.12 \
  'sudo cp /tmp/kube-vip.yaml /etc/kubernetes/manifests/kube-vip.yaml'
```

kube-vip стартует и остаётся **standby**: лидер уже есть, VIP не дублируется.
`join --control-plane` создаёт `admin.conf`, но **не** создаёт `super-admin.conf`,
поэтому на всех нодах используется один и тот же манифест (`admin.conf`).

> Исключение — имя интерфейса: оно индивидуально для каждой ноды. На `nuc1` и
> `nuc2` это `wlp0s20f3`, на `nuc3` — `wlo1`. Для `nuc3` соберите копию
> манифеста с правильным `vip_interface` (иначе под уйдёт в `CrashLoopBackOff`
> с `could not get link for interface`):
>
> ```bash
> # из каталога k8s/kube-vip: подставить интерфейс nuc3 в значение env
> # (запись `;}` нужна, чтобы команда работала и в BSD/macOS sed, и в GNU sed)
> sed '/name: vip_interface/{n;s/value: .*/value: wlo1/;}' kube-vip.yaml > kube-vip.yaml
> grep -A1 'name: vip_interface' kube-vip.yaml   # ожидаемо value: wlo1
>
> scp kube-vip.yaml 192.168.88.13:/tmp/kube-vip.yaml
> ssh 192.168.88.13 \
>   'sudo cp /tmp/kube-vip.yaml /etc/kubernetes/manifests/kube-vip.yaml'
> ```
>
> `kube-vip.yaml` — локальная копия под конкретную ноду, в git её не коммитим.

## Проверка

```bash
# 1. На лидере VIP висит на интерфейсе как /32
ip -4 addr show wlp0s20f3 | grep 192.168.88.2

# 2. Кто лидер (в holderIdentity — имя ноды)
kubectl -n kube-system get lease plndr-cp-lock \
  -o jsonpath='{.spec.holderIdentity}{"\n"}'

# 3. По одному kube-vip-поду на каждой control-plane ноде
kubectl -n kube-system get pods -o wide | grep kube-vip

# 4. API отвечает через VIP
curl -k https://192.168.88.2:6443/livez
kubectl cluster-info

# 5. На MikroTik ARP-запись VIP указывает на MAC лидера:
#    /ip/arp/print where address=192.168.88.2

# 6. Ресурсы, QoS и приоритет static-подов kube-vip
kubectl -n kube-system get pods \
  -o custom-columns='NAME:.metadata.name,REQ:.spec.containers[0].resources.requests,LIM:.spec.containers[0].resources.limits,QOS:.status.qosClass,PRIO:.spec.priorityClassName,PRIORITY:.spec.priority' \
  | grep '^kube-vip-'
```

Ожидаемо: `192.168.88.2/32` есть **ровно на одной** ноде, `holderIdentity`
совпадает с её hostname, все kube-vip-поды в `Running`, `livez` → `ok`,
на MikroTik MAC в ARP-записи VIP = MAC интерфейса лидера; у каждого
`kube-vip-nuc*`: `REQ` = `map[cpu:20m memory:64Mi]`, `LIM` =
`map[cpu:200m memory:128Mi]`, `QOS` = `Burstable`, `PRIO` =
`system-node-critical`, `PRIORITY` = `2000001000`.

### Сверка `vip_interface` с реальным интерфейсом

Имя интерфейса у нод разное (`nuc1`/`nuc2` — `wlp0s20f3`, `nuc3` — `wlo1`),
а env в static pod берётся из одного манифеста. Рассинхрон **не виден**, пока
нода в standby: kube-vip ругается `could not get link for interface` только
в тот момент, когда пытается повесить VIP, — то есть ровно в failover.
Проверяйте после каждой раскатки:

```bash
# что прописано в подах
for n in nuc1 nuc2 nuc3; do
  printf '%s: vip_interface=%s\n' "$n" \
    "$(kubectl -n kube-system get pod kube-vip-$n \
        -o jsonpath='{.spec.containers[0].env[?(@.name=="vip_interface")].value}')"
done

# что реально есть на нодах
for ip in 11 12 13; do
  printf '192.168.88.%s: ' "$ip"
  ssh 192.168.88.$ip 'ip -br link | grep -oE "^wlo1|^wlp0s20f3" | tr "\n" " "'
  echo
done
```

Ожидаемо: `nuc1`/`nuc2` → `wlp0s20f3`, `nuc3` → `wlo1`. Значения в env и на
нодах должны совпадать построчно, иначе failover на эту ноду не сработает.

### Failover

Control-plane нод три, etcd-кворум 2/3 — остановка лидера API-сервер не роняет,
поэтому тест показателен. Сначала проверьте, что kube-vip есть на **всех**
control-plane нодах:

```bash
kubectl -n kube-system get pods -o wide | grep kube-vip   # ожидаемо 3 пода
```

> **Текущее состояние лаборатории (20.12.2026):** static pod развёрнут на всех
> трёх нодах — `kube-vip-nuc1/2/3` в `Running`, лидер `nuc1` (VIP штатно переехал
> с `nuc3` при миграции приватной сети 20.12.2026). Дефект `nuc3` снят:
> `vip_interface` на `nuc3` = `wlo1` (совпадает с интерфейсом ноды), на
> `nuc1`/`nuc2` — `wlp0s20f3`; проверено в change `alerting-fault-tolerance`.
> При потере `nuc1` (остановка `kubelet`+`containerd`, 19.12.2026) API через VIP
> `192.168.88.2:6443` оставался доступным (лидер на `nuc2`). Напоминание из
> теста 02.12.2026: не выводить из строя одновременно две ноды (кворум etcd
> 2/3), иначе VIP не переедет и API недоступен на всех нодах.
>
> VIP `192.168.88.2`, ARP и leader election остаются на Wi-Fi
> (`wlp0s20f3`/`wlo1`); внутренний трафик кластера с 20.12.2026 идёт по
> проводной сети `10.10.200.0/24` (`eno1`) — см.
> [`../private-network/README.md`](../private-network/README.md).

```bash
# узнать лидера и перезагрузить именно его
kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}{"\n"}'
ssh <ip-лидера> 'sudo systemctl reboot'

# наблюдать переезд (Ctrl+C — выход)
while true; do
  kubectl -n kube-system get lease plndr-cp-lock \
    -o jsonpath='{.spec.holderIdentity}{"\n"}'
  sleep 1
done

curl -k https://192.168.88.2:6443/livez
```

Ожидаемо: в течение ~10–20 с `holderIdentity` меняется, VIP появляется на новой
ноде, `curl` через VIP продолжает отвечать; `kubectl` работает без правки
kubeconfig — адрес не менялся.

### Разбор: выключение `nuc1` 02.12.2026 (VIP не переехал)

Тест: выключили `nuc1` (лидера, `192.168.88.11`) — доступ по `192.168.88.2:6443`
пропал и сам не вернулся. По логам картина такая (время UTC, JSON-поле `ts`):

| Время | Что произошло |
|---|---|
| 17:53:35 | `etcd-nuc3` пишет последнюю строку и перестаёт отвечать (нода зависла) |
| 17:59:12 | на `nuc2`: `peer became inactive ... write tcp 192.168.88.12:2380->192.168.88.13:49940: i/o timeout` |
| 17:59:21 | `etcd-nuc2`: `stepped down to follower since quorum is not active` — кворума нет |
| 18:00:23–18:00:34 | `kube-apiserver-nuc2` отдаёт `500`, liveness-проба убивает контейнер |
| 17:59–18:03 | kube-vip на `nuc2`: `Error retrieving lease lock ... context deadline exceeded`, затем `leases ... is forbidden: User "kubernetes-admin"` |
| 18:02:34 / 18:02:44 | ребут `nuc1` / `nuc3`; etcd набирает кворум (term 5, лидер `nuc2`) |
| 18:03:08 | kube-vip на `nuc2`/`nuc3` видит лидера `nuc1`, VIP снова на `.11` |

Выводы:

1. **Пропали сразу две ноды, а не одна.** Кроме выключенного `nuc1` в том же
   окне не отвечал `nuc3`: etcd без логов с 17:53:35, нода ребутнулась в
   18:02:44 (`/proc/uptime` подтверждает). Остался один `nuc2` — кворума etcd
   нет, поэтому API лёг на **всех** нодах, а не только на выключенной.
2. **kube-vip не может переехать без API.** Лидерство — это Lease в
   `kube-system`, то есть запись в etcd через apiserver. Пока кворума нет,
   kube-vip на `nuc2`/`nuc3` не может ни прочитать аренду, ни продлить её, и VIP
   остаётся на выключенной ноде. Это свойство архитектуры, а не ошибка
   конфигурации: kube-vip даёт HA control-plane, но не заменяет кворум etcd.
3. **`forbidden` на `leases` — следствие, а не причина.** Сразу после рестарта
   apiserver живёт на bootstrap-политике, пока не прогреются RBAC-информеры
   (для `admin.conf` нужен `ClusterRoleBinding kubeadm:cluster-admins`); в этом
   окне `kubernetes-admin` получает отказ. Проходит само за секунды–минуту.
   Тот же эффект описан выше для `kubeadm init`.
4. **Кворум 2/3 переживает потерю ровно одной ноды.** Тест с двумя
   недоступными нодами проверяет отказоустойчивость etcd, а не kube-vip, — и
   падает по определению. Показательный failover: выключить/ребутнуть **только
   лидера**, остальные две ноды живы и отвечают друг другу.
5. **Wi-Fi как слабое звено для etcd устранено (20.12.2026).** Внутренний
   трафик кластера (etcd peer/client, kube-apiserver, kubelet, overlay Cilium)
   переведён на проводную приватную сеть `10.10.200.0/24` на `eno1` (RTT
   ~0.06–0.9 мс); Wi-Fi (`wlp0s20f3`/`wlo1`) остаётся для LAN, VIP, BGP и
   LB-IP. Подробности и порядок — change `private-cluster-network`,
   [`../private-network/README.md`](../private-network/README.md); до миграции
   в логах etcd наблюдались `dropped internal Raft message since sending buffer
   is full` и `apply request took too long`.

## Как подключиться к API через VIP

Приложениям kube-vip адреса **не** выдаёт (это Cilium LB IPAM, см.
[`../cilium/README.md`](../cilium/README.md)). Единственный «потребитель» —
API-сервер. Подключение снаружи — обычный kubeconfig, где `server` указывает на VIP:

```yaml
apiVersion: v1
kind: Config
clusters:
  - name: homelab
    cluster:
      server: https://192.168.88.2:6443
      certificate-authority-data: <base64 CA из admin.conf>
contexts:
  - name: homelab
    context:
      cluster: homelab
      user: homelab-admin
current-context: homelab
users:
  - name: homelab-admin
    user:
      client-certificate-data: <base64 из admin.conf>
      client-key-data: <base64 из admin.conf>
```

Проще — скопировать `admin.conf` (endpoint там уже VIP). Значения
`certificate-authority-data`/`client-*-data` берутся из `/etc/kubernetes/admin.conf`
на любой control-plane ноде; в git их не коммитим.

> **Публичный вход в API из интернета** (`https://kube.homelab.rupreht.ru:6443`,
> через dst-nat MikroTik на этот же VIP, сертификат apiserver с DNS SAN
> `kube.homelab.rupreht.ru`) — [`../kube-api-public-ingress/README.md`](../kube-api-public-ingress/README.md).
> LAN-доступ через `192.168.88.2:6443` при этом не меняется.

## Полезные параметры

| Параметр (env в манифесте) | Значение | Зачем |
|---|---|---|
| `vip_interface` | `wlp0s20f3` | интерфейс, на который вешается VIP; должен существовать на ноде (в preseed-варианте подставляется из default route) |
| `vip_subnet` | `32` | ARP-режим: адрес висит как `/32`, сеть узнаёт о нём по ARP |
| `address` / `port` | `192.168.88.2` / `6443` | сам VIP и порт API |
| `cp_enable` / `cp_namespace` | `true` / `kube-system` | режим control-plane и namespace для Lease |
| `vip_leaderelection` | `true` | выбор лидера через Kubernetes Lease |
| `vip_leasename` | `plndr-cp-lock` | имя Lease в `kube-system` |
| `vip_leaseduration` / `vip_renewdeadline` / `vip_retryperiod` | `15` / `10` / `2` | тайминги аренды (сек): скорость failover и чувствительность к сетевым сбоям |
| `prometheus_server` | `:2112` | метрики kube-vip |
| `resources.requests` / `resources.limits` | `cpu: 20m, memory: 64Mi` / `cpu: 200m, memory: 128Mi` | QoS `Burstable` (не `BestEffort`): при давлении на ноду kube-vip с VIP не вытесняется первым; наблюдаемое потребление 1–5m CPU / 17–40Mi |
| `priorityClassName` | `system-node-critical` | приоритет `2000001000` — как у остальных control-plane static-подов (etcd, kube-apiserver, kube-controller-manager, kube-scheduler); PriorityClass встроен в Kubernetes |
| `svc_enable` | **отсутствует** | Service LB — у Cilium; не включать, пока LB IPAM/BGP активны |
| `kubernetes_addr` | (не задан) | адрес локального API; по умолчанию kube-vip использует `kubernetes:6443` → `127.0.0.1` (hostAliases) |

## Обновление

Патч-версии — заменой тега в манифесте, по одной ноде (standby первыми, лидер
последним): kubelet перезапускает static pod сам, лидерство перехватывается без
простоя API.

```bash
KUBE_VIP_VERSION=v1.3.2   # целевая версия; проверьте, что тег существует
sudo sed -i "s#ghcr.io/kube-vip/kube-vip:.*#ghcr.io/kube-vip/kube-vip:${KUBE_VIP_VERSION}#" \
  /etc/kubernetes/manifests/kube-vip.yaml

# убедиться, что под перезапустился и VIP на месте
kubectl -n kube-system get pods | grep kube-vip
curl -k https://192.168.88.2:6443/livez
```

При переходе на другой минор манифест перегенерируют (шаг 1 «Установка») — набор
env-переменных мог измениться. После обновления сверьте `rbac.yaml` с
`https://kube-vip.io/manifests/rbac.yaml`, если в release notes есть изменения прав.

### Раскатка изменений манифеста на существующие ноды

Файл в `/etc/kubernetes/manifests/` — копия, сделанная `nuc-kube-vip` из шаблона
`/opt/offline/kube-vip/kube-vip.yaml` (с подставленным `vip_interface`). Чтобы
обновить общие поля манифеста (например, `resources`/`priorityClassName`), на
каждой ноде обновите шаблон и перегенерируйте под, **standby первыми, лидер
последним** (лидера узнайте по `holderIdentity`):

```bash
kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}{"\n"}'

scp kube-vip.yaml 192.168.88.12:/tmp/kube-vip.yaml
ssh 192.168.88.12 \
  'sudo cp -a /etc/kubernetes/manifests/kube-vip.yaml /root/kube-vip.yaml.bak && \
   sudo install -m 0644 /tmp/kube-vip.yaml /opt/offline/kube-vip/kube-vip.yaml && \
   sudo nuc-kube-vip'
```

`nuc-kube-vip` сам определит `vip_interface` по default route и перезапишет
манифест; kubelet перезапустит под. На лидере при рестарте пода VIP штатно
переезжает на другую ноду (10–20 с), проверить: `curl -k
https://192.168.88.2:6443/livez` → `ok`.

## Диагностика

```bash
# логи kube-vip (после готовности API)
kubectl -n kube-system logs kube-vip-<node> --tail=50

# до готовности API — через CRI
sudo crictl ps --name kube-vip
sudo crictl logs <container-id>

# состояние аренды
kubectl -n kube-system get lease plndr-cp-lock -o yaml
```

| Симптом | Причина и решение |
|---|---|
| `could not get link for interface 'wlp0s20f3'` | неверное имя интерфейса — проверьте `ip -br link` и поправьте `vip_interface` |
| VIP не пингуется, под `Running` | не создан `admin.conf` (кластер не инициализирован) или kube-vip не лидер — смотрите `holderIdentity` и логи |
| В логах `leases is forbidden` при `kubeadm init` | `ClusterRoleBinding kubeadm:cluster-admins` ещё не создан; под перезапустится сам, ждите 1–2 мин; если дольше — `kubectl get clusterrolebinding kubeadm:cluster-admins` |
| VIP висит на двух нодах | split brain: ноды потеряли связь друг с другом, но обе живы — проверьте сеть/ARP; в норме VIP только у лидера |
| VIP есть, но `curl`/`kubectl` через него не работают | VIP на ноде с мёртвым API-сервером — `kubectl -n kube-system get pods` (kube-apiserver-*), логи kubelet |
| `kubeadm init` упал, VIP не появился | манифест положили **после** init или не в `/etc/kubernetes/manifests/` — повторите шаг 2 и `sudo systemctl restart kubelet` |
| На MikroTik ARP VIP «залип» на старой ноде | дождитесь gratuitous ARP (10–20 с) или сбросьте: `/ip/arp/remove [find address=192.168.88.2]` |
| `kubectl` снаружи: `connection refused` на VIP | kube-vip не лидер или не запущен — проверьте поды и Lease; `6443/tcp` должен быть доступен из LAN |
| VIP не переехал при выключении лидера, API недоступен со **всех** нод | нет кворума etcd (в логах `stepped down to follower since quorum is not active`, `etcdserver: no leader`). kube-vip не может взять Lease без API — поднимайте недостающие ноды, проверяйте `kubectl -n kube-system logs etcd-<node>` |
| kube-vip на standby не берёт VIP, в логах `could not get link for interface` | `vip_interface` не совпадает с интерфейсом этой ноды (на `nuc3` — `wlo1`); поправьте манифест на ноде и `sudo systemctl restart kubelet` |
| Время в `kubectl logs` у нод разное | у нод разные TZ (`nuc1` — `+05:00`, `nuc2`/`nuc3` — `-05:00`). В etcd/kube-vip логах ориентируйтесь на UTC-поле `ts`, а не на префикс строки |

> На роутере отдельной настройки для VIP нет: kube-vip сам шлёт ARP, MikroTik
> выучивает MAC. Единственное требование — `.2` не должен выдаваться DHCP
> ([`../../mikrotik/README.md`](../../mikrotik/README.md)).

## Удаление

```bash
# на каждой control-plane ноде: убрать static pod
sudo rm /etc/kubernetes/manifests/kube-vip.yaml

# если применяли RBAC (DaemonSet-режим)
kubectl delete -f rbac.yaml --ignore-not-found
```

После удаления манифеста kubelet останавливает под, VIP снимается с интерфейса —
доступ к API остаётся только по адресам нод (`.11`/`.12`/`.13`). При
`kubeadm reset` манифест и VIP удаляются вместе с нодой; отдельной очистки Lease
не требуется (namespace `kube-system` уходит вместе с кластером).

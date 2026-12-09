# Патч-апгрейд Kubernetes (1.36.x) — runbook

Процедура обновления **патч-версии** внутри ветки (например 1.36.7 → 1.36.8)
на кластере из трёх `control-plane` + worker нод. Minor-апгрейд (1.36 → 1.37)
этим документом **не** покрыт и сейчас заблокирован — см. последний раздел.

- Пины и матрицы совместимости: [`versions.md`](versions.md)
- Текущее состояние кластера: [`plan.md`](plan.md) → «Текущее состояние»
- Первичная установка ноды: [`bootstrap-nodes.md`](bootstrap-nodes.md)

## Предварительные требования

1. Все ноды `Ready`, etcd — 3 участника `started` (кворум 2/3: одновременно
   трогаем **только одну** ноду).
2. Выполнен шаг 0 (kube-vip на каждой ноде держит рабочий манифест).
3. С нод доступен `pkgs.k8s.io` (репозиторий `v1.36`), либо `.deb` взяты из
   `/opt/offline/debs` (ноды из ISO/preseed).
4. Сделан snapshot etcd (дешёвая страховка, особенно если это первый апгрейд):

   ```bash
   ssh 192.168.88.11 'sudo mkdir -p /var/backups && \
     sudo ETCDCTL_API=3 etcdctl \
       --endpoints=https://127.0.0.1:2379 \
       --cacert=/etc/kubernetes/pki/etcd/ca.crt \
       --cert=/etc/kubernetes/pki/etcd/server.crt \
       --key=/etc/kubernetes/pki/etcd/server.key \
       snapshot save /var/backups/etcd-$(date +%F-%H%M).db'
   ```

5. Окно: drain каждой ноды останавливает поды на ней. Под с PVC TopoLVM живёт
   на конкретной ноде (локальные тома, репликации нет) — он перезапустится
   только здесь, это ожидаемо, а не ошибка апгрейда.

## Шаг 0 — kube-vip на всех нодах (обязательно)

Перед любым апгрейдом VIP `192.168.88.2` должен держаться **всеми** нодами:
апгрейд перезапускает kubelet и статик-поды, и единственная защита API — kube-vip.

```bash
kubectl -n kube-system get pod -o wide | grep kube-vip     # 3 пода, все Running
curl -k https://192.168.88.2:6443/livez                    # ok
```

На **каждой** ноде `vip_interface` должен совпадать с интерфейсом default route:

```bash
ssh <нода> 'grep -A1 "name: vip_interface" /etc/kubernetes/manifests/kube-vip.yaml; \
  ip route show default'
```

Известный дефект (на 10.12.2026): на `nuc3` в манифесте осталось `wlp0s20f3`
вместо `wlo1` — под в `CrashLoopBackOff`, failover на `nuc3` не работает.
Исправление — идемпотентный скрипт с ноды (сам подставляет интерфейс из default
route), затем kubelet перезапустит статик-под:

```bash
ssh 192.168.88.13 'sudo nuc-kube-vip && sudo systemctl restart kubelet'
kubectl -n kube-system get pod -o wide | grep kube-vip-nuc3   # Running
```

Ноды, установленные не из preseed, правят манифест вручную (генератор и
`sed`-рецепт — [`../k8s/kube-vip/README.md`](../k8s/kube-vip/README.md), шаг 6).

## Процедура

Порядок нод: **`nuc2` → `nuc3` → `nuc1`**. `nuc1` — текущий лидер kube-vip,
поэтому он последний: после его апгрейда VIP-лидерство переизберётся уже на
обновлённых нодах, а не наоборот.

> Все команды ниже — на ноде (через `ssh`), кроме `kubectl`-команд.

### 1. Первая control-plane (`nuc1`): `kubeadm upgrade apply`

```bash
sudo apt-mark unhold kubeadm
sudo apt-get update
sudo apt-get install -y kubeadm=1.36.8-1.1
sudo apt-mark hold kubeadm

sudo kubeadm upgrade plan          # ожидаемо: "Target version: v1.36.8"
sudo kubeadm upgrade apply v1.36.8 # перезапустит статик-поды API/CM/scheduler
```

`kubeadm upgrade apply` выполняется **один раз** на кластер. На `nuc2`/`nuc3`
вместо него — `kubeadm upgrade node`.

### 2. Каждая нода: `kubelet`/`kubectl` и возврат в строй

Для `nuc1`:

```bash
kubectl drain nuc1 --ignore-daemonsets --delete-emptydir-data
sudo apt-mark unhold kubelet kubectl
sudo apt-get install -y kubelet=1.36.8-1.1 kubectl=1.36.8-1.1
sudo apt-mark hold kubelet kubectl
sudo systemctl daemon-reload
sudo systemctl restart kubelet
kubectl uncordon nuc1
kubectl get node nuc1 -o wide      # Ready, v1.36.8
```

Для `nuc2` и `nuc3` (по одной, дождавшись `Ready` предыдущей):

```bash
sudo apt-mark unhold kubeadm
sudo apt-get update
sudo apt-get install -y kubeadm=1.36.8-1.1
sudo apt-mark hold kubeadm

sudo kubeadm upgrade node          # вместо "upgrade apply"

kubectl drain nuc2 --ignore-daemonsets --delete-emptydir-data
sudo apt-mark unhold kubelet kubectl
sudo apt-get install -y kubelet=1.36.8-1.1 kubectl=1.36.8-1.1
sudo apt-mark hold kubelet kubectl
sudo systemctl daemon-reload
sudo systemctl restart kubelet
kubectl uncordon nuc2
```

Почему `unhold` → `install` → `hold`: `apt-mark hold` (шаг bootstrap) запрещает
менять пакет, а `apt-get install` в неинтерактивном режиме на held-пакете
падает без `--allow-change-held-packages`. Снимаем hold на время шага и
возвращаем сразу — чтобы `apt upgrade` снова не утащил ноду на другой минор.

## Проверка

### Блокирующие (без них апгрейд не считается выполненным)

```bash
kubectl get nodes -o wide                      # 3× Ready, VERSION = v1.36.8
kubectl get --raw='/readyz?verbose' | tail -3  # readyz check passed
kubectl -n kube-system get pod -o wide | grep -E 'cilium|kube-vip'
kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}{"\n"}'
curl -k https://192.168.88.2:6443/livez        # ok (VIP держится)

# etcd: три участника, все started
kubectl -n kube-system exec etcd-nuc1 -- etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  member list -w table

# Cilium: агент на каждой ноде здоров, BGP-пир до MikroTik — established
# (в поде агента бинарь называется cilium-dbg; см. «Проверка» в k8s/cilium/README.md)
for p in $(kubectl -n kube-system get pod -l k8s-app=cilium -o name); do
  echo "== $p"
  kubectl -n kube-system exec "$p" -- cilium-dbg status
  kubectl -n kube-system exec "$p" -- cilium-dbg bgp peers
done
kubectl get ciliumbgpclusterconfigs,ciliumbgppeerconfigs,ciliumbgpadvertisements

# LB-IP: проверяем HTTP и ARP, а не ping — ICMP до LB-IP за Gateway/Envoy
# не проксируется (k8s/cilium/README.md, «Проверка»)
curl -sS -o /dev/null -w '%{http_code}\n' http://192.168.88.200/  # 200, если развёрнут gateway-demo
arp -n 192.168.88.200                          # MAC одной из нод, не "(incomplete)"
curl -s http://192.168.88.210:5000/v2/_catalog # {"repositories":[...]} — если установлен registry
```

На MikroTik — `/routing/bgp/session/print`: ожидаемо 3× `ESTABLISHED`
([`../mikrotik/README.md`](../mikrotik/README.md)).

### Желательные (проверяют, что апгрейд ничего не сломал в прикладном слое)

```bash
kubectl -n gateway-demo get pods,httproute     # если демо развёрнуто
curl -s http://<LB-IP gateway>/                # 200 от nginx
kubectl -n topolvm-system get pods             # lvmd/node 3/3, controller 3/3
kubectl get pvc -A                             # PVC остались Bound
kubectl top nodes                              # если установлен metrics-server
```

## Частые проблемы

| Симптом | Причина и что делать |
| --- | --- |
| `Version '1.36.8-1.1' was not found` при `apt-get install` | не сделан `apt-get update`, либо в `/etc/apt/sources.list.d/kubernetes.list` другой минор (`v1.37` и т.п.). Проверить: `apt-cache madison kubeadm` |
| `apt-get install` отказывается менять held-пакет | не выполнен `apt-mark unhold kubeadm kubelet kubectl` (или выполнен не для всех трёх) |
| `kubeadm upgrade node` → `not a control-plane` | команда запущена не на той ноде либо `admin.conf`/pki недоступны; проверять на самой ноде от `root` |
| `curl -k https://192.168.88.2:6443/livez` не отвечает | kube-vip не поднялся: `crictl ps \| grep kube-vip`, логи `crictl logs <id>`; чаще всего `vip_interface` не совпадает с real-интерфейсом (шаг 0) |
| Под `cilium-*` на ноде `CrashLoopBackOff` после апгрейда | `kubectl -n kube-system rollout restart ds/cilium`, затем `cilium-dbg status` в поде агента |
| Под с PVC `Pending` после `uncordon` | том TopoLVM локальный: под переедет только на «свою» ноду. Дождаться `Ready` этой ноды и проверить `kubectl describe pod` |
| `kubectl top` пустой | metrics-server не установлен (по плану) либо потерял доступ к kubelet — [`../k8s/metrics-server/README.md`](../k8s/metrics-server/README.md) |

## Откат

Штатного отката патча нет: `kubeadm` не поддерживает downgrade, а Cilium между
версиями откатывать нельзя. Практическая страховка — snapshot etcd (см.
«Предварительные требования») плюс возврат прежних пакетов:

```bash
sudo apt-mark unhold kubelet kubeadm kubectl
sudo apt-get install -y kubelet=1.36.7-1.1 kubeadm=1.36.7-1.1 kubectl=1.36.7-1.1
sudo apt-mark hold kubelet kubeadm kubectl
sudo systemctl daemon-reload && sudo systemctl restart kubelet
```

Это возвращает бинарники, но не гарантирует состояние кластера — при реальной
аварии восстанавливайте etcd из snapshot и разбирайтесь по логам
`kubectl -n kube-system logs`. Поэтому патч и делается отдельным окном,
без других изменений в том же заходе.

## Minor-апгрейд (1.36 → 1.37): заблокирован

На 10.12.2026 апгрейд на 1.37 **не выполняется**:

- Cilium 1.20.5 e2e-тестирован до 1.36; поддержка 1.37 появится в **1.21**
  (сейчас `1.21.0-pre.5`, pre-release);
- TopoLVM 0.43.0 заявляет поддержку 1.34–1.36.

Условия разблокировки и правило перехода — [`versions.md`](versions.md),
раздел 3. Проверять статус: страница совместимости Cilium
([stable](https://docs.cilium.io/en/stable/network/kubernetes/compatibility/) /
[dev](https://docs.cilium.io/en/latest/network/kubernetes/compatibility/)) и
release notes TopoLVM. Когда оба условия выполнены, для 1.37 понадобится
отдельный runbook: меняется минор в `kubernetes.list`, порядок «сначала CNI,
потом kubeadm», а `kubeadm upgrade apply` получает новую версию
(`v1.37.x`) — этот документ покрывает только патчи внутри ветки.


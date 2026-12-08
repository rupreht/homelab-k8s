# Подготовка нод: containerd, kubeadm, kubelet, kubectl (Debian 13.8)

Установка всего, что нужно для `kubeadm init` / `kubeadm join` на NUC —
Фаза 1 в [`plan.md`](plan.md). Команды выполняются **на каждой ноде**
(`nuc1` = `192.168.88.11`, `nuc2` = `192.168.88.12`, `nuc3` = `192.168.88.13`)
после установки ОС по [`usb-install-debian.md`](usb-install-debian.md).

Все шаги идемпотентны: повторный запуск ничего не ломает — пакеты уже
установлены, файлы перезаписываются тем же содержимым, `swapoff`/`modprobe`
безвредны.

## Версии

| Компонент | Версия | Источник |
| --- | --- | --- |
| ОС | Debian 13.8 (trixie), amd64, kernel 6.12, cgroup v2 | netinst |
| containerd | `containerd.io=2.4.2-4~debian.13~trixie` | репозиторий Docker (`download.docker.com/linux/debian`, `trixie`) |
| kubeadm / kubelet / kubectl | `1.36.7-1.1` | `pkgs.k8s.io/core:/stable:/v1.36/deb` |
| cri-tools (`crictl`) | `1.36.0-1.1` | `pkgs.k8s.io/core:/stable:/v1.36/deb` |
| CNI (позже, Фаза 3) | Cilium `1.20.5` — e2e с Kubernetes 1.33–1.36 | [`../k8s/cilium`](../k8s/cilium/README.md) |

Версии сверены с репозиториями на 02.12.2026. Если ставите позже, проверьте,
что пины ещё доступны (`apt-cache policy kubeadm containerd.io`), и обновите
их здесь и в [`plan.md`](plan.md) одним коммитом.

Почему Kubernetes **1.36**, а не «последний»: Cilium 1.20.x официально
тестируется с 1.33–1.36, а `containerd.io` 2.x — рекомендованный для kubeadm
рантайм. `stable.txt` сейчас указывает на 1.38 — он вне матрицы Cilium 1.20,
поэтому минор фиксируем.

Почему containerd **из репозитория Docker**, а не из Debian: в trixie лежит
`containerd 1.7.24` (ветка EOL). `containerd.io` 2.4.x — актуальная ветка,
её рекомендуют и документация kubeadm. Версия пинится через `apt-mark hold`,
чтобы `apt upgrade` не утащил ноду на другой минор.

## Предварительные требования

1. Debian 13.8 установлена, нода получила статический адрес из DHCP-резервации
   (`.11`/`.12`, для `nuc3` — `.13`), пользователь в группе `sudo`, есть интернет и шлюз
   `192.168.88.1` (см. [`../mikrotik/README.md`](../mikrotik/README.md)).

2. **Уникальный hostname** на каждой ноде (`nuc1`/`nuc2`/`nuc3`) и его
   разрешение в собственный IP — kubeadm падает, если `hostname` не резолвится
   или повторяется на другой ноде.

3. **Swap выключен** (kubelet по умолчанию его не использует, а kubeadm
   preflight падает при активном swap).

4. **cgroup v2** — в Debian 13 это дефолт; containerd 2.x работает с v2.

5. Свободные порты (firewall на Debian по умолчанию выключен, но если
   включите `ufw`/`nftables` — откройте):

   | Порт | Протокол | Назначение |
   | --- | --- | --- |
   | `6443` | TCP | API server (на всех control-plane) |
   | `2379–2380` | TCP | etcd (между control-plane) |
   | `10250` | TCP | kubelet API |
   | `8472` | UDP | Cilium VXLAN (между нодами) |
   | `51871` | UDP | Cilium WireGuard (если включите шифрование) |
   | `179` | TCP | BGP к MikroTik (Cilium, на нодах) |

6. Проверить, что cgroup — v2:

   ```bash
   stat -fc %T /sys/fs/cgroup
   ```

   Ожидаемо: `cgroup2fs`.

## 1. Базовые пакеты и синхронизация времени

```bash
sudo apt-get update
sudo apt-get install --no-install-recommends -y apt-transport-https ca-certificates curl gpg conntrack socat iptables
```

- `conntrack` и `socat` — из списка пакетов kubeadm: `socat` нужен
  `kubectl port-forward`, `conntrack` — сетевым утилитам и диагностике.
- `iptables` — в minimal-установке Debian его может не быть; Cilium и часть
  проверок kubeadm рассчитывают на бинарник `iptables` (в trixie это
  `iptables-nft`).

Время должно быть синхронизировано: etcd чувствителен к расхождению часов
между нодами (TLS-сертификаты, lease).

```bash
timedatectl status
```

Ожидаемо: `System clock synchronized: yes`, `NTP service: active`.

Клиент NTP в Debian 13 — `systemd-timesyncd` (ставить `chrony`/`ntpsec` не нужно,
и одновременно с `timesyncd` — нельзя). Пакет `systemd-timesyncd` выделен из
`systemd` в отдельный, поэтому на minimal-установке (netinst без набора
«standard system utilities») его может не оказаться: `timedatectl` при этом
работает, но показывает `NTP service: inactive`, а
`systemctl status systemd-timesyncd` отвечает
`Unit systemd-timesyncd.service could not be found`.

```bash
dpkg -l systemd-timesyncd | tail -1            # ожидаемо: "ii  systemd-timesyncd ..."
sudo apt-get install --no-install-recommends -y systemd-timesyncd      # если пакета нет
sudo systemctl enable --now systemd-timesyncd
timedatectl status
```

Синхронизация подхватывается за ~5–30 с (зависит от RTT до сервера). Если
`System clock synchronized: no` остаётся — `systemctl status systemd-timesyncd`
покажет последнюю попытку и сервер; частая причина — недоступен UDP/123 наружу.

Чтобы ноды брали время из LAN, а не из интернета, укажите роутер
(`192.168.88.1`) в `/etc/systemd/timesyncd.conf`:

```ini
[Time]
NTP=192.168.88.1
FallbackNTP=0.debian.pool.ntp.org 1.debian.pool.ntp.org
```

затем `sudo systemctl restart systemd-timesyncd`. На MikroTik NTP-сервер по
умолчанию выключен (`/system ntp server set enabled=yes`) — в `mikrotik/*.rsc`
этого пока нет, это отдельная задача.

## 2. Swap, модули ядра и sysctl

Выключить swap сейчас и навсегда (при установке с LVM swap-раздел прописан в
`/etc/fstab` — одного `swapoff` до перезагрузки мало):

```bash
sudo swapoff -a
sudo cp -n /etc/fstab /etc/fstab.bak
sudo sed -i -E 's|^([^#].*[[:space:]]swap[[:space:]].*)$|# \1|' /etc/fstab
```

`overlay` — драйвер overlayfs для containerd (в ядре Debian он есть, грузим
явно — этого ждут проверки kubeadm). `br_netfilter` нужен, чтобы трафик,
проходящий через linux-бридж, попадал в правила iptables.

```bash
cat <<'EOF' | sudo tee /etc/modules-load.d/k8s.conf
overlay
br_netfilter
EOF

sudo modprobe overlay
sudo modprobe br_netfilter
```

`net.ipv4.ip_forward=1` обязателен: без него Pod-трафик не выйдет за пределы
ноды. `bridge-nf-call-*` дополняют `br_netfilter`.

```bash
cat <<'EOF' | sudo tee /etc/sysctl.d/k8s.conf
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF

sudo sysctl --system
```

Проверка:

```bash
swapon --show                                    # пусто
free -h | grep -i swap                           # Swap: 0B
lsmod | grep -E '^(overlay|br_netfilter)'        # оба модуля
sysctl net.ipv4.ip_forward net.bridge.bridge-nf-call-iptables
```

Ожидаемо: swap `0B`, оба модуля загружены, `net.ipv4.ip_forward = 1`,
`net.bridge.bridge-nf-call-iptables = 1`.

## 3. containerd

Подключаем репозиторий Docker (deb822-формат, актуальный для Debian 13):

```bash
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc

sudo tee /etc/apt/sources.list.d/docker.sources >/dev/null <<'EOF'
Types: deb
URIs: https://download.docker.com/linux/debian
Suites: trixie
Components: stable
Architectures: amd64
Signed-By: /etc/apt/keyrings/docker.asc
EOF

sudo apt-get update
```

Ставим ровно одну версию и фиксируем её (`~` в версии — часть имени пакета):

```bash
sudo apt-get install -y containerd.io=2.4.2-4~debian.13~trixie
sudo apt-mark hold containerd.io
```

Конфиг генерируем из дефолтов самого containerd, а не правим файл из пакета:
так гарантированно включён CRI-плагин и формат совпадает с версией бинарника
(для 2.4.x `containerd config default` печатает `version = 4`).

```bash
sudo mkdir -p /etc/containerd
containerd config default | sudo tee /etc/containerd/config.toml >/dev/null
sudo sed -i -E 's|^([[:space:]]*)SystemdCgroup[[:space:]]*=[[:space:]]*false[[:space:]]*$|\1SystemdCgroup = true|' /etc/containerd/config.toml
```

Почему `SystemdCgroup = true`: kubelet (kubeadm по умолчанию) и containerd
должны использовать **один** cgroup-драйвер (`systemd`) — иначе нарушается
«single-writer» правило cgroup v2 и поды не стартуют.

Песочницу (`pause`) не трогаем: в containerd 2.4 дефолт —
`registry.k8s.io/pause:3.10.2`, ровно та же версия, что у kubeadm 1.36.

```bash
sudo systemctl enable containerd
sudo systemctl restart containerd
```

Проверка:

```bash
containerd --version                                  # .../containerd/v2 2.4.2
sudo systemctl is-active containerd                        # active
grep -n 'SystemdCgroup' /etc/containerd/config.toml   # SystemdCgroup = true
```

## 4. kubeadm, kubelet, kubectl, cri-tools

Репозиторий `pkgs.k8s.io` — отдельный на каждый минор, поэтому `v1.36` в URL
и в версии пакетов должны совпадать:

```bash
sudo mkdir -p -m 755 /etc/apt/keyrings
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.36/deb/Release.key \
  | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg

echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.36/deb/ /' \
  | sudo tee /etc/apt/sources.list.d/kubernetes.list

sudo apt-get update
sudo apt-get install --no-install-recommends -y \
  kubelet=1.36.7-1.1 kubeadm=1.36.7-1.1 kubectl=1.36.7-1.1 cri-tools=1.36.0-1.1
sudo apt-mark hold kubelet kubeadm kubectl cri-tools
```

- `kubelet` тянет за собой `kubernetes-cni` (бинарники CNI в `/opt/cni/bin`) —
  отдельно их ставить не нужно, Cilium всё равно подставит свою конфигурацию.
- `cri-tools` (`crictl`) — только для диагностики ноды: контейнеры, образы,
  логи песочницы, когда `kubectl` ещё не работает.
- `apt-mark hold` — kubeadm/kubelet обновляются «через `kubeadm upgrade`», а не
  «когда захотел apt»; иначе получите kubelet новее control-plane и
  version skew.

`crictl` без конфига ругается на неоднозначный endpoint — задаём явно:

```bash
cat <<'EOF' | sudo tee /etc/crictl.yaml
runtime-endpoint: unix:///run/containerd/containerd.sock
image-endpoint: unix:///run/containerd/containerd.sock
timeout: 10
debug: false
EOF
```

Включаем kubelet в автозапуск (стартовать его будет `kubeadm init`; до init он
будет в crashloop — это нормально):

```bash
sudo systemctl enable kubelet
```

## 5. Проверка перед init

Выполните на каждой ноде — все пункты должны совпасть, иначе `kubeadm init`
упадёт на preflight:

| Проверка | Команда | Ожидаемо |
| --- | --- | --- |
| Версии пакетов | `kubeadm version -o short; kubelet --version; kubectl version --client` | `v1.36.7` везде |
| Swap выключен | `swapon --show` | пустой вывод |
| Модули | `lsmod \| grep -E '^(overlay\|br_netfilter)'` | обе строки |
| sysctl | `sysctl net.ipv4.ip_forward` | `1` |
| cgroup | `stat -fc %T /sys/fs/cgroup` | `cgroup2fs` |
| hostname резолвится | `getent hosts "$(hostname)"` | строка с IP ноды (`.11`/`.12`, для `nuc3` — `.13`) |
| containerd живой | `systemctl is-active containerd` | `active` |
| CRI отвечает | `sudo crictl version` | `RuntimeName: containerd`, `RuntimeVersion: 2.4.2` |
| cgroup-драйвер | `grep SystemdCgroup /etc/containerd/config.toml` | `SystemdCgroup = true` |

Если `getent hosts "$(hostname)"` ничего не вернул — добавьте строку в
`/etc/hosts` (уникальность имени между нодами обязательна):

```bash
grep -q ' nuc1' /etc/hosts || \
  echo '192.168.88.11 nuc1' | sudo tee -a /etc/hosts   # nuc2: .12 nuc2, nuc3: .13 nuc3
```

Последняя проверка — доступность реестра и работоспособность CRI: kubeadm
скачает образы control-plane через containerd.

```bash
sudo kubeadm config images pull
```

Ожидаемо: `registry.k8s.io/kube-apiserver:v1.36.7`,
`kube-controller-manager`, `kube-scheduler`, `etcd`, `coredns`, `pause:3.10.2`
без ошибок `connection refused`/`TLS`.

## 6. Что дальше

Ноды готовы, но кластера ещё нет. Следующий шаг — Фаза 2 в
[`plan.md`](plan.md): kube-vip (VIP `192.168.88.2`) и `kubeadm init` на `nuc1`:

```bash
sudo kubeadm init \
  --pod-network-cidr=10.42.0.0/16 \
  --service-cidr=10.96.0.0/12 \
  --control-plane-endpoint=192.168.88.2:6443 \
  --upload-certs \
  --skip-phases=addon/kube-proxy
```

- `--skip-phases=addon/kube-proxy` — kube-proxy не нужен: Cilium ставится с
  `kubeProxyReplacement=true` (см.
  [`../k8s/cilium/values.yaml`](../k8s/cilium/values.yaml)). Без этого флага
  kube-proxy и Cilium будут конфликтовать за iptables/nftables.
- `--control-plane-endpoint=192.168.88.2:6443` — VIP, который держит kube-vip
  (ARP + leader election). Манифест [`../k8s/kube-vip/kube-vip.yaml`](../k8s/kube-vip/kube-vip.yaml)
  копируется в `/etc/kubernetes/manifests/` **до** `init` (с рабочей машины,
  из корня репозитория):

  ```bash
  scp k8s/kube-vip/kube-vip.yaml 192.168.88.11:/tmp/
  ssh 192.168.88.11 \
    'sudo mkdir -p /etc/kubernetes/manifests && \
     sudo cp /tmp/kube-vip.yaml /etc/kubernetes/manifests/'
  ```

  Перед копированием проверьте в манифесте `vip_interface` (`ip -br link`; на
  NUC8i5BEK2 обычно `enp0s31f6`). Порядок шагов, join-ноды и проверка VIP —
  [`../k8s/kube-vip/README.md`](../k8s/kube-vip/README.md).

  > Ноды, установленные по [`../packer/preseed/README.md`](../packer/preseed/README.md),
  > этот шаг не требуют: манифест с уже подставленным `vip_interface`
  > (интерфейс default route) кладёт `nuc-kube-vip` автоматически. Там же
  > `nuc-bootstrap` на `nuc1` сам выполняет `kubeadm init`, а `nuc-stack` —
  > Gateway API → Cilium (+ LB IPAM/BGP) → TopoLVM; join-команда для
  > `nuc2`/`nuc3` сохраняется на `nuc1` в
  > `/var/lib/nuc-bootstrap/control-plane-join.sh`.

## Диагностика

| Симптом | Причина и решение |
| --- | --- |
| `kubeadm init`: `[ERROR Swap]: running with swap on is not supported` | swap вернулся после перезагрузки — шаг 2, проверьте `/etc/fstab` |
| `[ERROR FileContent--proc-sys-net-bridge-bridge-nf-call-iptables]` | не загружен `br_netfilter` или не применён `sysctl --system` |
| `[ERROR CRI]: container runtime is not running` | containerd не стартовал (`journalctl -u containerd -e`) или в конфиге `disabled_plugins` — перегенерируйте `containerd config default` |
| `crictl`: `connect: connection refused` | неверный endpoint в `/etc/crictl.yaml` либо containerd лежит |
| Поды в `ContainerCreating`, `describe` → `failed to get sandbox image` | containerd не тянет `pause` — проверьте DNS/прокси и `kubeadm config images pull` |
| `apt-get install kubelet=...` → `Version '...' was not found` | в `kubernetes.list` другой минор (`v1.34` и т.п.) или не сделан `apt-get update` |
| kubelet: `kubelet cgroup driver: "cgroupfs" is different from docker cgroup driver: "systemd"` | `SystemdCgroup` в containerd не включён (шаг 3) |
| `apt upgrade` хочет обновить kubelet | так и должно быть: пакеты на `hold`, обновление — только через `kubeadm upgrade` |
| `systemctl status systemd-timesyncd` → `Unit systemd-timesyncd.service could not be found` | пакет не установлен (в Debian он отдельный от `systemd`) — `sudo apt-get install -y systemd-timesyncd && sudo systemctl enable --now systemd-timesyncd` |
| `timedatectl` → `Failed to connect to system scope bus via local transport: No such file or directory` | команда выполнена не в системе с systemd (контейнер, chroot, загрузка с `init=/bin/bash`): на ноде проверьте `ps -p 1 -o comm=`; время сравнивайте `date -u +%s` на обеих нодах |

## Откат

Если нода готовится заново (кластер сбрасывается, ОС остаётся):

```bash
sudo kubeadm reset -f
sudo apt-mark unhold kubelet kubeadm kubectl cri-tools containerd.io
sudo apt-get purge -y kubelet kubeadm kubectl cri-tools containerd.io
sudo rm -rf /etc/kubernetes /var/lib/kubelet /var/lib/etcd /etc/cni/net.d /opt/cni/bin
sudo rm -f /etc/containerd/config.toml /etc/crictl.yaml \
  /etc/apt/sources.list.d/kubernetes.list /etc/apt/sources.list.d/docker.sources \
  /etc/apt/keyrings/kubernetes-apt-keyring.gpg /etc/apt/keyrings/docker.asc
```

Swap обратно включается раскомментированием строки в `/etc/fstab` (бэкап —
`/etc/fstab.bak`) и `sudo swapon -a`; для ноды Kubernetes это не требуется.

# images/onprem — установка ноды с DVD-1 и preseed (без Packer)

Загрузочный носитель для закрытого контура: официальный
`debian-13.8.0-amd64-DVD-1.iso` перепаковывается с preseed-автоответами, ставит
Debian 13.8 на NUC без вопросов и без сети. Сторонние пакеты (`containerd.io`,
kubeadm/kubelet/kubectl/cri-tools/kubernetes-cni, conntrack), образы из
[`../common/images.list`](../common/images.list), helm, чарты Cilium/TopoLVM,
values, CRD Gateway API, манифесты PriorityClass и шаблон kube-vip встраиваются в
ISO в каталог `/offline` и забираются установщиком с `/cdrom` — достаточно одного
`dd` на флешку.

Отличие от [`../cloud/README.md`](../cloud/README.md): там диск ноды готовится
заранее (cloud-образ + Packer, `dd` готового raw); здесь ОС ставит штатный
установщик Debian, а k8s-слой добавляется в конце установки. На первой ноде
(`nuc1`) `nuc-bootstrap` выполняет `kubeadm init`, затем `nuc-stack` ставит
Gateway API → Cilium (+ LB IPAM/BGP) → TopoLVM и при числе нод ≤ 3 снимает taint
control-plane. VG `nuc-vg`, thin-pool `topolvm_thinpool` и образы в containerd
создаются автоматически.

> Почему DVD-1, а не netinst: у `netinst` нет базовых `.deb`, без зеркала
> `debootstrap` не соберёт систему. DVD-1 самодостаточен
> (`apt-setup/use_mirror=false`).

| Файл | Назначение |
| --- | --- |
| `preseed.cfg` | автоответы d-i: сеть выключена, LVM-разметка (ESP + VG `nuc-vg`; LV `/`, `/var/lib/containerd`, `/var/log`; остаток VG свободен), пользователь `user` в `sudo`, задачи `standard, ssh-server`, `pkgsel/include` (в т.ч. `chrony`), `use_mirror=false`, `late_command` |
| `late-command.sh` | выполняется в chroot: пакеты из локальных `.deb`, `SystemdCgroup`, `certs.d`, helm/чарты/CRD в `/opt/offline`, values Cilium/TopoLVM, шаблон kube-vip и PriorityClass, chrony, systemd-networkd, swap off, `sources.list` (mirror.yandex.ru), юниты `nuc-firstboot` + `nuc-import-images` + `nuc-kube-vip` + `nuc-priority-classes` + `nuc-bootstrap` + `nuc-stack` |
| `build.sh` | кэш DVD-1 (пин SHA-256), подготовка extras, распаковка ISO, правка isolinux/GRUB, перепаковка isohybrid ISO через `xorriso` |
| `write-flash.sh` | запись ISO на флешку (macOS, только `dd`) |
| `firstboot-storage.sh` | `/usr/local/sbin/nuc-firstboot`: thin-pool `topolvm_thinpool` в существующей VG `nuc-vg` |
| `firstboot-import.sh` | `/usr/local/sbin/nuc-import-images`: импорт образов из `images.list` в containerd + алиасы digest + проверка |
| `kube-vip-setup.sh` | `/usr/local/sbin/nuc-kube-vip`: static pod VIP, `vip_interface` из default route |
| `priority-classes-setup.sh` | `/usr/local/sbin/nuc-priority-classes`: `PriorityClass` + ограничения `high-priority` после init |
| `node-bootstrap.sh` | `/usr/local/sbin/nuc-bootstrap`: `kubeadm init` на `nuc1`, join-команда в `/var/lib/nuc-bootstrap/control-plane-join.sh` |
| `stack-setup.sh` | `/usr/local/sbin/nuc-stack`: CRD Gateway API → Cilium (+ LB IPAM/BGP) → TopoLVM, снятие taint при ≤ 3 нодах |
| `wifi-setup.sh` | `/usr/local/sbin/nuc-wifi`: интерактивная настройка Wi-Fi (скан, SSID/пароль → `wpa_supplicant` + DHCP) |
| `private-net-setup.sh` | `/usr/local/sbin/nuc-private-net`: приватная сеть кластера `10.10.200.0/24` на `eno1` (статика, без DHCP/шлюза/DNS, `IPv4Forwarding=yes`, `--node-ip` в `/etc/default/kubelet`) |

## Схема

```
флешка (≥ 8 GB, один `dd`):
  ISO9660 (BIOS isolinux + UEFI GRUB) — перепакованный DVD-1
    preseed/preseed.cfg, preseed/late-command.sh, preseed/scripts/*
    (к строке ядра добавлен preseed/file=/cdrom/preseed/preseed.cfg)
    offline/                    ← extras всегда внутри ISO
      debs/      containerd.io, kubelet, kubeadm, kubectl, cri-tools, cni,
                 conntrack (+libs)
      images/    тарболы из ../common/images.list (crane pull amd64)
      images.list
      helm/      helm-v3.22.1-linux-amd64.tar.gz
      charts/    cilium-1.20.5.tgz, topolvm-17.4.0.tgz
      gateway-api/standard-install.yaml   ← CRD Gateway API v1.6.3
      kube-vip/kube-vip.yaml              ← шаблон static pod VIP 192.168.88.2
      priority-classes/*.yaml             ← PriorityClass + защита high-priority
      cilium/values.yaml + LB IPAM/BGP    ← значения и манифесты Cilium
      topolvm/values.yaml                 ← значения TopoLVM
```

Установка и первый старт:

```
меню -> Install (preseed) -> d-i ставит базу с DVD
     -> late_command: /cdrom/offline -> /target/var/lib/nuc-offline
     -> in-target late-command.sh: dpkg .deb, helm/чарты/CRD, values,
        chrony, sources.list, юниты nuc-*
установщик: LVM VG `nuc-vg`; три LV фикс. размера:
            / (20 GiB), /var/lib/containerd (40 GiB), /var/log (10 GiB);
            остаток VG — свободные экстенты
первый старт: nuc-firstboot -> thin-pool topolvm_thinpool из остатка VG;
              nuc-import-images -> образы в containerd;
              nuc-kube-vip -> /etc/kubernetes/manifests/kube-vip.yaml;
              nuc-bootstrap -> на nuc1 ждёт сеть/hostname, выполняет kubeadm init;
              nuc-stack -> Gateway API -> Cilium (+ LB IPAM/BGP) -> TopoLVM;
              nuc-priority-classes -> PriorityClass + ограничения
```

## Разметка диска

Установщик создаёт PV на всём диске, VG `nuc-vg` и три LV **фиксированного**
размера; остальные экстенты VG остаются свободными — их отдаёт thin-pool TopoLVM
`nuc-firstboot` (~3% VFree остаётся резервом).

| LV (`lv_name`) | Монтируется в | Размер (по умолчанию) | Параметр | Зачем |
| --- | --- | --- | --- | --- |
| `root` | `/` | 20 GiB (`20480`) | `ROOT_SIZE_MB` | ОС, `/var/lib/kubelet` |
| `containerd` | `/var/lib/containerd` | 40 GiB (`40960`) | `CONTAINERD_SIZE_MB` | образы и снапшоты containerd |
| `logs` | `/var/log` | 10 GiB (`10240`) | `LOG_SIZE_MB` | журналы |
| `topolvm_thinpool` | — (thin-pool) | весь остаток VG минус ~3% | `VGFREE_RESERVE_PCT` | тома TopoLVM |

> `guided_size` в `preseed.cfg` — не «размер корня», а сумма размеров всех трёх LV
> (`ROOT + CONTAINERD + LOG`, считает `build.sh`). Меньше суммы — установка падает
> (`partman-auto-lvm/small_guided_size`); больше/равно свободному месту VG —
> последний LV забирает всё (`use_all`).

Нужен диск ≥ ~80 GiB (`MIN_DISK_SIZE_MB = 81920`). Диск **выбирается вручную**:
`partman/early_command` отбирает не-USB диски нужного размера и показывает штатный
вопрос d-i «Выбор диска для разметки»; выбранный диск попадает в
`partman-auto/disk` и `grub-installer/bootdev`. Если подходящий диск один — он
выбирается без вопроса; если таких нет — установка останавливается до разметки.

## Предварительные требования

1. Сборщик (macOS/Linux) и инструменты:

   ```bash
   brew install xorriso crane        # + curl/shasum/python3 — штатные
   ```

2. **Интернет на сборщике** — только для `build.sh`: `mirror.yandex.ru`
   (`debian-cd`, `debian`), `download.docker.com`, `pkgs.k8s.io`, `get.helm.sh`,
   `helm.cilium.io`, `github.com`, `registry.k8s.io`, `quay.io`, `ghcr.io`,
   `docker.io`.
3. **~6 GiB** свободного места: DVD-1 3.7 GiB + распакованное дерево ≈4 GiB +
   extras ≈0.9 GiB + готовый ISO 3.7 GiB. Образы и чарты переиспользуются из
   общего `cache/http` (`USE_CACHE=1`).
4. **Флешка ≥ 8 GB** (DVD 3.7 GiB + extras 0.9 GiB + запас); её содержимое
   уничтожается.
5. Пины версий должны существовать в репозиториях: containerd.io 2.4.2,
   Kubernetes 1.36.8, cri-tools 1.36.0, Cilium 1.20.5, TopoLVM 17.4.0,
   Gateway API 1.6.3 — см. [`../common/images.list`](../common/images.list) и
   [`../../docs/bootstrap-nodes.md`](../../docs/bootstrap-nodes.md).

## Установка

### 1. Собрать ISO

```bash
images/onprem/build.sh
```

`build.sh`:

1. качает `debian-13.8.0-amd64-DVD-1.iso` в `cache/iso/` с докачкой при обрыве
   (`curl -C -` + `--retry`) и сверяет SHA-256 с официальным `SHA256SUMS`
   (`mirror.yandex.ru/debian-cd/current/amd64/iso-dvd`). Версию файла фиксирует
   `DVD_FILE`; хеш можно задать вручную `DVD_SHA256=...`;
2. готовит `assets/offline/`: `.deb` (containerd.io 2.4.2, Kubernetes 1.36.8,
   cri-tools 1.36.0, kubernetes-cni, `conntrack` с зависимостями — их нет на
   DVD-1), образы `images.list` (`crane pull --platform linux/amd64`), helm,
   чарты, CRD Gateway API, шаблон kube-vip, манифесты PriorityClass, values
   Cilium и TopoLVM;
3. распаковывает ISO (`xorriso -osirrox`), добавляет `preseed/`, встраивает
   extras в `/offline`, прописывает `preseed/file=/cdrom/preseed/preseed.cfg` во
   **все** обычные пункты `isolinux/*.cfg` (BIOS) и `boot/grub/grub.cfg` (UEFI),
   включает авто-старт меню;
4. перепаковывает **гибридный** ISO (BIOS + UEFI) через `xorriso -as mkisofs` с
   `-isohybrid-mbr` (MBR-код — первые 432 байта исходного DVD).

Результат: `images/onprem/output/debian-13.8.0-amd64-DVD-1-preseed.iso`.

Быстрый smoke без extras (проверка перепаковки):

```bash
NO_EXTRAS=1 SRC_ISO="$PWD/cache/iso/debian-13.8.0-amd64-netinst.iso" images/onprem/build.sh
```

> `SRC_ISO` должен быть абсолютным: `build.sh` делает `cd` в свой каталог, и
> относительный путь будет искаться от `images/onprem`.

### 2. Записать на флешку

```bash
cd images/onprem
diskutil list external physical           # найти /dev/diskN флешки
DISK=/dev/disk4 YES=1 ./write-flash.sh
```

`write-flash.sh` пишет ISO на весь диск (`dd`), extras уже внутри — второй раздел
не создаётся.

### 3. Установить на NUC

1. BIOS (F2): UEFI, `Secure Boot` = Disabled, `VT-x/VT-d` = Enabled,
   `Fast Boot` = Disabled.
2. F10 → флешка (UEFI) → меню → `Install`.
3. Установка идёт без вопросов: сетевой шаг пропущен (`netcfg/enable=false`),
   разметка LVM (VG `nuc-vg`, LV 20/40/10 GiB, swap не создаётся), пользователь
   `user` с placeholder-паролем, задачи `standard` + `ssh-server`, extras из
   `/cdrom/offline`, GRUB на системный диск. Диск для установки выбирается один
   раз — вопросом d-i (см. «Разметка диска»).
4. После перезагрузки всё выполняется автоматически (см. следующий раздел).
   Смените placeholder-пароли: `passwd` и `sudo passwd root`.


## Что происходит после установки

### Wi-Fi

Uplink нод — Wi-Fi (`wlp0s20f3`/`wlo1`), SSID/пароль — секрет, в preseed и git их
нет, поэтому инсталлятор Wi-Fi не настраивает. На консоли ноды при первом входе
срабатывает мастер (`/etc/profile.d/zz-nuc-wifi.sh`), если default route нет.

```bash
sudo nuc-wifi                                       # интерфейс, скан, SSID, пароль
sudo nuc-wifi --list                                # список сетей
sudo nuc-wifi --ssid Home --password 'secret' --iface wlp0s20f3
sudo nuc-wifi --forget                              # удалить профили
```

Под капотом: `wpa_passphrase` → `/etc/wpa_supplicant/wpa_supplicant-<iface>.conf`
(0600), `wpa_supplicant@<iface>.service`, DHCP через `10-dhcp-uplink.network`
(шаблон `wl*`). После подключения `nuc-wifi` вызывает `nuc-kube-vip`.

### Приватная сеть кластера (`eno1`)

Проводной интерфейс `eno1` используется для внутренней сети кластера
`10.10.200.0/24` (`nuc1` `.11`, `nuc2` `.12`, `nuc3` `.13`): статика без
DHCP/шлюза/DNS, `IPv4Forwarding=yes` (поды ходят к InternalIP других нод); Wi-Fi остаётся единственным uplink (LAN, VIP,
BGP, LB-IP). В образе лежит `/usr/local/sbin/nuc-private-net`, но автоматически
он не запускается — адрес зависит от hostname:

```bash
sudo nuc-private-net                 # после nuc-setup (hostname nuc1/nuc2/nuc3)
sudo nuc-private-net --ip 10.10.200.11 --iface eno1
```

Полный порядок миграции/подключения нод — [`../../k8s/private-network/README.md`](../../k8s/private-network/README.md).

### Юниты первого старта

| Юнит | Что делает | Флаг завершения |
| --- | --- | --- |
| `nuc-firstboot` | thin-pool `topolvm_thinpool` из свободных экстентов VG `nuc-vg`, SSH host keys | `/var/lib/nuc-firstboot.done` |
| `nuc-import-images` | импорт образов из `/var/lib/nuc-offline/images`, алиасы digest, проверка | `/var/lib/nuc-offline/.imported` |
| `nuc-kube-vip` | `vip_interface` из default route → `/etc/kubernetes/manifests/kube-vip.yaml` | наличие манифеста |
| `nuc-priority-classes` | `PriorityClass` + `ResourceQuota`/`ValidatingAdmissionPolicy` | `/var/lib/nuc-priority.done` |
| `nuc-bootstrap` | на `nuc1` hostname через `nuc-setup` + `kubeadm init` | `/var/lib/nuc-bootstrap.done` |
| `nuc-stack` | CRD Gateway API → Cilium → LB IPAM/BGP → TopoLVM; taint снимается при ≤ 3 нодах | `/var/lib/nuc-stack.done` |

Юниты, зависящие от сети (`nuc-kube-vip`, `nuc-bootstrap`, `nuc-stack`,
`nuc-priority-classes`), повторяют попытку каждые 30 с, пока нет default route или
`admin.conf`. Повторный запуск вручную идемпотентен:

```bash
sudo rm -f /var/lib/nuc-stack.done && sudo nuc-stack
sudo rm -f /var/lib/nuc-bootstrap.done && sudo nuc-bootstrap   # только nuc1
sudo nuc-kube-vip && sudo systemctl restart kubelet            # после смены uplink
```

`kubeadm init` (выполняет `nuc-bootstrap` на `nuc1`):

```bash
kubeadm init \
  --pod-network-cidr=10.42.0.0/16 \
  --service-cidr=10.96.0.0/12 \
  --control-plane-endpoint=192.168.88.2:6443 \
  --upload-certs \
  --skip-phases=addon/kube-proxy
```

kubeconfig копируется в `/home/user/.kube/config`, join-команда — в
`/var/lib/nuc-bootstrap/control-plane-join.sh` (root, 0600: внутри bootstrap-token
и certificate-key, в git не попадает).

### Join `nuc2`/`nuc3`

Автоматический join не выполняется: токен и certificate-key — секреты.

```bash
# на nuc1
sudo cat /var/lib/nuc-bootstrap/control-plane-join.sh

# на nuc2/nuc3 — выполнить выведенную команду
sudo kubeadm join 192.168.88.2:6443 --token ... \
  --discovery-token-ca-cert-hash sha256:... \
  --control-plane --certificate-key ...
```

Если токен/ключ истекли, на `nuc1`:

```bash
sudo kubeadm token create --print-join-command          # token (24 ч)
sudo kubeadm init phase upload-certs --upload-certs     # certificate-key (2 ч)
```

Порядок ввода ноды — [`../../docs/add-nodes.md`](../../docs/add-nodes.md).


## Проверка

### ISO

```bash
cd images/onprem
qemu-img info output/debian-13.8.0-amd64-DVD-1-preseed.iso
xorriso -indev output/debian-13.8.0-amd64-DVD-1-preseed.iso -report_el_torito as_mkisofs
xorriso -indev output/debian-13.8.0-amd64-DVD-1-preseed.iso -find /preseed -exec lsdl
xorriso -osirrox on -indev output/debian-13.8.0-amd64-DVD-1-preseed.iso \
  -cat /preseed/preseed.cfg | grep -E 'chrony|pkgsel/include'
```

Ожидаемо: `format: raw`; в El Torito **две** записи — `isolinux/isolinux.bin` (BIOS)
и `boot/grub/efi.img` (UEFI); в дереве `preseed/preseed.cfg`,
`preseed/late-command.sh`, `preseed/scripts/*.sh`; в `pkgsel/include` есть
`chrony` и нет `systemd-timesyncd`.

### Нода

```bash
# первый старт
sudo journalctl -u nuc-firstboot -b --no-pager | tail
sudo vgs; sudo lvs                                  # nuc-vg + topolvm_thinpool
sudo journalctl -u nuc-import-images -b | tail
sudo crictl images | wc -l                          # 14 строк: 13 образов + заголовок

# время и репозитории
chronyc sources -v                                  # ^*192.168.88.1
cat /etc/apt/sources.list                           # три строки mirror.yandex.ru
ls /etc/apt/sources.list.d/                         # docker.sources, kubernetes.list

# kube-vip и кластер
grep -A1 'name: vip_interface' /etc/kubernetes/manifests/kube-vip.yaml
ls -l /var/lib/nuc-bootstrap.done /var/lib/nuc-stack.done
kubectl get nodes -o wide
kubectl get gatewayclass cilium
kubectl get ciliumloadbalancerippools,ciliumbgpclusterconfigs
kubectl -n topolvm-system get pods -o wide
kubectl get nodes -o custom-columns=NAME:.metadata.name,TAINTS:.spec.taints --no-headers
```

Ожидаемо: thin-pool создан, образы импортированы, `vip_interface` совпадает с
`ip -o -4 route show default`; после `kubeadm init` есть флаги
`/var/lib/nuc-bootstrap.done` и `/var/lib/nuc-stack.done`, нода `Ready`,
`GatewayClass cilium` принят, `ds/cilium` раскатан, `lvmd`/`topolvm-node` в
`Running`, в `TAINTS` пусто (1–3 ноды).

### Ручной fallback без юнитов

Если автоустановка стека не сработала (например, нет default route), порядок
ручной: `kubeadm init` → kubeconfig → CRD Gateway API → Cilium → LB IPAM/BGP →
TopoLVM. Команды — в [`../../docs/plan.md`](../../docs/plan.md) (Фазы 2–4), чарты и
values лежат на ноде в `/opt/offline`:

```bash
kubectl apply --server-side -f /opt/offline/gateway-api/standard-install.yaml
helm upgrade --install cilium /opt/offline/charts/cilium-1.20.5.tgz \
  -n kube-system -f /opt/offline/cilium/values.yaml
kubectl apply -f /opt/offline/cilium/lb-ipam-pool.yaml
kubectl apply -f /opt/offline/cilium/bgp-cluster-config.yaml
kubectl apply -f /opt/offline/cilium/bgp-peer-config.yaml
kubectl apply -f /opt/offline/cilium/bgp-advertisement.yaml
kubectl apply -f /opt/offline/cilium/l2-announcement-policy.yaml
helm upgrade --install topolvm /opt/offline/charts/topolvm-17.4.0.tgz \
  -n topolvm-system --create-namespace -f /opt/offline/topolvm/values.yaml
```


## Полезные параметры `build.sh`

| Переменная | По умолчанию | Назначение |
| --- | --- | --- |
| `ROOT_SIZE_MB` / `CONTAINERD_SIZE_MB` / `LOG_SIZE_MB` | `20480` / `40960` / `10240` | размеры LV `/`, `/var/lib/containerd`, `/var/log` |
| `MIN_FREE_MB` | `10240` | минимум свободных экстентов VG под thin-pool (влияет на `MIN_DISK_SIZE_MB`) |
| `MIN_DISK_SIZE_MB` | `81920` | порог `partman/early_command`: не-USB диск не меньше (MiB) |
| `DVD_FILE` / `DVD_SHA256` | `debian-13.8.0-amd64-DVD-1.iso` / из `SHA256SUMS` | исходный ISO и его хеш |
| `SRC_ISO` | `cache/iso/debian-13.8.0-amd64-DVD-1.iso` | другой исходный ISO (netinst для smoke) |
| `NO_EXTRAS` | `0` | `1` — не готовить и не встраивать extras |
| `USE_CACHE` | `1` | брать образы/чарты из `cache/http`, если есть |
| `K8S_VERSION` | `v1.36.8` | версия k8s в именах `.deb` |
| `GATEWAY_API_VERSION` | `1.6.3` | версия CRD Gateway API (совместима с Cilium 1.20) |
| `USER_PASSWORD` | `packer` | placeholder-пароль `user` (менять при первом входе) |
| `TIMEZONE` / `NTP_SERVER` | `Europe/Moscow` / `192.168.88.1` | `/etc/timezone` и `server` в `chrony.conf` |
| `NODE_LIMIT` | `3` | порог снятия taint control-plane в `nuc-stack` (env при ручном запуске `sudo nuc-stack`) |

## Диагностика

| Симптом | Причина и решение |
| --- | --- |
| `partman`: «нет не-USB диска размером >= N MiB» | диск меньше `MIN_DISK_SIZE_MB` или подключён по USB — задайте порог под свои размеры |
| после установки `df` показывает только `/` | рецепт `nuc` не подхватился (смотрите лог установщика) либо диск меньше рецепта |
| после установки активен swap | `sudo swapoff -a` + удалить swap-строки из `/etc/fstab`; в этом preseed swap не создаётся, `late-command.sh` маскирует `swap.target` |
| `nuc-wifi`: «Wi-Fi интерфейс не найден» | нет модуля/прошивки: `dmesg \| grep -i iwlwifi`, `rfkill list`, пакет `firmware-iwlwifi` |
| Wi-Fi не подключается | `journalctl -u wpa_supplicant@<iface> -b`; скрытую сеть вводите SSID строкой |
| `nuc-kube-vip`: `could not get link for interface ...` | в манифесте чужой интерфейс: `sudo nuc-kube-vip && sudo systemctl restart kubelet`, сверьте с `ip -br link` |
| `cilium-operator`: `Required GatewayAPI resources are not found` | не применены CRD Gateway API: `kubectl apply --server-side -f /opt/offline/gateway-api/standard-install.yaml` **до** чарта, затем рестарт `cilium-operator`/`cilium` |
| после `kubeadm init` нода `NotReady` | нормально: kube-proxy пропущен (`--skip-phases=addon/kube-proxy`), CNI ещё не установлен; Cilium ставит `nuc-stack` |
| `helm repo add ...`: `not a valid chart repository` | закрытый контур: ставьте чарт из `/opt/offline/charts/*.tgz` |
| `cilium`: `Unable to contact k8s api-server` | не поднялся VIP: `curl -k https://192.168.88.2:6443/livez`, `sudo nuc-kube-vip && sudo systemctl restart kubelet` |
| `lvmd`: `Thin pool not found` | `sudo lvs nuc-vg`; пул создаётся `nuc-firstboot`, при нехватке места — `sudo lvcreate --type thin-pool -n topolvm_thinpool --extents 100%FREE nuc-vg` |
| VG называется иначе (`nuc1-vg`) | `lvmd` ищет VG `nuc-vg`: `sudo vgrename <текущее> nuc-vg` |
| `nuc-priority-classes`: «кластер ещё не инициализирован» | нормально до `kubeadm init/join`: юнит повторяет попытку через 30 с |
| нет `/opt/offline/priority-classes` | extras не встроены: пересоберите `./build.sh`, проверьте `xorriso -indev output/*.iso -find /offline` |
| `chronyc sources -v`: `^?` у всех источников | NTP-сервер на MikroTik не включён: импортируйте [`../../mikrotik/ntp.rsc`](../../mikrotik/ntp.rsc) |
| `apt update`: `Could not resolve mirror.yandex.ru` | закрытый контур: репозитории нужны только при наличии сети; установка и работа кластера от них не зависят |

## Удаление

```bash
cd images/onprem
rm -rf build output assets            # артефакты сборки (в .gitignore)

# исходный DVD-1 (общий кэш, нужен и другим сборкам)
rm -f ../../cache/iso/debian-13.8.0-amd64-DVD-1.iso
```

На ноде «удаление» — только переустановка (флешка или `dd` образа из
[`../cloud/README.md`](../cloud/README.md)).


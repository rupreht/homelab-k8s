# Preseed-установка ноды Kubernetes с DVD-1 — офлайн, с preseed и extras на флешке

Загрузочный носитель для **закрытого контура**: официальный
`debian-13.8.0-amd64-DVD-1.iso` перепаковывается с preseed-автоответами и
ставит Debian 13.8 на NUC без единого вопроса и без сети. Сторонние пакеты
(`containerd.io`, kubeadm/kubelet/kubectl/cri-tools/kubernetes-cni), образы из
[`../images.list`](../images.list), helm, чарты Cilium/TopoLVM, их values,
CRD Gateway API, манифесты PriorityClass и шаблон kube-vip **встраиваются в ISO
в каталог `/offline`** (`EMBED_EXTRAS=1`, по умолчанию) и забираются
установщиком с `/cdrom`. Второй раздел не нужен — достаточно одного `dd`:
GPT Debian isohybrid нестандартный (партиция с LBA 0), и `sgdisk` его не правит.

Отличия от golden-образа ([`../README.md`](../README.md)): там нода
разворачивается `dd`-ем готового диска; здесь ОС ставится штатным установщиком
Debian, а k8s-слой добавляется в конце установки. На первой ноде (`nuc1`)
`nuc-bootstrap` автоматически выполняет `kubeadm init`, затем `nuc-stack`
ставит **Gateway API → Cilium (+ LB IPAM/BGP) → TopoLVM** и при числе нод
≤ 3 снимает taint control-plane. Итог: после `sudo nuc-wifi` нода готова без
ручных команд; VG `nuc-vg`, thin-pool `topolvm_thinpool` и образы в containerd
создаются автоматически.

> Почему DVD-1, а не netinst: у `netinst` нет базовых `.deb` (только udeb
> установщика), поэтому без зеркала `debootstrap` не соберёт систему.
> DVD-1 самодостаточен: `apt-setup/use_mirror=false`, пакеты — с диска.

## Файлы

| Файл | Назначение |
|---|---|
| `preseed.cfg` | автоответы d-i: сеть выключена, разметка LVM (ESP + VG `nuc-vg`; фиксированные LV `/`, `/var/lib/containerd`, `/var/log`; остаток VG — свободные экстенты), пользователь `user` в `sudo`, задачи `standard, ssh-server`, пакеты `curl htop net-tools bash-completion`, `use_mirror=false`, `late_command` |
| `late-command.sh` | выполняется в chroot (`in-target`): containerd/k8s из локальных `.deb`, `SystemdCgroup`, `certs.d`, helm/чарты/CRD Gateway API, values Cilium/TopoLVM, шаблон kube-vip и манифесты PriorityClass в `/opt/offline`, systemd-networkd, swap off, алиасы `ll/la/l` и `umask 022`; юниты `nuc-firstboot` + `nuc-import-images` + `nuc-kube-vip` + `nuc-priority-classes` + `nuc-bootstrap` + `nuc-stack` |
| `firstboot-storage.sh` | `/usr/local/sbin/nuc-firstboot`: при первом старте создаёт thin-pool `topolvm_thinpool` в уже существующей VG `nuc-vg` (LVM создаёт установщик) |
| `firstboot-import.sh` | `/usr/local/sbin/nuc-import-images`: импорт образов из `images.list` в containerd при первом старте + алиасы digest + проверка |
| `kube-vip-setup.sh` | `/usr/local/sbin/nuc-kube-vip`: автодеплой kube-vip static pod — определяет интерфейс по default route (`ip route show default`), подставляет его в env `vip_interface` и кладёт манифест в `/etc/kubernetes/manifests/`; юнит `nuc-kube-vip.service` + вызов из `nuc-wifi` |
| `priority-classes-setup.sh` | `/usr/local/sbin/nuc-priority-classes`: автодеплой `PriorityClass` + ограничений `high-priority` (`ResourceQuota`, `ValidatingAdmissionPolicy`) из `/opt/offline/priority-classes` после `kubeadm init/join`; юнит `nuc-priority-classes.service` |
| `node-bootstrap.sh` | `/usr/local/sbin/nuc-bootstrap`: автоматический `kubeadm init` на первой control-plane (`nuc1`, `.11`) после появления сети и hostname; сохраняет join-команду в `/var/lib/nuc-bootstrap/control-plane-join.sh`; юнит `nuc-bootstrap.service` |
| `stack-setup.sh` | `/usr/local/sbin/nuc-stack`: после `admin.conf` ставит CRD Gateway API → Cilium (+ LB IPAM/BGP) → TopoLVM из `/opt/offline`; при числе нод ≤ 3 снимает taint control-plane; юнит `nuc-stack.service` |
| `wifi-setup.sh` | `/usr/local/sbin/nuc-wifi`: интерактивная настройка Wi-Fi (скан, SSID/пароль → `wpa_supplicant` + DHCP); хук на консольный вход |
| `build.sh` | кэш DVD-1 (пин SHA-256), подготовка extras (CRD Gateway API, values Cilium/TopoLVM, LB IPAM/BGP-манифесты, шаблон kube-vip, манифесты PriorityClass), распаковка ISO, правка isolinux/GRUB, перепаковка isohybrid ISO через xorriso |
| `write-flash.sh` | запись ISO на флешку; при extras внутри ISO (авто-детект) — только `dd`; второй раздел `LABEL=OFFLINE` — лишь в режиме `EMBED_EXTRAS=0` |
| `.gitignore` | `build/`, `output/`, `assets/`, `*.iso`, `*.img`, `*.raw` |

## Схема

```
флешка (≥ 8 GB, один `dd`):
  ISO9660 (BIOS isolinux + UEFI GRUB) — перепакованный DVD-1
    preseed/preseed.cfg, preseed/late-command.sh, preseed/scripts/*
    (к строке ядра добавлен preseed/file=/cdrom/preseed/preseed.cfg)
    offline/                    ← EMBED_EXTRAS=1 (по умолчанию)
      debs/      containerd.io, kubelet, kubeadm, kubectl, cri-tools, cni,
                 conntrack (+libs)
      images/    тарболы из ../images.list (crane pull amd64)
      images.list
      helm/      helm-v3.22.1-linux-amd64.tar.gz
      charts/    cilium-1.20.5.tgz, topolvm-17.4.0.tgz
      gateway-api/standard-install.yaml   ← CRD Gateway API v1.6.3 (Cilium)
      kube-vip/kube-vip.yaml              ← шаблон static pod VIP 192.168.88.2
                                            (vip_interface подставит nuc-kube-vip)
      priority-classes/*.yaml             ← PriorityClass high/medium/low +
                                            защита high-priority (ResourceQuota,
                                            ValidatingAdmissionPolicy)
      cilium/values.yaml + LB IPAM/BGP    ← значения и манифесты Cilium
      topolvm/values.yaml                 ← значения TopoLVM

установка (BIOS или UEFI, без сети):
  меню -> Install (preseed) -> d-i ставит базу с DVD
       -> late_command: extras из /cdrom/offline -> /target/var/lib/nuc-offline
                     (или с раздела LABEL=OFFLINE при EMBED_EXTRAS=0)
                     in-target late-command.sh: dpkg .deb, helm/чарты/CRD,
                     kube-vip-шаблон, values Cilium/TopoLVM,
                     nuc-firstboot (thin-pool), nuc-import-images, nuc-kube-vip,
                     nuc-bootstrap (авто kubeadm init на nuc1), nuc-stack
  установщик: LVM VG `nuc-vg` на всём диске; три LV фикс. размера:
              / (20 GiB), /var/lib/containerd (40 GiB), /var/log (10 GiB);
              остаток VG — СВОБОДНЫЕ экстенты
  первый старт: nuc-firstboot -> thin-pool topolvm_thinpool из остатка VG
                (резерв ~3% VFree); nuc-import-images импортирует образы;
                nuc-kube-vip -> /etc/kubernetes/manifests/kube-vip.yaml
                (vip_interface = интерфейс default route, напр. wlp0s20f3);
                nuc-bootstrap -> на nuc1 ждёт сеть/hostname и выполняет
                kubeadm init; nuc-stack -> Gateway API -> Cilium (+ LB IPAM/BGP)
                -> TopoLVM; при числе нод <= 3 снимает taint control-plane;
                nuc-priority-classes -> применяет PriorityClass + ограничения
       -> (если hostname ещё не задан) первый SSH-вход: nuc-setup
```

## Разметка диска

Разметка — **LVM**: установщик создаёт PV на всём диске, VG `nuc-vg` и три LV
**фиксированного** размера; остальные экстенты VG остаются свободными.
`nuc-firstboot` при первом старте отдаёт их thin-pool TopoLVM, оставляя ~3%
свободных экстентов VG как резерв (`VFree`).

| LV (`lv_name`) | Монтируется в | Размер (по умолчанию) | Параметр | Зачем |
|---|---|---|---|---|
| `root` | `/` | 20 GiB (`20480`) | `ROOT_SIZE_MB` | ОС, `/var/lib/kubelet`, прочее |
| `containerd` | `/var/lib/containerd` | 40 GiB (`40960`) | `CONTAINERD_SIZE_MB` | образы и снапшоты containerd |
| `logs` | `/var/log` | 10 GiB (`10240`) | `LOG_SIZE_MB` | журналы, чтобы не забивали корень |
| `topolvm_thinpool` | — (thin-pool) | весь остаток VG минус ~3% | `VGFREE_RESERVE_PCT` | тома TopoLVM |
| — | — | ~3% свободных экстентов (VFree) | `VGFREE_RESERVE_PCT` | резерв VG |

> **Важно про `guided_size`.** В `preseed.cfg` это не «размер корня», а
> **сумма** размеров всех трёх LV (`ROOT + CONTAINERD + LOG`; считает
> `build.sh` как `GUIDED_SIZE_MB`): `partman-auto-lvm` трактует значение как
> бюджет на весь рецепт. Меньше суммы → установка падает
> (`partman-auto-lvm/small_guided_size`); `guided_size ≥` свободного места VG →
> последний LV заберёт всю VG (`use_all`). Поэтому размеры LV фиксированы
> (`min = max`), а остаток VG гарантированно остаётся свободным.

Так корень не занимает весь диск (в non-LVM partman последняя партиция
создаётся «full» и игнорирует max — это и была причина root=465G). Нужен диск
≥ ~80 GiB: три LV занимают ~70 GiB, остаток уходит под thin-pool.

Диск для установки **выбирается вручную**: `partman/early_command` отбирает
не-USB диски (по `udevadm`: `ID_BUS=usb` или `ID_PATH=*usb*`) размером не меньше
`MIN_DISK_SIZE_MB` (по умолчанию `81920` MiB = 80 GiB) и показывает штатный
вопрос d-i `partman-auto/select_disk` («Выбор диска для разметки»). Выбранный
диск попадает в `partman-auto/disk` и `grub-installer/bootdev`, после чего
LVM-разметка по рецепту `nuc` выполняется автоматически. Если подходящих дисков
нет — `early_command` завершается с ошибкой (`preseed/command_failed` + сообщение
на консоли), и установка не размечает диск. Если подходящий диск один — он
выбирается без вопроса (показывать нечего).

## Предварительные требования

1. macOS-сборщик (Intel или Apple Silicon) и инструменты:
   ```bash
   brew install xorriso crane gptfdisk   # + curl/shasum/python3 — штатные
   ```
2. **Интернет на сборщике** — только для `build.sh`: `cdimage.debian.org`,
   `download.docker.com`, `pkgs.k8s.io`, `get.helm.sh`, `helm.cilium.io`,
   `github.com`, `registry.k8s.io`, `quay.io`, `ghcr.io`, `docker.io`.
3. **~6 GiB** свободного места: DVD-1 3.7 GiB + распакованное дерево ~4 GiB +
   extras ~0.9 GiB + готовый ISO 3.7 GiB. При повторных сборках кэш
   переиспользуется (`USE_CACHE=1` берёт образы из `../packer_cache/http`).
4. **Флешка ≥ 8 GB** (DVD 3.7 GiB + extras 0.9 GiB + запас), её содержимое
   уничтожается.
5. Пины версий должны существовать в репозиториях: containerd.io 2.4.2,
   Kubernetes 1.36.7, cri-tools 1.36.0, Cilium 1.20.5, TopoLVM 17.4.0,
   Gateway API 1.6.3 — см. [`../images.list`](../images.list) и
   [`../../docs/bootstrap-nodes.md`](../../docs/bootstrap-nodes.md).

## Установка

### 1. Собрать ISO

```bash
cd packer/preseed
./build.sh
```

`build.sh`:
1. качает `debian-13.8.0-amd64-DVD-1.iso` в `../packer_cache/` с **докачкой при
   обрыве сети** (`curl -C -` + `--retry`) и сверяет SHA-256 с официальным
   `SHA256SUMS` (`.../iso-dvd/SHA256SUMS`). Версия файла закреплена
   (`DVD_FILE`); при необходимости хеш можно задать вручную `DVD_SHA256=...`.
   Повторный запуск `./build.sh` продолжит недокачанный ISO с места обрыва;
2. готовит `assets/offline/`: `.deb` (containerd.io 2.4.2 + Kubernetes 1.36.7 +
   cri-tools 1.36.0 + kubernetes-cni + `conntrack` с зависимостями
   `libmnl0`/`libnfnetlink0`/`libnetfilter-conntrack3` — их нет на DVD-1),
   образы `images.list` (`crane pull --platform linux/amd64`), helm, чарты,
   CRD Gateway API (`gateway-api/standard-install.yaml`), шаблон kube-vip,
   манифесты PriorityClass (`priority-classes/*.yaml`), values + LB IPAM/BGP
   Cilium (`cilium/*`) и values TopoLVM (`topolvm/values.yaml`);
3. распаковывает ISO (`xorriso -osirrox`), добавляет `preseed/`, прописывает
   `preseed/file=/cdrom/preseed/preseed.cfg` в `isolinux/txt.cfg`,
   `isolinux/adtxt.cfg` (BIOS) и `boot/grub/grub.cfg` (UEFI), включает
   авто-старт меню;
4. перепаковывает **гибридный** ISO (BIOS + UEFI) через `xorriso -as mkisofs`
   с `-isohybrid-mbr` (MBR-код берётся из первых 512 байт исходного DVD).

Результат: `output/debian-13.8.0-amd64-DVD-1-preseed.iso`.

Быстрый smoke без скачивания extras (для проверки самой перепаковки):

```bash
NO_EXTRAS=1 SRC_ISO=../packer_cache/debian-13.8.0-amd64-netinst.iso ./build.sh
```

### 2. Записать на флешку

```bash
cd packer/preseed
diskutil list external physical           # найти /dev/diskN флешки
DISK=/dev/disk4 YES=1 ./write-flash.sh     # extras в ISO -> только dd
```

По умолчанию extras **встроены в ISO**, поэтому `write-flash.sh` просто пишет
образ (без `sgdisk`/второго раздела). Второй раздел `LABEL=OFFLINE` остался для
`EMBED_EXTRAS=0`, но править GPT Debian isohybrid через `sgdisk` нельзя
(`Invalid partition data!`) — это нестандартный GPT с партицией от LBA 0.

> Если macOS не увидел новый раздел (`/dev/disk4s3`), выньте и вставьте флешку
> и повторите: `DISK=/dev/disk4 YES=1 SKIP_ISO=1 ./write-flash.sh`.

### 3. Установить на NUC

1. BIOS (F2): UEFI, `Secure Boot` = **Disabled**, `VT-x/VT-d` = Enabled,
   `Fast Boot` = Disabled.
2. F10 → флешка (UEFI) → меню GRUB/isolinux → `Install`.
3. Установка идёт **без вопросов**: сетевой шаг пропускается
   (`netcfg/enable=false` — Wi-Fi инсталлятор не настроит, а сети для DVD не
   нужно), разметка LVM (ESP + VG `nuc-vg`; LV `/` 20 GiB,
   `/var/lib/containerd` 40 GiB, `/var/log` 10 GiB; остаток VG — свободные
   экстенты; **swap не создаётся**), пользователь `user`/пароль-заглушка,
   `standard` + `ssh-server`, пакеты `curl`, `htop`, `net-tools` (`ifconfig`),
   `bash-completion`, extras из `OFFLINE`, GRUB на системный диск.
   `late-command` дополнительно выключает swap, удаляет его из `/etc/fstab`
   (`swap.target` замаскирован), добавляет алиасы `ll/la/l` в `~/.bashrc` и
   `umask 022` в `~/.profile`.
4. После перезагрузки всё выполняется автоматически:
   - `nuc-firstboot` создаёт thin-pool из остатка VG `nuc-vg` (резерв ~3% `VFree`);
   - `nuc-import-images` импортирует образы в containerd;
   - `nuc-kube-vip` определяет интерфейс default route и кладёт
     `kube-vip.yaml` в `/etc/kubernetes/manifests/` — **до** `kubeadm init`;
   - `nuc-bootstrap` на `nuc1` (`.11`) сам выставляет hostname через `nuc-setup`
     и выполняет `kubeadm init`; на `nuc2`/`nuc3` только фиксирует, что init
     не требуется (join — вручную командой с `nuc1`, см. ниже);
   - `nuc-stack` после `admin.conf` ставит CRD Gateway API → Cilium (+ LB IPAM/BGP)
     → TopoLVM и при числе нод ≤ 3 снимает taint control-plane;
   - `nuc-priority-classes` применяет PriorityClass и защиту `high-priority`.
   Пока Wi-Fi не настроен (нет default route), `nuc-kube-vip` и `nuc-bootstrap`
   повторяют попытку каждые 30 с. Первый SSH-вход, если hostname ещё не задан,
   запустит `nuc-setup`. Смените пароли: `passwd` и `sudo passwd root`.

## Wi-Fi (интерактивно)

Uplink нод — Wi-Fi (`wlp0s20f3`/`wlo1`), а SSID/пароль — секрет: в preseed и git
их нет. Инсталлятор Debian Wi-Fi не настраивает (нужен ввод SSID/пароля), поэтому
сетевой шаг **пропущен** (`netcfg/enable=false`) и ошибка DHCP исключена.
Wi-Fi настраивается **на самом устройстве** после установки.

**Консоль (первый старт).** Войдите как `user`: если default route нет и Wi-Fi не
настроен, автоматически запустится мастер (`/etc/profile.d/zz-nuc-wifi.sh`).
`Ctrl-C` пропускает.

**Вручную** (с консоли или по SSH, если сеть уже есть):

```bash
sudo nuc-wifi                                       # интерфейс, скан, SSID, пароль
sudo nuc-wifi --list                                # список сетей
sudo nuc-wifi --ssid Home --password 'secret' --iface wlp0s20f3
sudo nuc-wifi --forget                              # удалить профили
```

Под капотом: `wpa_passphrase` → `/etc/wpa_supplicant/wpa_supplicant-<iface>.conf`
(chmod 600), `wpa_supplicant@<iface>.service`, DHCP через
`10-dhcp-uplink.network` (матчит `wl*`). Пакеты `wpasupplicant iw
wireless-regdb rfkill firmware-iwlwifi` ставятся `pkgsel` с DVD-1.

После успешного подключения `nuc-wifi` вызывает `nuc-kube-vip`: интерфейс
`vip_interface` берётся из default route (это и есть uplink ноды). Повторить
вручную: `sudo nuc-kube-vip`.

## kube-vip (автодеплой VIP API-сервера)

`k8s/kube-vip/kube-vip.yaml` — static pod, который держит VIP `192.168.88.2`
для API-сервера. В носитель он попадает как шаблон (`/opt/offline/kube-vip/`),
а `nuc-kube-vip` на ноде:

1. определяет активный uplink по default route (при нескольких маршрутах —
   с наименьшей метрикой);
2. подставляет имя интерфейса в env `vip_interface`;
3. кладёт результат в `/etc/kubernetes/manifests/kube-vip.yaml`.

Порядок важен: до `kubeadm init` kubelet ещё не настроен и под не стартует
(файл просто ждёт), после init kubelet подхватывает манифест сам. Пока Wi-Fi не
настроен и default route отсутствует, юнит `nuc-kube-vip.service` повторяет
попытку каждые 30 с (вывод — в journal, не на консоль).

```bash
# что подставлено и откуда взят интерфейс
grep -A1 'name: vip_interface' /etc/kubernetes/manifests/kube-vip.yaml
ip -o -4 route show default

# перегенерировать вручную (смена uplink, переустановка Wi-Fi)
sudo nuc-kube-vip
sudo VIP_INTERFACE=wlo1 nuc-kube-vip   # явное имя интерфейса

# если под kube-vip уже существовал
sudo systemctl restart kubelet
```

Дальше — `kubeadm init` (Фаза 2 в [`../../docs/plan.md`](../../docs/plan.md)) и
проверка VIP по [`../../k8s/kube-vip/README.md`](../../k8s/kube-vip/README.md).

## PriorityClass (автодеплой после `kubeadm init`)

Манифесты [`k8s/priority-classes`](../../k8s/priority-classes/README.md)
(три `PriorityClass` + `ResourceQuota` и `ValidatingAdmissionPolicy` для
`high-priority`) встраиваются в носитель и на ноде лежат в
`/opt/offline/priority-classes/`. Кластер в preseed-варианте поднимается
вручную, поэтому юнит `nuc-priority-classes.service`
(`/usr/local/sbin/nuc-priority-classes`) ждёт появления
`/etc/kubernetes/admin.conf` и доступного API, затем применяет по порядку:

```bash
kubectl apply -f /opt/offline/priority-classes/priorityclass.yaml
kubectl apply -f /opt/offline/priority-classes/validatingadmissionpolicy-high-priority.yaml
kubectl apply -f /opt/offline/priority-classes/resourcequota-deny-high-priority.yaml
```

Порядок важен (сначала классы, затем ограничения), но всё идемпотентно. Пока
`kubeadm init/join` не выполнен, юнит повторяет попытку каждые 30 с (вывод — в
journal, не на консоль), как `nuc-kube-vip` до появления default route. После
успеха создаётся флаг `/var/lib/nuc-priority.done`, и юнит больше не запускается.

```bash
# применено ли
ls -l /var/lib/nuc-priority.done
sudo systemctl status nuc-priority-classes --no-pager
journalctl -u nuc-priority-classes -b --no-pager | tail -n5

# объекты в кластере
kubectl get priorityclass
kubectl get validatingadmissionpolicy,validatingadmissionpolicybinding
kubectl describe resourcequota -n default deny-high-priority

# повторно применить вручную (например, после правки манифестов)
sudo rm -f /var/lib/nuc-priority.done && sudo nuc-priority-classes
```

Ожидаемо: после `kubeadm init` в journal строка
`[nuc-priority] готово: PriorityClass + ограничения high-priority применены`,
есть флаг `/var/lib/nuc-priority.done`, а `kubectl get priorityclass` показывает
`high-priority`/`medium-priority`/`low-priority`. `high-priority` разрешён
только в namespace с меткой `priority.homelab.io/allow-high-priority=true`;
квоту `deny-high-priority` из `default` нужно повторить в каждом прикладном
namespace — см. [`../../k8s/priority-classes/README.md`](../../k8s/priority-classes/README.md).

## Автоматический `kubeadm init` и кластерный стек (`nuc1`)

На нодах из preseed **не нужно** вручную копировать values, ставить CRD/чарты и
выполнять `kubeadm init` на первой ноде:

1. `nuc-bootstrap.service` (`/usr/local/sbin/nuc-bootstrap`) ждёт default route и
   адрес из DHCP-резерваций `.11–.13`, сам выставляет hostname через `nuc-setup`
   и на `nuc1` (`.11`) выполняет:
   ```bash
   kubeadm init \
     --pod-network-cidr=10.42.0.0/16 \
     --service-cidr=10.96.0.0/12 \
     --control-plane-endpoint=192.168.88.2:6443 \
     --upload-certs \
     --skip-phases=addon/kube-proxy
   ```
   Затем копирует kubeconfig в `/home/user/.kube/config` и сохраняет команду
   join для `nuc2`/`nuc3` в `/var/lib/nuc-bootstrap/control-plane-join.sh`
   (root, 0600: внутри bootstrap-token и certificate-key — **не коммитить**).
2. `nuc-stack.service` (`/usr/local/sbin/nuc-stack`) после появления
   `/etc/kubernetes/admin.conf` устанавливает строго по порядку:
   CRD Gateway API → Cilium (`cilium-1.20.5.tgz` + values + LB IPAM/BGP) →
   TopoLVM (`topolvm-17.4.0.tgz` + values). При числе нод **≤ 3** снимает taint:
   ```bash
   kubectl taint nodes --all node-role.kubernetes.io/control-plane-
   ```
   При числе нод > 3 taint не снимается.
3. `nuc-priority-classes.service` применяет PriorityClass и защиту
   `high-priority` независимо от стека (cluster-scoped объекты).

Проверка:

```bash
# первая нода инициализирована автоматически
ls -l /var/lib/nuc-bootstrap.done
journalctl -u nuc-bootstrap -b --no-pager | tail -n10
kubectl get nodes -o wide

# стек установлен, taint снят (для 1–3 нод)
ls -l /var/lib/nuc-stack.done
journalctl -u nuc-stack -b --no-pager | tail -n15
kubectl get gatewayclass cilium
kubectl -n kube-system get ds cilium
kubectl get ciliumloadbalancerippools,ciliumbgpclusterconfigs
kubectl -n topolvm-system get pods -o wide
kubectl get nodes -o custom-columns=NAME:.metadata.name,TAINTS:.spec.taints --no-headers
```

Ожидаемо: есть флаги `/var/lib/nuc-bootstrap.done` и `/var/lib/nuc-stack.done`;
нода `Ready`; `GatewayClass cilium` принят; `ds/cilium` раскатан; пул
`lab-pool` и BGP-конфиги созданы; `lvmd`/`topolvm-node` — `Running` на нодах;
`topolvm-controller` добирает реплики по мере join (3/3 после входа всех трёх
нод — это нормально); в `TAINTS` пусто для 1–3 нод; в journal `nuc-stack`
строка `control-plane taint снят`.

Повторный запуск вручную (идемпотентно):

```bash
sudo rm -f /var/lib/nuc-stack.done && sudo nuc-stack
sudo rm -f /var/lib/nuc-bootstrap.done && sudo nuc-bootstrap   # только nuc1
```

### Join `nuc2`/`nuc3`

Полностью автоматический join **не выполняется**: токен и certificate-key —
секреты, их нельзя класть в git/ISO. На `nuc1` после init лежит готовая команда:

```bash
# на nuc1: показать join-команду (root)
sudo cat /var/lib/nuc-bootstrap/control-plane-join.sh

# на nuc2/nuc3: выполнить её (подставьте выведенную строку)
sudo kubeadm join 192.168.88.2:6443 --token ... \
  --discovery-token-ca-cert-hash sha256:... \
  --control-plane --certificate-key ...
```

Если токен/ключ истекли, на `nuc1` создайте новые:

```bash
sudo kubeadm token create --print-join-command          # token (24 ч)
sudo kubeadm init phase upload-certs --upload-certs     # certificate-key (2 ч)
```

После join на ноде сработает `nuc-stack.service`: стек уже стоит, helm
пропускается, но taint control-plane снимается (если нод ≤ 3). Подробности
ввода ноды — [`../../docs/add-nodes.md`](../../docs/add-nodes.md).

## Проверка

### ISO и структура загрузки

```bash
cd packer/preseed
qemu-img info output/debian-13.8.0-amd64-DVD-1-preseed.iso
xorriso -indev output/debian-13.8.0-amd64-DVD-1-preseed.iso -report_el_torito as_mkisofs
xorriso -indev output/debian-13.8.0-amd64-DVD-1-preseed.iso -find /preseed -exec lsdl
```

Ожидаемо: `format: raw`; в El Torito **две** записи — `isolinux/isolinux.bin`
(BIOS) и `boot/grub/efi.img` (UEFI); в дереве есть `preseed/preseed.cfg`,
`preseed/late-command.sh`, `preseed/scripts/*.sh`.

### Boot smoke в QEMU (без установки)

```bash
# BIOS
qemu-system-x86_64 -machine q35 -m 2048 -display none -no-reboot \
  -cdrom output/debian-13.8.0-amd64-DVD-1-preseed.iso \
  -serial file:/tmp/preseed-bios.log
# UEFI (OVMF)
cp /opt/homebrew/share/qemu/edk2-x86_64-code.fd /tmp/OVMF_CODE.fd
cp /opt/homebrew/share/qemu/edk2-i386-vars.fd  /tmp/OVMF_VARS.fd
qemu-system-x86_64 -machine q35 -m 2048 -display none -no-reboot \
  -drive if=pflash,format=raw,readonly=on,unit=0,file=/tmp/OVMF_CODE.fd \
  -drive if=pflash,format=raw,unit=1,file=/tmp/OVMF_VARS.fd \
  -cdrom output/debian-13.8.0-amd64-DVD-1-preseed.iso \
  -serial file:/tmp/preseed-uefi.log
```

Ожидаемо: в логе видна загрузка меню (`ISOLINUX`/`GNU GRUB`), а в строке ядра —
`preseed/file=/cdrom/preseed/preseed.cfg`; установщик стартует автоматически
(полноценную установку в QEMU без extras можно не доводить).

### Нода после установки и первого старта

```bash
sudo lvs                                  # root, containerd, logs, topolvm_thinpool
sudo vgs                                  # VFree ≈ 3% (резерв)
df -h / /var/lib/containerd /var/log      # три отдельных тома
sudo crictl images | wc -l                # 14 строк: 13 образов + заголовок
kubeadm version -o short; kubelet --version   # v1.36.7 / v1.36.7
sudo systemctl is-enabled nuc-firstboot nuc-import-images nuc-kube-vip \
  nuc-priority-classes nuc-bootstrap nuc-stack
ls /opt/offline/charts                    # cilium-1.20.5.tgz, topolvm-17.4.0.tgz
ls /opt/offline/gateway-api               # standard-install.yaml (Gateway API v1.6.3)
ls /opt/offline/kube-vip                  # kube-vip.yaml (шаблон)
ls /opt/offline/priority-classes          # priorityclass.yaml + ограничения high-priority
ls /opt/offline/cilium /opt/offline/topolvm  # values + LB IPAM/BGP, values TopoLVM
grep -A1 'name: vip_interface' /etc/kubernetes/manifests/kube-vip.yaml
journalctl -u nuc-kube-vip -b --no-pager | tail -n3
journalctl -u nuc-priority-classes -b --no-pager | tail -n3
journalctl -u nuc-bootstrap -b --no-pager | tail -n5
journalctl -u nuc-stack -b --no-pager | tail -n8
getent hosts "$(hostname)"                # после nuc-setup — адрес ноды

# пакеты и настройки оболочки
curl --version | head -n1
htop --version | head -n1
ifconfig -a >/dev/null && echo ifconfig-ok      # net-tools
dpkg -s bash-completion >/dev/null && echo bash-completion-ok
grep -A3 'some more ls aliases' /home/user/.bashrc
grep -E '^[[:space:]]*umask[[:space:]]+022' /home/user/.profile
```

Ожидаемо: в VG `nuc-vg` есть LV `root`, `containerd`, `logs` и thin-pool
`topolvm_thinpool`; `VFree` — около 3% свободных экстентов (резерв); `/`,
`/var/lib/containerd`, `/var/log` — разные точки монтирования; все образы
импортированы, чарты, CRD Gateway API, values Cilium/TopoLVM и манифесты
`priority-classes` на месте; манифест `/etc/kubernetes/manifests/kube-vip.yaml`
создан, `vip_interface` в нём совпадает с интерфейсом default route, есть флаги
`/var/lib/nuc-bootstrap.done` и `/var/lib/nuc-stack.done`. Пакеты `curl`,
`htop`, `net-tools`, `bash-completion` установлены; в `~/.bashrc` есть алиасы,
в `~/.profile` — `umask 022`. До `kubeadm init` юниты `nuc-priority-classes`,
`nuc-bootstrap` и `nuc-stack` пишут в journal, что кластер ещё не готов, и
повторяют попытку — это нормально. Дальше — раздел «Автоматический `kubeadm
init` и кластерный стек» выше; ручной fallback — ниже.

## Init k8s → Cilium → TopoLVM — ручной fallback (офлайн, из `/opt/offline`)

> На нодах из preseed этот раздел **не нужен**: `nuc-bootstrap` делает
> `kubeadm init`, а `nuc-stack` ставит Gateway API → Cilium (+ LB IPAM/BGP) →
> TopoLVM автоматически. Команды ниже — для отладки, ручной установки или
> повторения шагов после `kubeadm reset -f`.

Порядок важен: `kubeadm init` → CRD Gateway API → Cilium (нода становится
`Ready`) → LB IPAM/BGP → TopoLVM. Всё ставится **без интернета**: helm и чарты
уже на ноде в `/opt/offline`, образы — в containerd. `helm repo add` в закрытом
контуре не работает — источник чарта локальный `.tgz`
(`/opt/offline/charts/cilium-1.20.5.tgz`, `topolvm-17.4.0.tgz`).

### 1. `kubeadm init`

```bash
sudo kubeadm init \
  --pod-network-cidr=10.42.0.0/16 \
  --service-cidr=10.96.0.0/12 \
  --control-plane-endpoint=192.168.88.2:6443 \
  --upload-certs \
  --skip-phases=addon/kube-proxy
```

`--skip-phases=addon/kube-proxy` — kube-proxy не нужен: в Cilium включён
`kubeProxyReplacement=true`. `--control-plane-endpoint` — VIP kube-vip, поэтому
манифест `/etc/kubernetes/manifests/kube-vip.yaml` должен лежать на месте **до**
init (его кладёт `nuc-kube-vip`, раздел «kube-vip» выше).

Ожидаемо: `Your Kubernetes control-plane has initialized successfully!`, а
`kubectl get nodes` показывает `NotReady` — это **нормально**: CNI ещё нет.

### 2. kubeconfig для `user` и проверки перед CNI

```bash
mkdir -p ~/.kube
sudo cp /etc/kubernetes/admin.conf ~/.kube/config
sudo chown "$USER:$USER" ~/.kube/config

kubectl get nodes                        # NotReady — ожидаемо
curl -k https://192.168.88.2:6443/livez  # ok — VIP kube-vip отвечает
```

Ожидаемо: `kubectl` работает без sudo, VIP отвечает `ok`. Если VIP молчит —
сначала почините kube-vip (`sudo nuc-kube-vip`, `sudo systemctl restart kubelet`):
в `values.yaml` Cilium жёстко задан `k8sServiceHost: 192.168.88.2`, без VIP он
не подключится к API.

### 3. Скопировать values и манифесты с рабочей машины

> Для preseed-ноды этот шаг не нужен: values и BGP-манифесты уже лежат в
> `/opt/offline/cilium/` и `/opt/offline/topolvm/` (их ставит `nuc-stack`).
> Шаг ниже — для golden-образа/ручной установки, где этих файлов нет.

Репозитория на ноде нет, поэтому `values.yaml` и CRD Cilium копируются по SSH
(источник истины — git). С рабочей машины, из корня репозитория:

```bash
NODE=192.168.88.11        # адрес ноды, где выполнялся kubeadm init (nuc1)
ssh "user@${NODE}" 'mkdir -p ~/k8s/cilium ~/k8s/storage/topolvm'
scp k8s/cilium/values.yaml k8s/cilium/lb-ipam-pool.yaml \
    k8s/cilium/bgp-cluster-config.yaml k8s/cilium/bgp-peer-config.yaml \
    k8s/cilium/bgp-advertisement.yaml k8s/cilium/l2-announcement-policy.yaml \
    "user@${NODE}:~/k8s/cilium/"
scp k8s/storage/topolvm/values.yaml "user@${NODE}:~/k8s/storage/topolvm/"
```

### 4. CRD Gateway API → Cilium

В `values.yaml` включён `gatewayAPI.enabled: true`, поэтому CRD Gateway API
(`/opt/offline/gateway-api/standard-install.yaml`) ставятся **до** чарта — иначе
cilium-operator пишет `Required GatewayAPI resources are not found`.

На ноде:

```bash
kubectl apply --server-side -f /opt/offline/gateway-api/standard-install.yaml

helm upgrade --install cilium /opt/offline/charts/cilium-1.20.5.tgz \
  --namespace kube-system \
  -f ~/k8s/cilium/values.yaml

kubectl -n kube-system rollout status ds/cilium --timeout=5m
kubectl get nodes
```

Ожидаемо: `ds/cilium` — `successfully rolled out`; нода переходит в `Ready`; в
`kube-system` по поду `cilium-*` на каждой ноде и `cilium-operator-*`.
`helm upgrade --install` идемпотентен, версия чарта запинена самим файлом
`cilium-1.20.5.tgz` (то же, что `--version 1.20.5` в сетевом варианте
[`../../k8s/cilium/README.md`](../../k8s/cilium/README.md)).

### 5. LB IPAM + BGP + L2-анонсы (CRD Cilium)

Порядок важен: сначала пул и BGP-конфиг, затем рестарт Cilium для подхвата BGP;
L2-анонсы (`l2announcements.enabled` уже в `values.yaml`) — политика
применяется после того, как агенты раскатаны.

```bash
kubectl apply -f ~/k8s/cilium/lb-ipam-pool.yaml
kubectl apply -f ~/k8s/cilium/bgp-cluster-config.yaml
kubectl apply -f ~/k8s/cilium/bgp-peer-config.yaml
kubectl apply -f ~/k8s/cilium/bgp-advertisement.yaml
kubectl apply -f ~/k8s/cilium/l2-announcement-policy.yaml

kubectl -n kube-system rollout restart ds/cilium
```

Зачем L2-анонсы: BGP-анонс `/32` видит только MikroTik, а клиент из той же
подсети `192.168.88.0/24`, что и ноды, ARP-ит LB-IP напрямую — без L2-анонсов
`curl` на LB-IP висит до таймаута.

Затем BGP на MikroTik (`/import file=bgp.rsc`). Проверка:

```bash
kubectl get ciliumloadbalancerippools        # пул lab-pool, 41 IP
kubectl -n kube-system exec daemonset/cilium -- cilium-dbg bgp peers
kubectl get ciliuml2announcementpolicies     # политика lab-l2
kubectl -n kube-system get leases | grep cilium-l2announce
```

Ожидаемо: пул `lab-pool` с 41 адресом; на ноде пир `192.168.88.1` —
`established`, на MikroTik `/routing/bgp/session/print` — `ESTABLISHED` по
каждой ноде; политика `lab-l2` создана, в `kube-system` есть lease
`cilium-l2announce-<ns>.<svc>` (держит нода-лидер) — значит ARP на LB-IP из LAN
отвечается. Подробности — [`../../k8s/cilium/README.md`](../../k8s/cilium/README.md).

### 6. TopoLVM

Thin-pool `nuc-vg/topolvm_thinpool` уже создан `nuc-firstboot`, пакеты `lvm2`
и `xfsprogs` пришли из `pkgsel/include` — отдельной заготовки LVM не нужно:

```bash
sudo lvs nuc-vg/topolvm_thinpool          # thin pool (twi) на месте

helm upgrade --install topolvm /opt/offline/charts/topolvm-17.4.0.tgz \
  --namespace topolvm-system --create-namespace \
  -f ~/k8s/storage/topolvm/values.yaml

kubectl -n topolvm-system get pods -o wide
```

Ожидаемо: `topolvm-controller-*` — `4/4`, `topolvm-lvmd-0-*` и `topolvm-node-*`
— по одному на ноду; в логах `lvmd` нет `Thin pool not found`;
`kubectl get storageclass topolvm-thin` показывает класс. Дымовой тест
(PVC + Pod, проверка `LogicalVolume` и LV в thin-pool) —
[`../../k8s/storage/topolvm/README.md`](../../k8s/storage/topolvm/README.md),
манифест `topolvm-smoke2.yaml`.

### 7. Проверка кластера

```bash
kubectl get nodes -o wide                     # все ноды Ready control-plane
kubectl -n kube-system get pods | grep -E 'cilium|kube-vip|kube-apiserver'
kubectl get priorityclass                     # high/medium/low (nuc-priority-classes)
sudo systemctl status nuc-priority-classes --no-pager
kubectl get crd logicalvolumes.topolvm.io
kubectl get csidriver topolvm.io
```

Ожидаемо: ноды `Ready`; Cilium и kube-vip — `Running`; три `PriorityClass`
применены автоматически (юнит `nuc-priority-classes` сработал после init, флаг
`/var/lib/nuc-priority.done`), `csidriver` `topolvm.io` зарегистрирован.

## Как выдать приложению образ из закрытого реестра

Логика та же, что у golden-образа: реестр — отдельный компонент
[`../registry/README.md`](../registry/README.md).

```bash
kubectl apply -f packer/registry/registry.yaml
# после заливки образа в реестр (см. registry/README.md):
kubectl create deploy demo --image=192.168.88.210:5000/nginx:1.29.0
```

Образы, уже импортированные в containerd из `images.list`, доступны без
реестра (`imagePullPolicy: IfNotPresent`).

## Gateway API (Cilium)

В extras лежит `gateway-api/standard-install.yaml` — CRD Gateway API v1.6.3,
которые поддерживает Cilium 1.20. На preseed-нодах `nuc-stack` применяет их
**до** установки чарта Cilium (в `values.yaml` уже `gatewayAPI.enabled: true`),
иначе cilium-operator пишет `Required GatewayAPI resources are not found`.
Порядок и ручной fallback — в разделе «Init k8s → Cilium → TopoLVM — ручной
fallback».

```bash
kubectl apply --server-side -f /opt/offline/gateway-api/standard-install.yaml
```

Пример Gateway/HTTPRoute и проверка `GatewayClass cilium` (создаётся
автоматически) — [`../../k8s/gateway-api/README.md`](../../k8s/gateway-api/README.md).

## Полезные параметры

Токены `preseed.cfg`/`late-command.sh`/`firstboot-import.sh` подставляет
`build.sh` из переменных окружения:

| Переменная | По умолчанию | Назначение |
|---|---|---|
| `ROOT_SIZE_MB` | `20480` | размер LV `/` (20 GiB) |
| `CONTAINERD_SIZE_MB` | `40960` | размер LV `/var/lib/containerd` (40 GiB) |
| `LOG_SIZE_MB` | `10240` | размер LV `/var/log` (10 GiB) |
| `GUIDED_SIZE_MB` | сумма трёх выше | `guided_size` для partman-auto-lvm; вручную не задаётся (= `ROOT+CONTAINERD+LOG`) |
| `MIN_FREE_MB` | `10240` | запас VG под thin-pool TopoLVM; входит в расчёт `MIN_DISK_SIZE_MB` |
| `MIN_DISK_SIZE_MB` | `GUIDED_SIZE_MB + MIN_FREE_MB` (= `81920`) | порог `partman/early_command`: минимальный размер не-USB диска (MiB); диски меньше не предлагаются |
| `USER_PASSWORD` | `packer` | пароль-заглушка пользователя `user` (сменить при первом входе) |
| `TIMEZONE` | `Europe/Moscow` | часовой пояс |
| `NTP_SERVER` | `192.168.88.1` | источник времени (MikroTik) |
| `K8S_VERSION` | `v1.36.7` | версия Kubernetes для проверки образов |
| `REGISTRY_HOST` | `192.168.88.210:5000` | private registry (`certs.d`, HTTP) |

> `VGFREE_RESERVE_PCT` (по умолчанию `3`) — сколько процентов свободных
> экстентов VG `nuc-firstboot` НЕ отдаёт thin-pool, оставляя как `VFree`.
> Это переменная окружения `firstboot-storage.sh` (читается при первом старте),
> `build.sh` её не подставляет.

Прочие параметры `build.sh`/`write-flash.sh`:

| Переменная | По умолчанию | Назначение |
|---|---|---|
| `DVD_SHA256` | из `SHA256SUMS` | ручной override хеша DVD-1 (offline-пересборка/своё зеркало) |
| `SRC_ISO` | `../packer_cache/debian-13.8.0-amd64-DVD-1.iso` | исходный ISO (можно указать netinst для smoke) |
| `EMBED_EXTRAS` | `1` | `1` — встроить extras в ISO (`/offline`); `0` — второй раздел `LABEL=OFFLINE` |
| `EMBEDDED` | авто | `1` — `write-flash.sh` только `dd` (определяется по `/offline` в ISO) |
| `NO_EXTRAS` | `0` | `1` — не готовить extras (быстрый smoke ISO) |
| `GATEWAY_API_VERSION` | `1.6.3` | версия CRD Gateway API (совместима с Cilium 1.20) |
| `USE_CACHE` | `1` | брать образы/чарты из `../packer_cache/http`, если есть |
| `VIP_INTERFACE` | из `ip route show default` | интерфейс для `vip_interface` kube-vip; env при ручном запуске `sudo nuc-kube-vip` (не параметр `build.sh`) |
| `NODE_LIMIT` | `3` | порог снятия taint control-plane в `nuc-stack`: при числе нод ≤ значения taint снимается; env при ручном запуске `sudo env NODE_LIMIT=3 nuc-stack` (не параметр `build.sh`) |
| `DISK` | — | `/dev/diskN` флешки (обязательно для `write-flash.sh`) |
| `YES` | `0` | `1` — без интерактивного подтверждения |
| `SKIP_ISO` | `0` | `1` — не переписывать ISO при повторном запуске |
| `ISO` / `EXTRAS` | `output/*.iso` / `assets/offline` | пути для `write-flash.sh` |

`assets/` переиспользуется между запусками: `.deb`, helm, чарты, CRD Gateway API,
values Cilium/TopoLVM, LB IPAM/BGP-манифесты, шаблон kube-vip, манифесты
PriorityClass и образы не скачиваются повторно (в логе — `(кэш)`). Чтобы
принудительно обновить — удалите `assets/` (для образов дополнительно `USE_CACHE=0`).

## Диагностика

| Симптом | Причина и решение |
|---|---|
| `SHA-256 DVD-1 не совпал` | образ битый или `current` уже указывает на другой релиз: `build.sh` сам перекачает файл; если не помогло — задайте `DVD_SHA256=...` и обновите `DVD_FILE` |
| QEMU: `Could not read from CDROM` / нет меню | битый ISO или неверный `-isohybrid-mbr`: пересоберите `build.sh`, проверьте `-report_el_torito` (должны быть isolinux + efiboot) |
| `sgdisk -e: Invalid partition data!` | GPT Debian isohybrid нестандартный (партиция от LBA 0), `sgdisk` его не правит. Используйте режим по умолчанию `EMBED_EXTRAS=1` (extras в ISO) — второй раздел не требуется |
| UEFI-загрузка сразу в shell | потерян `.disk/id/<uuid>` (его ищет `EFI/debian/grub.cfg`): распаковка должна идти с `xorriso -extract /` целиком, `.disk` не удалять |
| Установщик спрашивает зеркало/сеть | не подхватился preseed: проверьте `preseed/file=/cdrom/preseed/preseed.cfg` в строке ядра (см. QEMU-логи) |
| d-i: «Network autoconfiguration failed» / не настраивается Wi-Fi | сетевой шаг при установке выключен (`netcfg/enable boolean false` в `preseed.cfg`): Wi-Fi инсталлятор не настроит, а DVD-сети не нужно. Настройте Wi-Fi на ноде: `sudo nuc-wifi`. Если сетевой шаг в d-i всё же нужен — удалите эту строку и введите SSID/пароль вручную |
| `late_command` не находит extras | второй раздел без метки `OFFLINE` или не скопирован: пересоберите `write-flash.sh`; в логе установки — `mount -L OFFLINE` |
| `in-target: E: Unable to locate package conntrack/rfkill` | этих пакетов нет на DVD-1: `rfkill` убран из `pkgsel`, `conntrack` (+ libs) ставится из offline-extras. Пересоберите носитель `./build.sh` |
| `dpkg: dependency problems` в late-command | на DVD нет части базовых пакетов: уберите `base-installer/install-recommends=false` или добавьте пакет в `pkgsel/include` |
| d-i спрашивает «You have not selected any partitions for use as swap space…» | это `partman-basicfilesystems/no_swap`; в preseed задано `boolean false` (продолжить без swap). Если видите вопрос — preseed не подхватился |
| `root` занял весь диск, `vgs`/`lvs` пусто | установка шла со старым non-LVM рецептом (partman создаёт последнюю партицию `full`). Пересоберите ISO: в текущем `preseed.cfg` разметка LVM — VG `nuc-vg` + LV `root`/`containerd`/`logs` |
| установка упала с `small_guided_size` / «недостаточно места для рецепта» | диск меньше суммы LV (~70 GiB) или `guided_size` ≠ `ROOT+CONTAINERD+LOG`: уменьшите `ROOT_SIZE_MB`/`CONTAINERD_SIZE_MB`/`LOG_SIZE_MB` и пересоберите (нужен диск ≥ ~80 GiB) |
| установщик спросил «Select disk to partition» / «Выбор диска для разметки» | это штатный ручной выбор: в списке только не-USB диски ≥ `MIN_DISK_SIZE_MB`; выберите внутренний SSD/NVMe. Если список пуст — см. следующую строку |
| `preseed/command_failed` / на консоли «ОШИБКА: нет не-USB диска размером >= …» | все диски USB (в т.ч. установочная флешка) или меньше порога. Уменьшите `MIN_DISK_SIZE_MB`/`MIN_FREE_MB` и пересоберите ISO (`./build.sh`) |
| на вопросе выбора диска нажали «Go Back» | `early_command` завершается с ошибкой (ничего не размечено) — это безопасно; перезапустите установку и выберите диск |
| после установки `df` показывает только `/`, нет `/var/lib/containerd` и `/var/log` | LV не созданы: рецепт не подхватился (смотрите лог установщика) либо диск меньше рецепта — пересоберите ISO с меньшими размерами |
| после установки активен swap | `swapoff -a` + удалите swap-строки из `/etc/fstab`; в этом preseed swap не создаётся, а `late-command` маскирует `swap.target`. Проверка: `swapon --show` пусто |
| `nuc-wifi`: «Wi-Fi интерфейс не найден» | нет модуля/прошивки: `dmesg | grep -i iwlwifi`, `rfkill list` (разблокировать `rfkill unblock wifi`), проверьте пакет `firmware-iwlwifi` |
| Wi-Fi не подключается | неверный SSID/пароль или слабый сигнал: `journalctl -u wpa_supplicant@<iface> -b`; скрытую сеть вводите вручную (SSID строкой) |
| после установки нет Wi-Fi | `firmware-iwlwifi` не попал на носитель: добавьте его `.deb` в `assets/offline/debs/` (build.sh ставит всё из этой папки) |
| `nuc-firstboot`: «свободного места меньше 4 GiB» | корень занял почти весь диск: уменьшите `ROOT_SIZE_MB` и переустановите (нужен свободный хвост ≥ 4 GiB) |
| `nuc-import-images` упал | нет `containerd`/тарболов: `sudo journalctl -u nuc-import-images -b`, `ls /var/lib/nuc-offline/images`; повтор — `sudo systemctl restart nuc-import-images` |
| `nuc-kube-vip`: «нет default route» в journal | Wi-Fi не настроен или DHCP не выдал маршрут: `sudo nuc-wifi`; юнит повторит попытку через 30 с (`journalctl -u nuc-kube-vip -b`). Проводной uplink — проверьте `ip -o -4 route show default` |
| нет `/etc/kubernetes/manifests/kube-vip.yaml` после настройки сети | юнит не отработал: `sudo systemctl status nuc-kube-vip`, затем `sudo nuc-kube-vip`; файл-шаблон должен быть в `/opt/offline/kube-vip/` |
| kube-vip: `could not get link for interface ...` | в манифесте интерфейс другой ноды (Wi-Fi переименовался/сменился uplink): `sudo nuc-kube-vip && sudo systemctl restart kubelet`, сверьте `grep -A1 vip_interface /etc/kubernetes/manifests/kube-vip.yaml` с `ip -br link` |
| cilium-operator: `Required GatewayAPI resources are not found` | не применены CRD Gateway API: `kubectl apply --server-side -f /opt/offline/gateway-api/standard-install.yaml` **до** установки чарта, затем рестарт `cilium-operator`/`cilium` (см. ручной fallback и [`../../k8s/gateway-api/README.md`](../../k8s/gateway-api/README.md)) |
| после `kubeadm init` нода `NotReady` | это нормально: kube-proxy пропущен (`--skip-phases=addon/kube-proxy`), CNI ещё не установлен. На preseed-ноде Cilium ставит `nuc-stack`; вручную — `helm upgrade --install cilium /opt/offline/charts/cilium-1.20.5.tgz -n kube-system -f /opt/offline/cilium/values.yaml`, затем `kubectl -n kube-system rollout status ds/cilium` |
| `helm repo add ...`: `not a valid chart repository` / `failed to download` | закрытый контур, сети нет: `helm repo add/update` не работают. Ставьте чарт из `/opt/offline/charts/*.tgz` (см. шаги 4 и 6) |
| `cilium`: `Unable to contact k8s api-server` / агент не стартует | `k8sServiceHost: 192.168.88.2` не отвечает — не поднялся VIP kube-vip: `curl -k https://192.168.88.2:6443/livez`, `sudo nuc-kube-vip && sudo systemctl restart kubelet` |
| `lvmd`: `Thin pool not found` | `nuc-firstboot` не создал пул (мало свободного места в VG): `sudo lvs nuc-vg`, при необходимости `sudo lvcreate --type thin-pool -n topolvm_thinpool --extents 100%FREE nuc-vg`, затем повторите установку чарта (шаг 6) |
| VG называется иначе (`nuc1-vg`) | при ручной установке VG не переименована; preseed-путь всегда создаёт `nuc-vg` (lvmd ищет именно её) |
| `nuc-priority-classes` в journal: «кластер ещё не инициализирован» | это нормально до `kubeadm init/join`: юнит повторит попытку через 30 с. После init проверьте `journalctl -u nuc-priority-classes -b` и флаг `/var/lib/nuc-priority.done` |
| нет `/opt/offline/priority-classes` | extras не встроены/не скопированы: пересоберите `./build.sh`, проверьте `xorriso -indev output/*.iso -find /offline/priority-classes` |
| `PriorityClass`/квоты не появились после init | `sudo systemctl status nuc-priority-classes`; вручную `sudo rm -f /var/lib/nuc-priority.done && sudo nuc-priority-classes`; затем `kubectl get priorityclass`, `kubectl -n default get resourcequota` |
| `nuc-bootstrap`: «нет default route» / «адрес вне .11–.13» | Wi-Fi не настроен или DHCP не выдал резервированный адрес: `sudo nuc-wifi`, проверьте lease на MikroTik. Юнит повторит попытку через 30 с (`journalctl -u nuc-bootstrap -b`) |
| `nuc-bootstrap`: `kubeadm init` упал | автоматического `kubeadm reset -f` нет специально: смотрите `/var/log/nuc-bootstrap-init.log`, устраните причину, затем `sudo kubeadm reset -f`, `sudo rm -f /var/lib/nuc-bootstrap.done` и `sudo systemctl restart nuc-bootstrap` |
| `nuc-bootstrap` не стартует на nuc2/nuc3 | это нормально: юнит не делает init, а только фиксирует флаг. Join — вручную командой из `/var/lib/nuc-bootstrap/control-plane-join.sh` на nuc1 |
| `nuc-stack`: «кластер ещё не инициализирован» / «API недоступен» | нормально до `kubeadm init/join`: юнит повторит через 30 с. После init — `journalctl -u nuc-stack -b`, флаг `/var/lib/nuc-stack.done` |
| `nuc-stack`: «нет /opt/offline/cilium/...» | extras не встроены: пересоберите `./build.sh`, проверьте `xorriso -indev output/*.iso -find /offline/cilium` и `/offline/topolvm` |
| taint control-plane не снят | проверьте число нод: `kubectl get nodes --no-headers | wc -l`. При > 3 автоснятие отключено по условию; вручную — `kubectl taint nodes --all node-role.kubernetes.io/control-plane-`. При ≤ 3 — `sudo rm -f /var/lib/nuc-stack.done && sudo nuc-stack` |
| `ifconfig: command not found` | не установился `net-tools`: проверьте `dpkg -l net-tools`; в закрытом контуре пакет есть на DVD-1, при ручной установке — `sudo apt-get install -y net-tools` |

## Удаление

```bash
cd packer/preseed
rm -rf build output assets          # артефакты сборки (в .gitignore)

# исходный DVD-1 (если больше не нужен; общий кэш packer/)
rm -f ../packer_cache/debian-13.8.0-amd64-DVD-1.iso
```

На ноде автодеплой kube-vip убирается так (если нода больше не control-plane):

```bash
sudo systemctl disable --now nuc-kube-vip.service
sudo rm -f /etc/kubernetes/manifests/kube-vip.yaml   # kubelet снимет под и VIP
```

Автодеплой PriorityClass/ограничений убирается так (сами объекты cluster-scoped
и удаляются по [`../../k8s/priority-classes/README.md`](../../k8s/priority-classes/README.md)):

```bash
sudo systemctl disable --now nuc-priority-classes.service
sudo rm -f /var/lib/nuc-priority.done
```

Автоинициализация и автоустановка стека отключаются так (стек удаляется
отдельно, если нужен чистый кластер):

```bash
sudo systemctl disable --now nuc-bootstrap.service nuc-stack.service
sudo rm -f /var/lib/nuc-bootstrap.done /var/lib/nuc-stack.done
sudo rm -rf /var/lib/nuc-bootstrap        # join-команда (секрет)

# удалить стек (порядок обратный установке)
helm -n topolvm-system uninstall topolvm --ignore-not-found
helm -n kube-system uninstall cilium --ignore-not-found
kubectl delete -f /opt/offline/cilium/l2-announcement-policy.yaml --ignore-not-found
kubectl delete -f /opt/offline/cilium/lb-ipam-pool.yaml --ignore-not-found
kubectl delete -f /opt/offline/cilium/bgp-advertisement.yaml --ignore-not-found
kubectl delete -f /opt/offline/cilium/bgp-peer-config.yaml --ignore-not-found
kubectl delete -f /opt/offline/cilium/bgp-cluster-config.yaml --ignore-not-found
kubectl delete -f /opt/offline/gateway-api/standard-install.yaml --ignore-not-found
```

С флешки носитель «удаляется» перезаписью (`dd` другого образа) либо
`diskutil eraseDisk FAT32 USB /dev/diskN`.

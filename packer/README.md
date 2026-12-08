# Packer — golden-образ ноды Kubernetes для закрытого контура (Debian 13.8, amd64)

Сборка готового к работе диска ноды из **официального cloud-образа Debian**
(`genericcloud`, qcow2): containerd 2.4.2, kubeadm/kubelet/kubectl 1.36.7, образы
Cilium/kube-vip/TopoLVM/registry внутри containerd, helm и чарты в `/opt/offline`.
Установщик Debian и preseed не используются — образ уже установлен, cloud-init
получает seed с CD и создаёт пользователя/SSH. На ноде остаётся **залить образ
(`dd`) и загрузиться**: установка ОС и скачивание пакетов в закрытом контуре не
требуются.

| Файл | Назначение |
| --- | --- |
| `debian-k8s-node.pkr.hcl` | шаблон Packer (QEMU, `disk_image`, cloud-init seed через `cd_files`, provisioners, отчёт sha256) |
| `variables.pkr.hcl` | переменные: cloud-образ и его SHA-256, размер диска (по умолчанию 6 GiB), RAM/vCPU, акселератор, placeholder-пароли, порт HTTP-раздачи |
| `build.sh` | обёртка: кэширует cloud-образ, готовит офлайн-артефакты (образы, чарты, helm), поднимает HTTP-сервер для гостя, запускает `packer build` и **уменьшает raw-образ** (ext4 → `resize2fs -M`, обрезка хвоста и GPT) |
| `http-cloud-init/user-data`, `meta-data` | cloud-init NoCloud seed: пользователь `user`/`sudo`, placeholder-пароли, включённый `sshd` |
| `images.list` | пины образов, которые запекаются в containerd: control-plane kubeadm 1.36.7, Cilium 1.20.5, kube-vip, TopoLVM, registry |
| `scripts/01-base.sh` | базовые пакеты, NTP (MikroTik), swap off, модули/sysctl, заготовка systemd-networkd, `/etc/hosts`+apt-настройки для сборки |
| `scripts/02-containerd.sh` | containerd.io 2.4.2 (пин + hold), `SystemdCgroup=true`, `certs.d` для HTTP-реестра |
| `scripts/03-kubernetes.sh` | kubeadm/kubelet/kubectl 1.36.7, cri-tools, `apt-mark hold`, `crictl.yaml`, `kubeadm config images list` |
| `scripts/04-images.sh` | импорт образов **потоком** с HTTP-сервера сборщика (`curl … \| ctr images import -`) + алиасы digest-ссылок + проверка |
| `scripts/05-assets.sh` | helm 3.22.1 и чарты Cilium/TopoLVM → `/opt/offline` (без сети) |
| `scripts/06-firstboot.sh` | первый старт ноды: рост корня, партиция под VG `nuc-vg` + thin-pool, SSH host keys |
| `scripts/07-hostname.sh` | `nuc-setup`: интерактивные hostname/IP при первом SSH-входе + хук в `/etc/profile.d` |
| `scripts/99-cleanup.sh` | отключение cloud-init, удаление `cloud-initramfs-growroot`, сброс `machine-id`/SSH host keys, переход на systemd-networkd, статический `resolv.conf` |
| `registry/registry.yaml` | private registry **в кластере** (Deployment + PVC + Service LB `192.168.88.210:5000`) |
| `registry/README.md` | как поднять реестр и заливать в него образы |
| `preseed/README.md` | офлайн-установка штатным установщиком: Debian 13.8 DVD-1 + preseed (BIOS/UEFI) + k8s-пакеты/образы/helm/CRD/kube-vip в `/offline` ISO; манифест kube-vip с интерфейсом из default route ставит `nuc-kube-vip` |

## Схема

```
 сборщик (macOS/Linux)                            нода (NUC, закрытый контур)
 ─────────────────────                            ──────────────────────────
 debian-13-genericcloud-amd64.qcow2 (Debian)
        │ + cloud-init seed (CD, cidata)
        │ Packer QEMU: disk_image → qcow2 клонируется и растягивается до 6 GiB
        ▼
 root ext4 (p1) + BIOS boot (p14) + ESP (p15)
        │ provisioners: пакеты, containerd, kubeadm,
        │ образы (потоком по HTTP) + helm/чарты
        ▼
 output/debian-13.8-k8s-node.raw ──dd──►  диск ноды
                                            │
                                            ▼
                                     первый старт: nuc-firstboot
                                     grow root (30% free) + p2 под VG nuc-vg
                                     + thin-pool topolvm_thinpool + SSH keys
                                            │
                                            ▼
                                     первый SSH-вход → nuc-setup
                                     (hostname + /etc/hosts [+ статик. IP])
                                            │
                                            ▼
                                     kubeadm init/join — БЕЗ интернета
```

## Предварительные требования

1. **Packer ≥ 1.10**, **QEMU**, **crane**, **xorriso** (нужен Packer-у для
   `cd_files`; на macOS вместо него может использоваться `hdiutil`), а также
   **e2fsprogs** (keg-only) — для шага уменьшения raw-образа (`resize2fs`):

   ```bash
   brew install packer qemu crane xorriso e2fsprogs
   packer version               # проверено на 1.16.3
   qemu-system-x86_64 --version # проверено на 11.1.4
   crane version                # проверено на 0.22.1
   ```

2. **Интернет на сборщике**: cloud.debian.org, get.helm.sh, helm.cilium.io,
   github.com, registry.k8s.io, quay.io, ghcr.io, docker.io,
   download.docker.com, pkgs.k8s.io. В закрытом контуре интернет нужен **только**
   на этом шаге.

3. **~12 GiB свободного места** на сборщике (кэш cloud-образа 344 МБ + образы
   ~780 МБ + артефакт 6 ГиБ + временная копия root-раздела при уменьшении) и
   ~10 минут времени: гостю достаётся amd64, а хост — Apple Silicon, поэтому
   используется TCG-эмуляция. На x86_64/Linux с `/dev/kvm` передайте
   `-var accelerator=kvm`.

4. Версии внутри образа должны существовать в репозиториях: см.
   [`../docs/bootstrap-nodes.md`](../docs/bootstrap-nodes.md) (containerd 2.4.2,
   Kubernetes 1.36.7) и [`images.list`](images.list).

## Установка (сборка образа)

```bash
cd ~/work/k8s/homelab

# 1. Плагин qemu для Packer (скачивается один раз)
packer init packer/

# 2. Путь к cloud-образу. В Packer HCL нет env()/path.home, поэтому путь
#    передаётся переменной окружения (PKR_VAR_<имя переменной>) или через -var.
#    build.sh делает это сам, но для validate путь нужен явно:
export PKR_VAR_image_url="file://$PWD/packer/packer_cache/debian-13-genericcloud-amd64.qcow2"

# 3. Проверка синтаксиса и ссылок на файлы (без запуска сборки)
packer validate packer/

# 4. Сборка (каталог целиком: иначе variables.pkr.hcl не подхватится)
packer build -var http_port=8321 packer/

# проще — одной командой: кэш cloud-образа, артефакты, HTTP-сервер, сборка и сжатие
packer/build.sh
```

`packer/build.sh` перед `packer build`:

* скачивает **закреплённый** билд cloud-образа
  (`.../trixie/20261130-2678/debian-13-genericcloud-amd64-20261130-2678.qcow2`,
  SHA-256 `9f942609…ee5a0`) в `packer_cache/` и сверяет хеш;
* тянет helm 3.22.1, чарты Cilium 1.20.5 / TopoLVM 17.4.0 и все образы из
  [`images.list`](images.list) (`crane pull --platform linux/amd64`); для
  digest-ссылок сверяет digest тега с пином;
* поднимает локальный HTTP-сервер (`0.0.0.0:8321`, гость видит его как
  `10.0.2.2:8321`) — гость забирает образы **потоком**, поэтому на 6-гигабайтном
  диске не нужно хранить 780 МБ тарболов.

После `packer build` `build.sh` **уменьшает** `output/debian-13.8-k8s-node.raw`:
`e2fsck` → `resize2fs -M` (+`SHRINK_HEADROOM_MB`) на извлечённом root-разделе →
обрезка файла → переписывание GPT (primary+backup+CRC+protective MBR) на Python.
Отдельно можно ужать уже готовый образ без пересборки:
`PACKER_SKIP_BUILD=1 packer/build.sh`.

Порядок provisioners: `01-base` → `02-containerd` → `03-kubernetes` →
`04-images` → `05-assets` → `06-firstboot` → `07-hostname` → `99-cleanup`.
Каждый шаг идемпотентен.

## Проверка

```bash
# 1. Артефакт: формат, размер, контрольная сумма
qemu-img info  packer/output/debian-13.8-k8s-node.raw
shasum -a 256  packer/output/debian-13.8-k8s-node.raw
```

Ожидаемо: `file format: raw`, `disk size` (реально занято) ≈ 4,2 GiB. После шага
уменьшения (его делает `packer/build.sh`) `virtual size` — **≈ 5,4 GiB** вместо
исходных 6 GiB: `resize2fs -M` сжимает ext4 до последнего занятого блока,
добавляется запас (`SHRINK_HEADROOM_MB`), файл обрезается и GPT переписывается
с корректным backup-заголовком. `PACKER_SHRINK=0` оставляет 6 GiB.

> Почему не меньше: `resize2fs` **не перемещает** данные, поэтому offline-минимум
> ext4 — это последний занятый блок (в этом образе ≈ 5,2 GiB), а не объём занятых
> данных (4,06 GiB). Для более компактного образа собирайте с меньшим `disk_size`
> (данные лягут ниже) либо используйте `virt-resize`/libguestfs на Linux.

Проверить сам образ: загрузить в QEMU (BIOS или UEFI — образ гибридный) и зайти
по SSH. Быстрый вариант с увеличенным диском (проверяет firstboot-разметку):

```bash
cp packer/output/debian-13.8-k8s-node.raw /tmp/smoke.raw
qemu-img resize /tmp/smoke.raw 12G          # имитация «диска ноды»
qemu-system-x86_64 -machine q35 -accel tcg -m 4096 -smp 4 \
  -drive file=/tmp/smoke.raw,format=raw,if=virtio,snapshot=on \
  -netdev user,id=n0,hostfwd=tcp::2222-:22 -device virtio-net,netdev=n0 \
  -display none -vnc 127.0.0.1:42 -daemonize
ssh -p 2222 user@127.0.0.1                  # пароль: packer (placeholder)
```

Чек-лист внутри (повторяет «Проверка перед init» из
[`../docs/bootstrap-nodes.md`](../docs/bootstrap-nodes.md)):

```bash
sudo swapon --show                          # пусто (swapon лежит в /sbin — нужен sudo)
lsmod | grep -E '^(overlay|br_netfilter)'   # оба модуля
sudo sysctl -n net.ipv4.ip_forward          # 1
stat -fc %T /sys/fs/cgroup                  # cgroup2fs
sudo crictl version                         # RuntimeName: containerd, 2.4.2
kubeadm version -o short; kubelet --version # v1.36.7 / v1.36.7
sudo crictl images | wc -l                  # 14 строк: 13 образов + заголовок
sudo vgs; sudo lvs                          # nuc-vg + thin-pool topolvm_thinpool
ls /opt/offline/charts                      # cilium-1.20.5.tgz, topolvm-17.4.0.tgz
sudo systemctl is-enabled nuc-firstboot     # enabled
getent hosts "$(hostname)"                  # после nuc-setup: адрес ноды (не 127.x)
```

Ожидаемо: всё совпадает. На диске, увеличенном до 12 GiB, `nuc-firstboot`
делит место: корень `p1` ≈ 7,7 GiB (30% свободного), новая партиция `p2` ≈ 4,2 GiB
с VG `nuc-vg` и thin-pool `topolvm_thinpool`. На диске ровно 6 GiB свободного
места нет — юнит пишет предупреждение и пропускает переразбивку (загрузка
продолжается).

## Как перенести образ на ноду (закрытый контур)

1. Скопировать `packer/output/debian-13.8-k8s-node.raw` в закрытый контур.

2. Залить на диск ноды (NUC8i5BEK2 — NVMe/SATA; **всё содержимое диска будет
   уничтожено**; номер диска проверяется дважды, как в
   [`../docs/usb-install-debian.md`](../docs/usb-install-debian.md)):

   ```bash
   sudo dd if=debian-13.8-k8s-node.raw of=/dev/nvme0n1 bs=8M status=progress conv=fsync
   sudo sync
   ```

   Образ **гибридный**: в нём есть BIOS boot (p14) и ESP (p15), поэтому нода
   грузится и в UEFI (Secure Boot **off** — как в `docs/plan.md`), и в
   Legacy/CSM. UEFI предпочтителен: на ESP уже лежат `EFI/BOOT/BOOTX64.EFI` и
   `EFI/debian/grubx64.efi`.

3. Первый старт: `nuc-firstboot` растянет корень (`ROOT_GROW_PERCENT`, по
   умолчанию 30% свободного места), создаст партицию под VG `nuc-vg` + thin-pool
   `topolvm_thinpool` и пересоздаст SSH host keys.
   Проверить: `sudo journalctl -u nuc-firstboot -b`, `sudo vgs; sudo lvs`, `df -h /`.

4. Первый SSH-вход под `user`: запустится `nuc-setup` и спросит hostname/адрес
   (если DHCP не выдал резервированный `.11/.12/.13`). Неинтерактивная:

   ```bash
   sudo nuc-setup --hostname nuc2 --ip 192.168.88.12
   ```

5. Сменить placeholder-пароли: `passwd` и `sudo passwd root`.

6. Дальше — [`../docs/plan.md`](../docs/plan.md), Фаза 2: kube-vip + `kubeadm init`
   (образы уже в containerd, интернет не нужен).

## Как выдать приложению образ из закрытого реестра

Реестр — отдельный компонент: [`registry/README.md`](registry/README.md).

```bash
kubectl apply -f packer/registry/registry.yaml
# после того как образ залит (см. registry/README.md):
kubectl create deploy demo --image=192.168.88.210:5000/nginx:1.29.0
```

## Полезные параметры

| Переменная | По умолчанию | Назначение |
| --- | --- | --- |
| `image_url` | пусто → закреплённый билд (см. `build.sh`) | cloud-образ (путь или URL) |
| `image_checksum` | `sha256:9f942609…ee5a0` | SHA-256 cloud-образа |
| `disk_size` | `6144M` | размер диска при сборке; на ноде растягивается |
| `PACKER_SHRINK` | `1` | уменьшать raw-образ после сборки (`0` — выключить) |
| `SHRINK_HEADROOM_MB` | `256` | запас свободного места в корне при уменьшении |
| `PACKER_SKIP_BUILD` | `0` | `1` — не собирать, только уменьшить готовый `output/*.raw` |
| `PACKER_RAW` | `output/debian-13.8-k8s-node.raw` | путь к raw для режима уменьшения (если меняли `vm_name`) |
| `memory` / `cpus` | `2048` / `4` | ресурсы сборочной ВМ |
| `accelerator` | `tcg` | `kvm` на Linux/x86_64 |
| `http_port` | `8321` | порт HTTP-раздачи артефактов (гость: `10.0.2.2:<port>`) |
| `ssh_username` / `ssh_password` | `user` / `packer` | placeholder-учётка образа |
| `output_directory` | `output` | каталог артефактов |
| `/etc/default/nuc-firstboot` | `ROOT_GROW_PERCENT=30`, `MIN_FREE_GB=4` | как делить диск ноды между корнем и VG |

## Диагностика

| Симптом | Причина и решение |
| --- | --- |
| `packer build` висит после `Waiting for SSH` | cloud-init seed не подхватился: проверьте `cd_files`/`cd_label="cidata"` и наличие `xorriso`; пароль/пользователь — в `http-cloud-init/user-data` |
| `Output directory ... already exists` | в `packer/output/` лежит прошлый артефакт: `rm -rf packer/output` |
| `Qemu failed to start` / `Failed to lock byte 100` | QEMU не может взять блокировку образа (macOS FileProvider на `~/Downloads`): используйте `packer/build.sh` — он кэширует образ в `packer_cache/` |
| `Version '2.4.2-4~debian.13~trixie' ... not found` | репозиторий Docker обновился: `apt-cache madison containerd.io` и обновите пин здесь и в `docs/bootstrap-nodes.md` одним коммитом |
| `Version '1.36.7-1.1' ... not found` | то же для `pkgs.k8s.io` (`kubeadm`, `kubelet`, `kubectl`, `cri-tools`) |
| Cilium/TopoLVM в `ImagePullBackOff`, хотя образы в `crictl images` есть | у импортированного образа нет имени с digest (containerd присваивает имя только `repo:tag`): `04-images.sh` создаёт алиасы `repo@sha256:…` и `repo:tag@sha256:…`; проверьте `sudo ctr -n k8s.io images ls -q \| grep cilium` |
| `nuc-firstboot`: `ВНИМАНИЕ: свободного места меньше 4 GiB` | диск ноды не больше сборочного: TopoLVM работать не будет — нужен диск больше 6 GiB либо `MIN_FREE_GB`/`ROOT_GROW_PERCENT` под свои размеры |
| `lvmd`: `Thin pool not found` | пул не создан: `sudo lvcreate --type thin-pool -n topolvm_thinpool --extents 100%FREE nuc-vg` |
| после первого старта нет сети | имя интерфейса не подпадает под `Name=en* eth* wl*` в `/etc/systemd/network/10-dhcp-uplink.network` — добавьте шаблон |
| корень занял весь диск и VG не создалась | в образе остался `cloud-initramfs-growroot` (растягивает последнюю партицию): пересоберите образ — `99-cleanup.sh` его удаляет |
| все ноды с одинаковыми SSH-ключами | образ собран с непустым `machine-id`/host keys — пересоберите (это делает `99-cleanup.sh`) |
| артефакт лежит без расширения (`output/debian-13.8-k8s-node`) | так qemu-билдер создаёт raw-диск; `post-processor` переименовывает его в `.raw` (если отчёт упал — переименуйте вручную) |
| при уменьшении: «не найдены e2fsprogs» | keg-only `e2fsprogs` не установлен: `brew install e2fsprogs`. Образ остаётся 6 GiB, но рабочий. Глубже ужать offline на macOS нельзя (`resize2fs` не дефрагментирует) — уменьшите `disk_size` или используйте `virt-resize` на Linux |

## Удаление

```bash
# артефакты сборки (образ, кэш, артефакты) — они в .gitignore
rm -rf packer/output packer/packer_cache

# плагин Packer для qemu
rm -rf ~/.config/packer/plugins
```

На ноде образ «удаляется» только перезаписью диска (`dd` нового образа).

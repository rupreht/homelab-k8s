# images/cloud — образ ноды из cloud-образа Debian 13 (Packer + QEMU)

Сборка готового диска ноды Kubernetes из официального cloud-образа Debian
(`genericcloud`, qcow2, amd64). Внутри: containerd 2.4.2, kubeadm/kubelet/kubectl
1.36.7, образы Cilium/kube-vip/TopoLVM/registry в containerd, helm и чарты в
`/opt/offline`, chrony (источник — MikroTik), `sources.list` на
`mirror.yandex.ru`. Установщик Debian и preseed не используются: система уже
установлена, cloud-init получает seed с CD и создаёт пользователя/SSH. На ноде
остаётся залить образ (`dd`) и загрузиться — установка ОС и скачивание пакетов не
требуются.

| Файл | Назначение |
| --- | --- |
| `debian-k8s-node.pkr.hcl` | шаблон Packer (QEMU, `disk_image`, cloud-init seed через `cd_files`, provisioners, отчёт sha256) |
| `variables.pkr.hcl` | переменные: cloud-образ и его SHA-256, размер диска (6 GiB), RAM/vCPU, акселератор, placeholder-пароли, порт HTTP-раздачи |
| `build.sh` | обёртка: кэширует cloud-образ, готовит офлайн-артефакты (образы, чарты, helm), поднимает HTTP-сервер для гостя, запускает `packer build` и уменьшает raw-образ (ext4 → `resize2fs -M`, обрезка хвоста и GPT) |
| `http-cloud-init/user-data`, `meta-data` | cloud-init NoCloud seed: пользователь `user`/`sudo`, placeholder-пароли, включённый `sshd` |
| `scripts/01-base.sh` | пакеты, `sources.list` (mirror.yandex.ru), chrony, swap off, модули/sysctl, заготовка systemd-networkd |
| `scripts/02-containerd.sh` | containerd.io 2.4.2 (пин + hold), `SystemdCgroup=true`, `certs.d` для HTTP-реестра |
| `scripts/03-kubernetes.sh` | kubeadm/kubelet/kubectl 1.36.7, cri-tools, `apt-mark hold`, `crictl.yaml`, `kubeadm config images list` |
| `scripts/04-images.sh` | импорт образов потоком с HTTP-сервера сборщика (`curl … \| ctr images import -`), алиасы digest-ссылок, проверка |
| `scripts/05-assets.sh` | helm 3.22.1 и чарты Cilium/TopoLVM → `/opt/offline` |
| `scripts/06-firstboot.sh` | первый старт ноды: рост корня, партиция под VG `nuc-vg` + thin-pool, SSH host keys |
| `scripts/99-cleanup.sh` | отключение cloud-init, удаление `cloud-initramfs-growroot`, сброс `machine-id`/SSH host keys, переход на systemd-networkd, статический `resolv.conf` |
| `../common/nuc-setup.sh` | `nuc-setup`: интерактивные hostname/IP при первом SSH-входе + хук в `/etc/profile.d` |

## Схема

```
 сборщик (macOS/Linux)                             нода (NUC, закрытый контур)
 ─────────────────────                             ──────────────────────────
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

1. **Packer ≥ 1.10**, **QEMU**, **crane**, **xorriso** (для cloud-init seed —
   `cd_files`), **e2fsprogs** (keg-only) для шага уменьшения образа:

   ```bash
   brew install packer qemu crane xorriso e2fsprogs
   ```

2. Интернет на сборщике (список хостов — в [`../README.md`](../README.md)).
3. Пины версий должны существовать в репозиториях — см.
   [`../../docs/bootstrap-nodes.md`](../../docs/bootstrap-nodes.md) (containerd 2.4.2,
   Kubernetes 1.36.7) и [`../common/images.list`](../common/images.list).
4. ≈10 минут времени: гость amd64 на Apple Silicon собирается TCG-эмуляцией. На
   Linux/x86_64 с `/dev/kvm` передайте `-var accelerator=kvm`.

## Сборка

```bash
cd ~/work/k8s/homelab

# 1. Плагин qemu для Packer (скачивается один раз)
packer init images/cloud

# 2. Путь к cloud-образу. В HCL нет env()/path.home, поэтому путь передаётся
#    переменной окружения PKR_VAR_<имя>; build.sh делает это сам.
export PKR_VAR_image_url="file://$PWD/cache/cloud/debian-13-genericcloud-amd64.qcow2"

# 3. Проверка синтаксиса и ссылок на файлы (без сборки)
packer validate images/cloud

# 4. Сборка (каталог целиком: иначе variables.pkr.hcl не подхватится)
packer build -var http_port=8321 images/cloud

# проще — одной командой: кэш, артефакты, HTTP-сервер, сборка и сжатие
images/cloud/build.sh
```


`images/cloud/build.sh` перед `packer build`:

- скачивает закреплённый билд cloud-образа
  (`.../trixie/20261130-2678/debian-13-genericcloud-amd64-20261130-2678.qcow2`,
  SHA-256 `9f942609…ee5a0`) в `cache/cloud/` и сверяет хеш;
- тянет helm 3.22.1, чарты Cilium 1.20.5 / TopoLVM 17.4.0 и все образы из
  [`../common/images.list`](../common/images.list) (`crane pull --platform
  linux/amd64`) в `cache/http`; для digest-ссылок сверяет digest тега с пином;
- поднимает локальный HTTP-сервер (`0.0.0.0:8321`, гость видит его как
  `10.0.2.2:8321`) — гость забирает образы потоком, поэтому на диске 6 GiB не
  нужно хранить 780 МБ тарболов.

После `packer build` `build.sh` уменьшает `output/debian-13.8-k8s-node.raw`:
`e2fsck` → `resize2fs -M` (+`SHRINK_HEADROOM_MB`) на извлечённом root-разделе →
обрезка файла → переписывание GPT (primary+backup+CRC+protective MBR) на Python.
Ужать готовый образ без пересборки: `PACKER_SKIP_BUILD=1 images/cloud/build.sh`.

Порядок provisioners: `01-base` → `02-containerd` → `03-kubernetes` →
`04-images` → `05-assets` → `06-firstboot` → `nuc-setup` → `99-cleanup`. Каждый
шаг идемпотентен.

## Проверка

```bash
qemu-img info  images/cloud/output/debian-13.8-k8s-node.raw
shasum -a 256  images/cloud/output/debian-13.8-k8s-node.raw
```

Ожидаемо: `file format: raw`, `disk size` (занято) ≈ 4,2 GiB, `virtual size` ≈
5,4 GiB (вместо исходных 6 GiB). `PACKER_SHRINK=0` оставляет 6 GiB.

> Почему не меньше: `resize2fs` не перемещает данные, поэтому offline-минимум
> ext4 — последний занятый блок (в этом образе ≈ 5,2 GiB), а не объём занятых
> данных (4,06 GiB). Компактнее — меньший `disk_size` либо `virt-resize` на Linux.

Проверить сам образ: загрузить в QEMU (BIOS или UEFI — образ гибридный) и зайти по
SSH. Быстрый вариант с увеличенным диском (проверяет firstboot-разметку):

```bash
cp images/cloud/output/debian-13.8-k8s-node.raw /tmp/smoke.raw
qemu-img resize /tmp/smoke.raw 12G          # имитация «диска ноды»
qemu-system-x86_64 -machine q35 -accel tcg -m 4096 -smp 4 \
  -drive file=/tmp/smoke.raw,format=raw,if=virtio,snapshot=on \
  -netdev user,id=n0,hostfwd=tcp::2222-:22 -device virtio-net,netdev=n0 \
  -display none -vnc 127.0.0.1:42 -daemonize
ssh -p 2222 user@127.0.0.1                  # пароль: packer (placeholder)
```

Чек-лист внутри (повторяет «Проверка перед init» из
[`../../docs/bootstrap-nodes.md`](../../docs/bootstrap-nodes.md)):

```bash
sudo swapon --show                          # пусто
lsmod | grep -E '^(overlay|br_netfilter)'   # оба модуля
sudo sysctl -n net.ipv4.ip_forward          # 1
stat -fc %T /sys/fs/cgroup                  # cgroup2fs
sudo crictl version                         # RuntimeName: containerd, 2.4.2
kubeadm version -o short; kubelet --version # v1.36.7 / v1.36.7
sudo crictl images | wc -l                  # 14 строк: 13 образов + заголовок
sudo vgs; sudo lvs                          # nuc-vg + thin-pool topolvm_thinpool
ls /opt/offline/charts                      # cilium-1.20.5.tgz, topolvm-17.4.0.tgz
cat /etc/apt/sources.list                   # три строки mirror.yandex.ru
chronyc sources -v                          # ^*192.168.88.1 (после mikrotik/ntp.rsc)
sudo systemctl is-enabled nuc-firstboot     # enabled
getent hosts "$(hostname)"                  # после nuc-setup: адрес ноды (не 127.x)
```

Ожидаемо: всё совпадает. На диске, увеличенном до 12 GiB, `nuc-firstboot` делит
место: корень `p1` ≈ 7,7 GiB (30% свободного), новая партиция `p2` ≈ 4,2 GiB с VG
`nuc-vg` и thin-pool `topolvm_thinpool`. На диске ровно 6 GiB свободного места нет —
юнит пишет предупреждение и пропускает переразбивку (загрузка продолжается).

## Как перенести образ на ноду

1. Скопировать `images/cloud/output/debian-13.8-k8s-node.raw` в закрытый контур.

2. Залить на диск ноды (NUC8i5BEK2 — NVMe/SATA; всё содержимое диска
   уничтожается; номер диска проверяется дважды, как в
   [`../../docs/usb-install-debian.md`](../../docs/usb-install-debian.md)):

   ```bash
   sudo dd if=debian-13.8-k8s-node.raw of=/dev/nvme0n1 bs=8M status=progress conv=fsync
   sudo sync
   ```

   Образ гибридный: BIOS boot (p14) + ESP (p15), поэтому грузится в UEFI
   (Secure Boot off) и Legacy/CSM.

3. Первый старт: `nuc-firstboot` растянет корень (`ROOT_GROW_PERCENT`, 30%
   свободного места), создаст партицию под VG `nuc-vg` + thin-pool
   `topolvm_thinpool` и пересоздаст SSH host keys.
   Проверить: `sudo journalctl -u nuc-firstboot -b`, `sudo vgs; sudo lvs`, `df -h /`.

4. Первый SSH-вход под `user`: запустится `nuc-setup` и спросит hostname/адрес
   (если DHCP не выдал резервированный `.11/.12/.13`). Неинтерактивная:

   ```bash
   sudo nuc-setup --hostname nuc2 --ip 192.168.88.12
   ```

5. Сменить placeholder-пароли: `passwd` и `sudo passwd root`.

6. Дальше — [`../../docs/plan.md`](../../docs/plan.md), Фаза 2: kube-vip +
   `kubeadm init` (образы уже в containerd, интернет не нужен).

## Как выдать приложению образ из закрытого реестра

Реестр — отдельный компонент кластера:
[`../../k8s/registry/README.md`](../../k8s/registry/README.md).

```bash
kubectl apply -f k8s/registry/registry.yaml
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
| `PACKER_RAW` | `output/debian-13.8-k8s-node.raw` | путь к raw для режима уменьшения |
| `memory` / `cpus` | `2048` / `4` | ресурсы сборочной ВМ |
| `accelerator` | `tcg` | `kvm` на Linux/x86_64 |
| `http_port` | `8321` | порт HTTP-раздачи артефактов (гость: `10.0.2.2:<port>`) |
| `ssh_username` / `ssh_password` | `user` / `packer` | placeholder-учётка образа |
| `output_directory` | `output` | каталог артефактов внутри `images/cloud` |
| `/etc/default/nuc-firstboot` | `ROOT_GROW_PERCENT=30`, `MIN_FREE_GB=4` | как делить диск ноды между корнем и VG |

## Диагностика

| Симптом | Причина и решение |
| --- | --- |
| `packer build` висит после `Waiting for SSH` | cloud-init seed не подхватился: проверьте `cd_files`/`cd_label="cidata"` и наличие `xorriso`; пароль/пользователь — в `http-cloud-init/user-data` |
| `Output directory ... already exists` | в `images/cloud/output/` лежит прошлый артефакт: `rm -rf images/cloud/output` |
| `Qemu failed to start` / `Failed to lock byte 100` | QEMU не может взять блокировку образа (macOS FileProvider на `~/Downloads`): используйте `images/cloud/build.sh` — он кэширует образ в `cache/cloud/` |
| `Version '2.4.2-4~debian.13~trixie' ... not found` | репозиторий Docker обновился: `apt-cache madison containerd.io` и обновите пин здесь и в `docs/bootstrap-nodes.md` одним коммитом |
| `Version '1.36.7-1.1' ... not found` | то же для `pkgs.k8s.io` (`kubeadm`, `kubelet`, `kubectl`, `cri-tools`) |
| Cilium/TopoLVM в `ImagePullBackOff`, хотя образы в `crictl images` есть | у импортированного образа нет имени с digest: `04-images.sh` создаёт алиасы `repo@sha256:…` и `repo:tag@sha256:…`; проверьте `sudo ctr -n k8s.io images ls -q \| grep cilium` |
| `nuc-firstboot`: `ВНИМАНИЕ: свободного места меньше 4 GiB` | диск ноды не больше сборочного: TopoLVM работать не будет — нужен диск больше 6 GiB либо `MIN_FREE_GB`/`ROOT_GROW_PERCENT` под свои размеры |
| `lvmd`: `Thin pool not found` | пул не создан: `sudo lvcreate --type thin-pool -n topolvm_thinpool --extents 100%FREE nuc-vg` |
| после первого старта нет сети | имя интерфейса не подпадает под `Name=en* eth* wl*` в `/etc/systemd/network/10-dhcp-uplink.network` — добавьте шаблон |
| корень занял весь диск и VG не создалась | в образе остался `cloud-initramfs-growroot` (растягивает последнюю партицию): пересоберите — `99-cleanup.sh` его удаляет |
| все ноды с одинаковыми SSH-ключами | образ собран с непустым `machine-id`/host keys — пересоберите (это делает `99-cleanup.sh`) |
| артефакт лежит без расширения (`output/debian-13.8-k8s-node`) | так qemu-билдер создаёт raw-диск; `post-processor` переименовывает в `.raw` (если отчёт упал — переименуйте вручную) |
| при уменьшении: «не найдены e2fsprogs» | keg-only `e2fsprogs` не установлен: `brew install e2fsprogs`. Образ остаётся 6 GiB, но рабочий |

## Удаление

```bash
rm -rf images/cloud/output cache/cloud
rm -rf ~/.config/packer/plugins      # плагин Packer для qemu
```

На ноде образ «удаляется» только перезаписью диска (`dd` нового образа).


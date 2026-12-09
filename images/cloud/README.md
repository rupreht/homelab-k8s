# images/cloud — образ ноды Kubernetes из cloud-образа Debian 13 (Packer + QEMU)

Сборка готового диска ноды Kubernetes из официального cloud-образа Debian
(`genericcloud`, qcow2, amd64). Внутри: containerd 2.4.2, kubeadm/kubelet/kubectl
1.36.7, образы Cilium/kube-vip/TopoLVM/registry в containerd, helm и чарты в
`/opt/offline`, chrony (в лаборатории — MikroTik, в облаке — NTP провайдера),
`sources.list` на `mirror.yandex.ru`. Установщик Debian и preseed не используются:
система уже установлена, cloud-init получает seed с CD и создаёт пользователя/SSH.

Артефакт — это **образ диска**, а не установочный носитель: он загружается в
облако (OpenStack/Glance) или запускается как VM. Флешек и `dd` на физический
диск здесь нет — этот путь у [`../onprem/`](../onprem/README.md) (загрузочный
ISO + штатный установщик). Имена `nuc-*` внутри образа (`nuc-firstboot`,
`nuc-vg`, `nuc-setup`) — исторические: лаборатория собиралась на Intel NUC; к
модели железа они отношения не имеют и в облаке работают так же.

| Файл | Назначение |
| --- | --- |
| `debian-k8s-node.pkr.hcl` | шаблон Packer (QEMU, `disk_image`, cloud-init seed через `cd_files`, provisioners, отчёт sha256) |
| `variables.pkr.hcl` | переменные: cloud-образ и его SHA-256, размер диска (6 GiB), RAM/vCPU, акселератор, placeholder-пароли, `cloud_init_dir`, порт HTTP-раздачи |
| `build.sh` | обёртка: кэширует cloud-образ, рендерит seed с личными SSH-ключами, готовит офлайн-артефакты (образы, чарты, helm), поднимает HTTP-сервер для гостя, запускает `packer build` и уменьшает raw-образ (ext4 → `resize2fs -M`, обрезка хвоста и GPT) |
| `http-cloud-init/user-data`, `meta-data` | cloud-init NoCloud seed: пользователь `user`/`sudo`, placeholder-пароли, место под `ssh_authorized_keys` (рендерит `build.sh`), включённый `sshd` |
| `scripts/01-base.sh` | пакеты, `sources.list` (mirror.yandex.ru), chrony, swap off, модули/sysctl, заготовка systemd-networkd |
| `scripts/02-containerd.sh` | containerd.io 2.4.2 (пин + hold), `SystemdCgroup=true`, `certs.d` для HTTP-реестра |
| `scripts/03-kubernetes.sh` | kubeadm/kubelet/kubectl 1.36.7, cri-tools, `apt-mark hold`, `crictl.yaml`, `kubeadm config images list` |
| `scripts/04-images.sh` | импорт образов потоком с HTTP-сервера сборщика (`curl … \| ctr images import -`), алиасы digest-ссылок, проверка |
| `scripts/05-assets.sh` | helm 3.22.1 и чарты Cilium/TopoLVM → `/opt/offline` |
| `scripts/06-firstboot.sh` | первый старт инстанса: рост корня, партиция под VG `nuc-vg` + thin-pool, SSH host keys |
| `scripts/99-cleanup.sh` | cloud-init включён (ConfigDrive/NoCloud) + `cloud-init clean`, политика `/etc/cloud/cloud.cfg.d/99-homelab.cfg`, удаление `cloud-initramfs-growroot`, сброс `machine-id`/SSH host keys, systemd-networkd + systemd-resolved |
| `../common/nuc-setup.sh` | `nuc-setup`: интерактивные hostname/IP при первом SSH-входе + хук в `/etc/profile.d` |

## Схема

```
 сборщик (macOS/Linux)                            облако / VM (x86_64)
 ─────────────────────                            ────────────────────
 debian-13-genericcloud-amd64.qcow2 (Debian)
        │ + cloud-init seed (CD, cidata) + личные SSH-ключи сборщика
        │ Packer QEMU: disk_image → qcow2 клонируется и растягивается до 6 GiB
        ▼
 root ext4 (p1) + BIOS boot (p14) + ESP (p15)
        │ provisioners: пакеты, containerd, kubeadm,
        │ образы (потоком по HTTP) + helm/чарты
        ▼
 output/debian-13.8-k8s-node.raw ──► qcow2 ──► Glance ──► инстанс (root_gb ≥ 12)
                                                           │
                                                           ▼
                                                   cloud-init: ConfigDrive/NoCloud
                                                   (keypair --key-name, hostname)
                                                           │
                                                   первый старт: nuc-firstboot
                                                   grow root (30% free) + p2 под VG nuc-vg
                                                   + thin-pool topolvm_thinpool + SSH keys
                                                           │
                                                   первый SSH-вход → nuc-setup
                                                   (hostname + /etc/hosts [+ статик. IP])
                                                           │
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
5. **Личный SSH-ключ** (публичная часть) — `~/.ssh/id_ed25519.pub` или файл из
   `SSH_AUTHORIZED_KEYS_FILE`: он запекается в образ, чтобы вход работал там, где
   нет метаданных. Не обязателен, но без него первый вход — по placeholder-паролю
   или keypair из облака.
6. **Диск инстанса ≥ 6 GiB** (как у сборочного), рабочий минимум — **≥ 12 GiB**:
   `nuc-firstboot` создаёт партицию под VG `nuc-vg`, только если свободно
   ≥ 4 GiB («Диагностика», `/etc/default/nuc-firstboot`).
7. Для доставки в облако — `openstack` CLI (python-openstackclient 10.x) на
   рабочей машине. На сборщике он не нужен: сборка даёт файл образа.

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
- рендерит cloud-init seed: копирует `http-cloud-init/{user-data,meta-data}` в
  `.staging/cloud-init/` (каталог в `.gitignore`) и подставляет публичные ключи
  из `SSH_AUTHORIZED_KEYS_FILE` в `ssh_authorized_keys` пользователя `user`;
  Packer получает каталог через `-var cloud_init_dir`. Нет файла ключей — seed
  уходит без ключей, с предупреждением;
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

### Свой SSH-ключ в образе

`build.sh` подставляет публичные ключи в `user-data` — в поле
`ssh_authorized_keys` пользователя `user`. Это даёт вход по ключу там, где нет
метаданных: локальная VM, тест образа, стенд без ConfigDrive.

```bash
# по умолчанию берётся ~/.ssh/id_ed25519.pub
images/cloud/build.sh

# свой файл (одна строка = один ключ; можно несколько)
SSH_AUTHORIZED_KEYS_FILE=~/.ssh/work_ed25519.pub images/cloud/build.sh

# ключей нет вовсе — сборка без них, с предупреждением
SSH_AUTHORIZED_KEYS_FILE=/dev/null images/cloud/build.sh
```

- приватный ключ остаётся на сборщике: в образ попадает только `.pub`;
- отрендеренный seed лежит в `images/cloud/.staging/cloud-init/` (в
  `.gitignore`), а `http-cloud-init/user-data` остаётся шаблоном с маркерами
  `# __SSH_KEYS_BEGIN__` / `# __SSH_KEYS_END__`;
- `build.sh` печатает, сколько ключей подставлено, и (если в python3 есть PyYAML)
  проверяет, что YAML разбирается и ключей в нём столько же;
- в облаке ключ можно не запекать: OpenStack передаёт его через `--key-name`
  (cloud-init в образе включён, см. «Как доставить образ в облако»);
- ручной `packer build images/cloud` без `build.sh` собирает образ без ключей:
  в шаблоне между маркерами только комментарий, YAML валиден, вход — по
  placeholder-паролю.

## Проверка

```bash
qemu-img info  images/cloud/output/debian-13.8-k8s-node.raw
shasum -a 256  images/cloud/output/debian-13.8-k8s-node.raw

# формат для Glance: qcow2 компактнее (raw тоже принимается)
qemu-img convert -O qcow2 images/cloud/output/debian-13.8-k8s-node.raw /tmp/k8s-node.qcow2
qemu-img check /tmp/k8s-node.qcow2
```

Ожидаемо: `file format: raw`, `disk size` (занято) ≈ 4,2 GiB, `virtual size` ≈
5,4 GiB (вместо исходных 6 GiB). `PACKER_SHRINK=0` оставляет 6 GiB. После
конвертации `qemu-img check` — `No errors were found on the image`.

> Почему не меньше: `resize2fs` не перемещает данные, поэтому offline-минимум
> ext4 — последний занятый блок (в этом образе ≈ 5,2 GiB), а не объём занятых
> данных (4,06 GiB). Компактнее — меньший `disk_size` либо `virt-resize` на Linux.

Проверить сам образ: загрузить в QEMU (BIOS или UEFI — образ гибридный) с
**собственным seed'ом** — другим `instance-id`, другим hostname и вашим ключом.
Так проверяется то же, что в облаке делает OpenStack (метаданные + keypair):

```bash
cp images/cloud/output/debian-13.8-k8s-node.raw /tmp/smoke.raw
qemu-img resize /tmp/smoke.raw 12G          # имитация «диска инстанса»

# seed: instance-id/hostname как у нового инстанса; блок growpart из seed'а
# сборки вырезан — иначе cloud-init растянет корень на весь диск и nuc-firstboot
# не сможет создать партицию под VG (в облаке это делает 99-homelab.cfg)
mkdir -p /tmp/smoke-seed
sed -e 's/^instance-id:.*/instance-id: iid-smoke-0002/' \
    -e 's/^local-hostname:.*/local-hostname: smoke-node/' \
    images/cloud/.staging/cloud-init/meta-data > /tmp/smoke-seed/meta-data
sed -e 's/^hostname:.*/hostname: smoke-node/' \
    -e 's/^fqdn:.*/fqdn: smoke-node.homelab.local/' \
    -e '/^growpart:/,/^resize_rootfs:/d' \
    images/cloud/.staging/cloud-init/user-data > /tmp/smoke-seed/user-data
xorriso -as mkisofs -output /tmp/smoke-seed.iso -volid cidata -joliet -rock /tmp/smoke-seed

qemu-system-x86_64 -machine q35 -accel tcg -m 4096 -smp 4 \
  -drive file=/tmp/smoke.raw,format=raw,if=virtio,snapshot=on \
  -drive file=/tmp/smoke-seed.iso,format=raw,media=cdrom \
  -netdev user,id=n0,hostfwd=tcp::2222-:22 -device virtio-net,netdev=n0 \
  -display none -vnc 127.0.0.1:42 -daemonize
ssh -i ~/.ssh/id_ed25519 -p 2222 user@127.0.0.1    # вход по ключу, без пароля
```

Чек-лист внутри (первая часть повторяет «Проверка перед init» из
[`../../docs/bootstrap-nodes.md`](../../docs/bootstrap-nodes.md)):

```bash
cloud-init status --long                    # status: done
ls -l ~/.ssh/authorized_keys                # ключ из seed
hostname                                    # smoke-node (из seed)
lsblk                                       # p2 создана, корень НЕ растянут на 12 GiB
sudo vgs; sudo lvs                          # nuc-vg + thin-pool topolvm_thinpool
resolvectl status | sed -n '1,8p'           # DNS из DHCP (в QEMU user-net — 10.0.2.3)
sudo systemctl is-enabled nuc-firstboot cloud-init-main.service   # enabled / enabled (cloud-init 25.1+)
sudo swapon --show                          # пусто
lsmod | grep -E '^(overlay|br_netfilter)'   # оба модуля
sudo sysctl -n net.ipv4.ip_forward          # 1
stat -fc %T /sys/fs/cgroup                  # cgroup2fs
sudo crictl version                         # RuntimeName: containerd, 2.4.2
kubeadm version -o short; kubelet --version # v1.36.7 / v1.36.7
sudo crictl images | wc -l                  # 14 строк: 13 образов + заголовок
ls /opt/offline/charts                      # cilium-1.20.5.tgz, topolvm-17.4.0.tgz
cat /etc/apt/sources.list                   # три строки mirror.yandex.ru
getent hosts "$(hostname)"                  # после nuc-setup: адрес инстанса (не 127.x)
```

Ожидаемо: всё совпадает. На диске, увеличенном до 12 GiB, `nuc-firstboot` делит
место: корень `p1` ≈ 7,7 GiB (30% свободного), новая партиция `p2` ≈ 4,2 GiB с VG
`nuc-vg` и thin-pool `topolvm_thinpool`. На диске ровно 6 GiB свободного места нет —
юнит пишет предупреждение и пропускает переразбивку (загрузка продолжается).
`chronyc sources` в этом стенде пуст: NTP-источник из `01-base.sh`
(MikroTik `192.168.88.1`) доступен только в лабораторной сети — в облаке время
берётся от NTP провайдера, конфиг chrony там нужно поправить (см. «Диагностика»).

## Как доставить образ в облако

1. Конвертировать raw в qcow2 (компактнее передавать; Glance принимает и `raw` —
   он удобнее, если бэкенд Glance на Ceph/RBD):

   ```bash
   qemu-img convert -O qcow2 images/cloud/output/debian-13.8-k8s-node.raw /tmp/k8s-node.qcow2
   qemu-img check /tmp/k8s-node.qcow2      # No errors were found on the image
   ```

2. Загрузить образ в Glance. Команда выполняется на машине с `openstack` CLI
   (синтаксис — python-openstackclient 10.x; на сборщике CLI нет):

   ```bash
   openstack image create \
     --disk-format qcow2 --container-format bare --file /tmp/k8s-node.qcow2 \
     --min-disk 6 --min-ram 2048 \
     --property hw_disk_bus=virtio \
     --property os_type=linux --property os_distro=debian --property os_version=13 \
     debian-13.8-k8s-node-v1.36.7
   ```

   - `--min-disk 6` — виртуальный размер образа: флейвор с `root_gb` меньше не
     запустится. Рабочий минимум — `root_gb ≥ 12`, иначе `nuc-firstboot` не
     создаст партицию под VG (см. «Предварительные требования»);
   - `hw_disk_bus=virtio` — интерфейс диска, на котором образ проверялся. Для SCSI
     задавайте пару `--property hw_disk_bus=scsi --property hw_scsi_model=virtio-scsi`;
     `hw_machine_type`/`hw_firmware_type` не задаются: образ гибридный (BIOS boot
     + ESP) и грузится дефолтным SeaBIOS. Для UEFI нужен OVMF на вычислительных
     узлах и `--property hw_firmware_type=uefi`;
   - `os_distro`/`os_version` — справочные свойства Glance (учёт квот, узнавание
     дистрибутива).

3. Создать инстанс, передав свой keypair (имена флейвора/сети — ваши):

   ```bash
   openstack server create \
     --image debian-13.8-k8s-node-v1.36.7 --flavor <flavor с root_gb ≥ 12> \
     --key-name <ваш-keypair> --network <сеть> k8s-node-1
   ```

   Ключ приходит пользователю `user`: cloud-init в образе включён, а
   `system_info.default_user` в `/etc/cloud/cloud.cfg.d/99-homelab.cfg` переопределён
   с дефолтного `debian` на `user`. Если в облаке нет HTTP-метаданных, включите
   config drive — в python-openstackclient это опция `--config-drive`
   (см. `openstack server create --help`).

4. Первый старт: cloud-init забирает keypair/hostname из метаданных, затем
   `nuc-firstboot` растягивает корень (`ROOT_GROW_PERCENT`, 30% свободного места),
   создаёт партицию под VG `nuc-vg` + thin-pool `topolvm_thinpool` и пересоздаёт
   SSH host keys. Рост корня на весь диск при этом выключен (`growpart: off`
   в 99-homelab.cfg) — иначе VG создать негде.

   ```bash
   ssh user@<ip инстанса>                    # вход по ключу
   cloud-init status --long                  # status: done
   lsblk                                     # p2 создана, корень не на весь диск
   sudo journalctl -u nuc-firstboot -b
   sudo vgs; sudo lvs                        # nuc-vg + thin-pool topolvm_thinpool
   resolvectl status | sed -n '1,8p'         # DNS из DHCP облака
   ```

5. Сменить placeholder-пароли (резервный вход): `passwd` и `sudo passwd root`.

6. hostname для kubeadm: имя инстанса из метаданных либо
   `sudo nuc-setup --hostname nuc1` (адрес — DHCP или `--ip`). Дальше —
   [`../../docs/plan.md`](../../docs/plan.md), Фаза 2: kube-vip + `kubeadm init`
   (образы уже в containerd, интернет не нужен).

> Время (chrony): `01-base.sh` настраивает NTP на MikroTik `192.168.88.1` — это
> адрес лаборатории. В облаке поправьте `/etc/chrony/chrony.conf` на NTP
> провайдера, иначе часы уплывут и etcd/сертификаты начнут ругаться
> (см. «Диагностика»).

> Флешки и `dd` на диск здесь не нужны: артефакт — образ диска. Запись на
> физический носитель и загрузочная флешка — путь
> [`../onprem/`](../onprem/README.md) (ISO + штатный установщик).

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
| `disk_size` | `6144M` | размер диска при сборке; в инстансе растягивается |
| `cloud_init_dir` | `http-cloud-init` | каталог seed'а cloud-init; `build.sh` передаёт `.staging/cloud-init` |
| `SSH_AUTHORIZED_KEYS_FILE` | `~/.ssh/id_ed25519.pub` | файл с публичными ключами для `ssh_authorized_keys` (env, не `-var`) |
| `PACKER_SHRINK` | `1` | уменьшать raw-образ после сборки (`0` — выключить) |
| `SHRINK_HEADROOM_MB` | `256` | запас свободного места в корне при уменьшении |
| `PACKER_SKIP_BUILD` | `0` | `1` — не собирать, только уменьшить готовый `output/*.raw` |
| `PACKER_RAW` | `output/debian-13.8-k8s-node.raw` | путь к raw для режима уменьшения |
| `memory` / `cpus` | `2048` / `4` | ресурсы сборочной ВМ |
| `accelerator` | `tcg` | `kvm` на Linux/x86_64 |
| `http_port` | `8321` | порт HTTP-раздачи артефактов (гость: `10.0.2.2:<port>`) |
| `ssh_username` / `ssh_password` | `user` / `packer` | placeholder-учётка образа |
| `output_directory` | `output` | каталог артефактов внутри `images/cloud` |
| `/etc/default/nuc-firstboot` | `ROOT_GROW_PERCENT=30`, `MIN_FREE_GB=4` | как делить диск инстанса между корнем и VG |
| `/etc/cloud/cloud.cfg.d/99-homelab.cfg` | `datasource_list: [ConfigDrive, NoCloud, None]`, `growpart: off`, `default_user: user` | политика cloud-init в инстансе |

## Диагностика

| Симптом | Причина и решение |
| --- | --- |
| `packer build` висит после `Waiting for SSH` | cloud-init seed не подхватился: проверьте `cd_files`/`cd_label="cidata"`, `-var cloud_init_dir` и наличие `xorriso`; пользователь/пароль — в `http-cloud-init/user-data` |
| `build.sh`: `ключей в user-data: 0` | нет файла из `SSH_AUTHORIZED_KEYS_FILE` или в нём нет строк `ssh-*`/`ecdsa-*`/`sk-*`: образ собирается без ключей, вход по паролю |
| `ОШИБКА: в user-data нет маркеров __SSH_KEYS_BEGIN__/__SSH_KEYS_END__` | маркеры удалили из `http-cloud-init/user-data`; верните их (между ними — только комментарий) |
| `Output directory ... already exists` | в `images/cloud/output/` лежит прошлый артефакт: `rm -rf images/cloud/output` |
| `Qemu failed to start` / `Failed to lock byte 100` | QEMU не может взять блокировку образа (macOS FileProvider на `~/Downloads`): используйте `images/cloud/build.sh` — он кэширует образ в `cache/cloud/` |
| `Version '2.4.2-4~debian.13~trixie' ... not found` | репозиторий Docker обновился: `apt-cache madison containerd.io` и обновите пин здесь и в `docs/bootstrap-nodes.md` одним коммитом |
| `Version '1.36.7-1.1' ... not found` | то же для `pkgs.k8s.io` (`kubeadm`, `kubelet`, `kubectl`, `cri-tools`) |
| Cilium/TopoLVM в `ImagePullBackOff`, хотя образы в `crictl images` есть | у импортированного образа нет имени с digest: `04-images.sh` создаёт алиасы `repo@sha256:…` и `repo:tag@sha256:…`; проверьте `sudo ctr -n k8s.io images ls -q \| grep cilium` |
| В облаке не применился keypair из `--key-name` | cloud-init не нашёл datasource: в облаке без HTTP-метаданных нужен config drive (`openstack server create --help`, опция `--config-drive`). Проверка на инстансе: `cloud-init status --long`; образ должен быть собран после `cloud-init clean` (`99-cleanup.sh`) |
| В облаке нет SSH-доступа вообще | образ старой сборки (cloud-init был отключён) или seed без ключей: пересоберите; `--key-name` в инстанс только для образа с `99-homelab.cfg` |
| Пароль `packer` принимается, а ключ нет | `PasswordAuthentication yes` работает, ключ не дошёл: смотрите `/var/log/cloud-init.log`, `ls -l /home/user/.ssh/authorized_keys` |
| `nuc-firstboot`: `ВНИМАНИЕ: свободного места меньше 4 GiB` | диск инстанса не больше сборочного: TopoLVM работать не будет — нужен `root_gb ≥ 12` либо `MIN_FREE_GB`/`ROOT_GROW_PERCENT` под свои размеры |
| `lvmd`: `Thin pool not found` | пул не создан: `sudo lvcreate --type thin-pool -n topolvm_thinpool --extents 100%FREE nuc-vg` |
| после первого старта нет сети | имя интерфейса не подпадает под `Name=en* eth* wl*` в `/etc/systemd/network/10-dhcp-uplink.network` — добавьте шаблон |
| нет DNS на инстансе | `systemd-resolved` выключен / DHCP не отдал DNS: `systemctl status systemd-resolved`, `resolvectl status`, `ls -l /etc/resolv.conf` (симлинк на `stub-resolv.conf`) |
| корень занял весь диск и VG не создалась | работает `growpart` (cloud-init растянул корень на весь диск): проверьте `/etc/cloud/cloud.cfg.d/99-homelab.cfg` (`growpart: off`) и удаление `cloud-initramfs-growroot` в `99-cleanup.sh`; при тесте образа в QEMU — не подсовывайте seed с `growpart: auto` |
| часы в облаке уплывают | chrony из `01-base.sh` смотрит на MikroTik `192.168.88.1` — в облаке недоступен: укажите NTP провайдера в `/etc/chrony/chrony.conf` и `systemctl restart chrony` |
| все инстансы с одинаковыми SSH-ключами | образ собран с непустым `machine-id`/host keys — пересоберите (это делает `99-cleanup.sh`) |
| артефакт лежит без расширения (`output/debian-13.8-k8s-node`) | так qemu-билдер создаёт raw-диск; `post-processor` переименовывает в `.raw` (если отчёт упал — переименуйте вручную) |
| при уменьшении: «не найдены e2fsprogs» | keg-only `e2fsprogs` не установлен: `brew install e2fsprogs`. Образ остаётся 6 GiB, но рабочий |

## Удаление

```bash
rm -rf images/cloud/output images/cloud/.staging cache/cloud
rm -rf ~/.config/packer/plugins      # плагин Packer для qemu
```

В облаке образ удаляется штатно: `openstack image delete debian-13.8-k8s-node-v1.36.7`
(инстансы, созданные из него, при этом продолжают работать).


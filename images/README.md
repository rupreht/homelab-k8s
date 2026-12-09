# images — сборка образов ноды Kubernetes (on-premise и cloud)

Два независимых пути получить ноду Debian 13.8 с containerd 2.4.2,
kubeadm/kubelet/kubectl 1.36.8, образами Cilium 1.20.5 / kube-vip / TopoLVM /
registry в containerd и helm + чартами в `/opt/offline`. Нода после установки не
требует интернета.

| Каталог | База | Инструменты | Артефакт | Сценарий |
| --- | --- | --- | --- | --- |
| [`cloud/`](cloud/README.md) | официальный cloud-образ Debian 13 (qcow2, amd64) | Packer + QEMU | `cloud/output/debian-13.8-k8s-node.raw` (≈5,4 GiB) | образ диска: загрузка в облако (OpenStack/Glance) или запуск как VM |
| [`onprem/`](onprem/README.md) | Debian 13.8 **DVD-1** + preseed | `xorriso` (Packer не используется) | `onprem/output/debian-13.8.0-amd64-DVD-1-preseed.iso` | загрузочная флешка, ОС ставит штатный установщик |
| `common/` | — | — | — | общее для обеих сборок: `images.list`, `nuc-setup.sh` |

## Общие файлы

| Файл | Назначение |
| --- | --- |
| `common/images.list` | пины образов containerd (control-plane kubeadm, Cilium, kube-vip, TopoLVM, registry). Читают обе сборки |
| `common/nuc-setup.sh` | `/usr/local/sbin/nuc-setup`: hostname / статический IP при первом SSH-входе (provisioner `cloud`, `late-command.sh` в `onprem`) |

## Схема

```
       общий кэш (gitignore)                       сборка                        артефакт
 ┌──────────────────────────────┐
 │ cache/cloud/*.qcow2          │──► cloud/build.sh (Packer, QEMU)  ──► cloud/output/*.raw   ──► qcow2/Glance ──► инстанс (VM)
 │ cache/iso/debian-13.8.0-*.iso│──► onprem/build.sh (xorriso)      ──► onprem/output/*.iso ──► dd на флешку
 │ cache/http/{images,charts,..}│◄── обе сборки берут отсюда тарболы, чарты и helm
 └──────────────────────────────┘
```

Обе сборки читают общий `cache/http`: `cloud/build.sh` наполняет его и раздаёт
гостю по HTTP, `onprem/build.sh` берёт оттуда же тарболы (`USE_CACHE=1`), если они
уже есть. Поэтому порядок сборки любой; вторая сборка проходит без повторной
загрузки образов и чартов.

## Предварительные требования

1. Сборщик — macOS (Intel/Apple Silicon) или Linux; интернет нужен **только** на
   сборке: `cloud.debian.org`, `mirror.yandex.ru`, `download.docker.com`,
   `pkgs.k8s.io`, `get.helm.sh`, `helm.cilium.io`, `github.com`, `registry.k8s.io`,
   `quay.io`, `ghcr.io`, `docker.io`.
2. Инструменты:

   ```bash
   brew install packer qemu crane xorriso e2fsprogs
   packer version                # проверено 1.16.3
   qemu-system-x86_64 --version  # проверено 11.1.4
   crane version                 # проверено 0.22.1
   ```

   `e2fsprogs` нужен только для уменьшения raw-образа в `cloud/`, `xorriso` — для
   перепаковки ISO и для cloud-init seed (`cd_files`).
3. Свободное место: ≈12 GiB (кэш + оба артефакта + временная копия root-раздела при
   сжатии).
4. Пины версий должны существовать в репозиториях: containerd.io 2.4.2,
   Kubernetes 1.36.8, cri-tools 1.36.0, Cilium 1.20.5, TopoLVM 17.4.0,
   Gateway API 1.6.3 — см. `common/images.list` и
   [`../docs/bootstrap-nodes.md`](../docs/bootstrap-nodes.md).

## Кэш

`cache/` в корне репозитория (`.gitignore`), общий для обеих сборок:

| Каталог | Содержимое |
| --- | --- |
| `cache/iso/` | `debian-13.8.0-amd64-DVD-1.iso`, `debian-13.8.0-amd64-netinst.iso` |
| `cache/cloud/` | `debian-13-genericcloud-amd64.qcow2` + `PACKER_CACHE_DIR` |
| `cache/http/` | `images/*.tar`, `charts/*.tgz`, `helm-*.tar.gz`, `images.list`, `hosts.extra` |

Кэш переиспользуется: повторная сборка не скачивает DVD, cloud-образ, образы
контейнеров и чарты заново. Удаляется целиком (`rm -rf cache`) без потери данных
репозитория — всё восстановится при следующей сборке.

## Проверка

```bash
# артефакты
qemu-img info images/cloud/output/debian-13.8-k8s-node.raw
qemu-img info images/onprem/output/debian-13.8.0-amd64-DVD-1-preseed.iso
shasum -a 256 images/cloud/output/*.raw images/onprem/output/*.iso

# содержимое ISO: preseed и offline-extras
xorriso -indev images/onprem/output/debian-13.8.0-amd64-DVD-1-preseed.iso \
  -find /preseed -exec lsdl
xorriso -indev images/onprem/output/debian-13.8.0-amd64-DVD-1-preseed.iso \
  -find /offline -maxdepth 1 -exec lsdl

# загрузка BIOS + UEFI в одном образе
xorriso -indev images/onprem/output/debian-13.8.0-amd64-DVD-1-preseed.iso \
  -report_el_torito as_mkisofs
```

Ожидаемо: `raw` для обоих файлов; в El Torito две записи (`isolinux/isolinux.bin` —
BIOS, `boot/grub/efi.img` — UEFI); в дереве есть `/preseed/preseed.cfg`,
`/preseed/late-command.sh`, `/preseed/scripts/*.sh` и каталоги `/offline/*`.

Проверка на ноде и порядок ввода — в README соответствующего пути, дальше —
[`../docs/plan.md`](../docs/plan.md) (Фаза 2: kube-vip + `kubeadm init`).

## Удаление

```bash
rm -rf cache images/cloud/output images/onprem/{build,output,assets}
rm -rf ~/.config/packer/plugins      # плагин Packer для qemu
```

На ноде образ «удаляется» только перезаписью диска (`dd` нового образа).

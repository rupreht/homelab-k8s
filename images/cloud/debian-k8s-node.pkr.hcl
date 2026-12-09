# Golden-образ ноды Kubernetes для закрытого контура (база — Debian 13.8
# genericcloud qcow2, amd64).
#
# Что собирается:
#   * QEMU-гость в BIOS-режиме из официального cloud-образа Debian
#     (disk_image = true): установщик не нужен;
#   * cloud-init получает seed с CD (cd_files + cd_label = "cidata"): пользователь
#     user/sudo, placeholder-пароли, включённый sshd;
#   * provisioners повторяют docs/bootstrap-nodes.md и запекают образы
#     контейнеров + helm-чарты (раздаются локальным HTTP-сервером сборщика);
#   * результат — raw-диск: загружается в облако как образ диска
#     (OpenStack/Glance) или запускается как VM, без интернета. LVM VG nuc-vg и
#     thin-pool создаются при первом старте (рост корня под реальный диск).
#
# Сборка (из корня репозитория):
#   packer init images/cloud
#   packer validate images/cloud
#   packer build images/cloud
#   либо одной командой: images/cloud/build.sh
#
# Почему cloud-образ, а не netinst + preseed: в образе уже установлена система с
# cloud-init и sshd — нет интерактивного установщика, нет ввода через VNC, сборка
# быстрее и воспроизводимее.

packer {
  required_version = ">= 1.10.0"
  required_plugins {
    qemu = {
      source  = "github.com/hashicorp/qemu"
      version = "~> 1.1.8"
    }
  }
}

locals {
  # Каталог артефактов относительно этого файла: images/cloud/output/.
  output_directory = "${path.root}/${var.output_directory}"

  # Гость обращается к HTTP-серверу сборщика по адресу 10.0.2.2 (QEMU user-net).
  guest_http = "http://10.0.2.2:${var.http_port}"
}

source "qemu" "debian_k8s_node" {
  # Путь/URL к cloud-образу передаётся извне: build.sh подставляет локальный
  # закэшированный qcow2, либо задайте -var image_url=... / PKR_VAR_image_url=...
  iso_url      = var.image_url
  iso_checksum = var.image_checksum

  output_directory = local.output_directory
  vm_name          = var.vm_name
  format           = "raw"

  # disk_image: iso_url — это готовый образ; Packer клонирует его и растягивает
  # до disk_size (qemu-img resize) перед загрузкой.
  disk_image = true

  disk_size      = var.disk_size
  disk_interface = "virtio"
  disk_cache     = "unsafe"
  disk_discard   = "unmap"

  memory       = var.memory
  cpus         = var.cpus
  accelerator  = var.accelerator
  machine_type = "q35"
  headless     = var.headless
  net_device   = "virtio-net"

  # cloud-init seed (NoCloud): CD с меткой cidata и файлами user-data/meta-data.
  # Каталог берётся из cloud_init_dir: build.sh передаёт `.staging/cloud-init`,
  # где user-data уже отрендерен с личными SSH-ключами (см. build.sh).
  # Для создания ISO Packer использует xorriso/mkisofs/hdiutil (см. README).
  cd_files = [
    "${path.root}/${var.cloud_init_dir}/user-data",
    "${path.root}/${var.cloud_init_dir}/meta-data",
  ]
  cd_label = "cidata"

  ssh_username           = var.ssh_username
  ssh_password           = var.ssh_password
  ssh_timeout            = var.ssh_timeout
  ssh_handshake_attempts = 60

  # Установщика нет: GRUB в образе выбирает единственную запись сам.
  boot_wait = var.boot_wait

  shutdown_command = "echo '${var.ssh_password}' | sudo -S shutdown -P now"
  shutdown_timeout = "15m"
}

build {
  name    = "debian-k8s-node"
  sources = ["source.qemu.debian_k8s_node"]

  # Каждый шаг идемпотентен и повторяет соответствующий раздел
  # docs/bootstrap-nodes.md — порядок важен (containerd → k8s → образы → чарты).
  # Артефакты (образы, чарты, helm) гость забирает с локального HTTP-сервера
  # сборщика: в ВМ ничего не заливается целиком, диск при сборке — 6 GiB.
  # HTTP_BASE передаётся только шагам, которые действительно качают артефакты
  # (01, 04, 05): остальным он не нужен и лишь маскирует зависимость от сети.
  provisioner "shell" {
    execute_command = "echo '${var.ssh_password}' | sudo -S -E bash -eux '{{ .Path }}'"
    environment_vars = [
      "HTTP_BASE=${local.guest_http}",
    ]
    script = "${path.root}/scripts/01-base.sh"
  }

  provisioner "shell" {
    execute_command = "echo '${var.ssh_password}' | sudo -S -E bash -eux '{{ .Path }}'"
    script          = "${path.root}/scripts/02-containerd.sh"
  }

  provisioner "shell" {
    execute_command = "echo '${var.ssh_password}' | sudo -S -E bash -eux '{{ .Path }}'"
    script          = "${path.root}/scripts/03-kubernetes.sh"
  }

  provisioner "shell" {
    execute_command  = "echo '${var.ssh_password}' | sudo -S -E bash -eux '{{ .Path }}'"
    environment_vars = ["HTTP_BASE=${local.guest_http}"]
    script           = "${path.root}/scripts/04-images.sh"
  }

  provisioner "shell" {
    execute_command  = "echo '${var.ssh_password}' | sudo -S -E bash -eux '{{ .Path }}'"
    environment_vars = ["HTTP_BASE=${local.guest_http}"]
    script           = "${path.root}/scripts/05-assets.sh"
  }

  # Первый старт (нода или VM): рост корня, создание VG nuc-vg + thin-pool,
  # SSH host keys.
  provisioner "shell" {
    execute_command = "echo '${var.ssh_password}' | sudo -S -E bash -eux '{{ .Path }}'"
    script          = "${path.root}/scripts/06-firstboot.sh"
  }

  # Первичная настройка hostname/IP при первом SSH-входе (общий скрипт обеих
  # сборок: images/common/nuc-setup.sh).
  provisioner "shell" {
    execute_command = "echo '${var.ssh_password}' | sudo -S -E bash -eux '{{ .Path }}'"
    script          = "${path.root}/../common/nuc-setup.sh"
  }

  provisioner "shell" {
    execute_command = "echo '${var.ssh_password}' | sudo -S -E bash -eux '{{ .Path }}'"
    script          = "${path.root}/scripts/99-cleanup.sh"
  }

  # Отчёт по артефакту: формат, размер, SHA-256 (для переноса в закрытый контур).
  # Имя по умолчанию у qemu-билдера — <vm_name> без расширения (диск уже raw),
  # поэтому переименовываем в .raw. Все шаги не фатальны: ошибка в отчёте не
  # должна приводить к удалению уже собранного образа.
  post-processor "shell-local" {
    inline = [
      "cd \"${local.output_directory}\"",
      "if [ -f \"${var.vm_name}\" ]; then mv -f \"${var.vm_name}\" \"${var.vm_name}.raw\"; fi",
      "ls -la .",
      "qemu-img info \"${var.vm_name}.raw\" || echo 'ПРЕДУПРЕЖДЕНИЕ: не удалось прочитать ${var.vm_name}.raw'",
      "shasum -a 256 \"${var.vm_name}.raw\" || echo 'ПРЕДУПРЕЖДЕНИЕ: не удалось посчитать SHA-256'",
      "echo '--- готово ---'",
    ]
  }
}

# Переменные сборки golden-образа ноды Kubernetes (Debian 13.8, amd64).
#
# База — официальный cloud-образ Debian (genericcloud, qcow2): в нём уже есть
# установленная система, cloud-init, openssh-server и sudo. Установщик и preseed
# не используются, поэтому сборка идёт заметно быстрее и детерминированнее.
#
# Значения по умолчанию рассчитаны на сборку с macOS (Apple Silicon):
#   * accelerator = "tcg": на arm64-хосте QEMU не умеет KVM для x86_64-гостя,
#     поэтому сборка идёт программной эмуляцией. На Linux/x86_64 с /dev/kvm
#     передайте -var accelerator=kvm — будет в разы быстрее;
#   * сборка идёт в BIOS-режиме (SeaBIOS): cloud-образ имеет GPT с одной
#     ext4-партицией и без ESP. Инстанс в облаке (OpenStack/Glance) грузится
#     дефолтным BIOS; для UEFI нужен OVMF и hw_firmware_type=uefi (см. README,
#     «Как доставить образ в облако»).
#
# ВАЖНО: ssh_password — placeholder. Он действует только внутри образа и должен
# быть сменён при первом входе (см. README, раздел «Первый вход на ноду»).

variable "image_url" {
  type        = string
  description = "URL или путь к debian-13-genericcloud-amd64.qcow2; пусто = закреплённый билд (см. build.sh)"
  default     = ""
}

variable "image_checksum" {
  type        = string
  description = "SHA-256 cloud-образа (закреплённый билд 20261130-2678)"
  default     = "sha256:9f9426098bc304df13ad8e5009529264f99f2ea5a3c9f0fda9759f74d25ee5a0"
}

variable "vm_name" {
  type        = string
  description = "Имя файла образа без расширения (на выходе — <vm_name>.raw)"
  default     = "debian-13.8-k8s-node"
}

variable "output_directory" {
  type        = string
  description = "Каталог артефактов сборки (raw-образ)"
  default     = "output"
}

# Размер диска при сборке. 6 GiB — минимум, при котором в образ влезают пакеты
# и образы контейнеров (control-plane + Cilium + TopoLVM + kube-vip + registry).
# Образы импортируются по одному (потоком по HTTP) и сразу удаляются, поэтому
# пик занятости не превышает размера самого большого тарбола.
# В инстансе/на ноде диск расширяется при первом старте (scripts/06-firstboot.sh).
variable "disk_size" {
  type        = string
  description = "Размер виртуального диска при сборке (M/G)"
  default     = "6144M"
}

variable "memory" {
  type        = number
  description = "RAM гостя при сборке, MiB"
  default     = 2048
}

variable "cpus" {
  type        = number
  description = "vCPU гостя при сборке"
  default     = 4
}

variable "accelerator" {
  type        = string
  description = "Акселератор QEMU: tcg (универсально) или kvm (Linux/x86_64 с /dev/kvm)"
  default     = "tcg"
}

variable "headless" {
  type        = bool
  description = "Без графического окна"
  default     = true
}

variable "boot_wait" {
  type        = string
  description = "Пауза перед ожиданием SSH: cloud-образ грузится сам, установщика нет"
  default     = "15s"
}

variable "ssh_username" {
  type        = string
  description = "Пользователь образа (создаётся cloud-init, состоит в группе sudo)"
  default     = "user"
}

variable "ssh_password" {
  type        = string
  description = "Placeholder-пароль пользователей внутри образа"
  default     = "packer"
}

variable "ssh_timeout" {
  type        = string
  description = "Сколько ждать SSH"
  default     = "30m"
}

variable "http_port" {
  type        = number
  description = "Порт HTTP-сервера сборщика с офлайн-артефактами (гость видит его как 10.0.2.2:<port>)"
  default     = 8321
}

# Каталог seed-а cloud-init (user-data/meta-data) относительно images/cloud.
# build.sh подменяет его на `.staging/cloud-init`, где user-data уже отрендерен
# с личными SSH-ключами; дефолт оставлен, чтобы работал ручной `packer build`
# без build.sh (тогда образ собирается с placeholder-паролем и без ключей).
variable "cloud_init_dir" {
  type        = string
  description = "Каталог с user-data/meta-data для CD cloud-init (относительно images/cloud)"
  default     = "http-cloud-init"
}

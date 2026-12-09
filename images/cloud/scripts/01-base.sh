#!/bin/bash
# 01-base.sh — базовый слой образа ноды.
#
# Что делает (соответствует разделу 1–2 docs/bootstrap-nodes.md и добавляет
# то, что нужно именно образу):
#   * пакеты, без которых не работает kubelet/диагностика (conntrack, socat,
#     iptables) и не работает firstboot (xfsprogs, cloud-guest-utils, lvm2);
#   * синхронизация времени через systemd-timesyncd (в закрытом контуре —
#     MikroTik 192.168.88.1, сервер уже настроен в mikrotik/*.rsc);
#   * swap выключен навсегда;
#   * модули overlay/br_netfilter и sysctl для kubeadm;
#   * grub-install --removable: образ должен грузиться на железе, где в NVRAM
#     нет записи Debian (NUC создаст свою запись при первом старте);
#   * заготовка systemd-networkd вместо ifupdown: имя интерфейса в QEMU (ens3)
#     и на NUC (enp0s31f6/wlp0s20f3) различаются, поэтому конфиг сети матчится
#     по шаблону имени, а не по конкретному интерфейсу. Активация — в
#     99-cleanup.sh (иначе provisioning потеряет SSH).
#
# Скрипт идемпотентен: повторный запуск ничего не ломает.

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo "==> [01] /etc/hosts и настройки apt для нестабильного DNS"
# apt — единственный шаг сборки, которому нужен DNS внутри гостя, а DNS
# QEMU user-mode сети (slirp, 10.0.2.3) под нагрузкой отвечает таймаутом.
# Поэтому имена репозиториев резолвит сборщик (packer/build.sh) и раздаёт по
# HTTP; 99-cleanup.sh эти строки удаляет — в образе они не остаются.
NUC_HTTP="${NUC_HTTP:-http://10.0.2.2:8321}"
HOSTS_MARK="# packer-offline-hosts"
if curl -fsS "${NUC_HTTP}/hosts.extra" -o /tmp/hosts.extra; then
  {
    printf '\n%s\n' "${HOSTS_MARK}"
    cat /tmp/hosts.extra
    printf '%s\n' "${HOSTS_MARK}-end"
  } >> /etc/hosts
  echo "добавлено в /etc/hosts:"; sed 's/^/  /' /tmp/hosts.extra
fi

cat > /etc/apt/apt.conf.d/99-packer-retries <<'EOF'
# Сборка идёт через slirp (QEMU user-mode): сеть нестабильна под нагрузкой.
# Меньше параллельных соединений и больше повторов — иначе apt падает на
# «Temporary failure resolving» / «Connection timed out».
Acquire::Retries "10";
Acquire::http::Pipeline-Depth "0";
Acquire::Queue-Mode "access";
Acquire::http::Timeout "60";
Acquire::https::Timeout "60";
EOF

echo "==> [01] Базовые пакеты"
apt-get update
apt-get install --no-install-recommends -y \
  apt-transport-https ca-certificates curl gpg \
  conntrack socat iptables \
  systemd-timesyncd xfsprogs cloud-guest-utils lvm2 \
  jq less vim-tiny

echo "==> [01] Синхронизация времени"
cat > /etc/systemd/timesyncd.conf <<'EOF'
# В закрытом контуре внешний NTP недоступен: источник времени — MikroTik
# (192.168.88.1). Fallback оставлен пустым осознанно, чтобы timesyncd не ждал
# интернет-серверы и не писал шум в лог.
[Time]
NTP=192.168.88.1
FallbackNTP=
EOF
systemctl enable --now systemd-timesyncd
timedatectl set-ntp true || true

echo "==> [01] swap: выключаем сейчас и в /etc/fstab"
swapoff -a || true
cp -n /etc/fstab /etc/fstab.bak
sed -i -E 's|^([^#].*[[:space:]]swap[[:space:]].*)$|# \1|' /etc/fstab

echo "==> [01] Модули ядра и sysctl для kubeadm"
cat > /etc/modules-load.d/k8s.conf <<'EOF'
overlay
br_netfilter
EOF
modprobe overlay
modprobe br_netfilter

cat > /etc/sysctl.d/k8s.conf <<'EOF'
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF
sysctl --system >/dev/null

echo "==> [01] Загрузчик: BIOS (cloud-образ), MBR уже настроен"
# Cloud-образ Debian — GPT без ESP, GRUB стоит в MBR (BIOS). Ничего ставить не
# нужно; при переносе на ноду нужен Legacy/CSM-режим (см. README).
if mountpoint -q /boot/efi; then
  echo "ПРЕДУПРЕЖДЕНИЕ: /boot/efi смонтирован — образ неожиданно UEFI" >&2
fi
update-grub

echo "==> [01] Заготовка systemd-networkd (активируется в 99-cleanup.sh)"
mkdir -p /etc/systemd/network
cat > /etc/systemd/network/10-dhcp-uplink.network <<'EOF'
# DHCP для любого проводного/беспроводного интерфейса: имя NIC в QEMU и на
# NUC различаются, поэтому матчим по шаблону. Статический адрес (если нужен)
# добавляет /usr/local/sbin/nuc-setup в /etc/systemd/network/20-static.network
# — файлы с большим номером имеют приоритет.
[Match]
Name=en* eth* wl*
[Network]
DHCP=yes
EOF

echo "==> [01] Готово"

#!/bin/bash
# 01-base.sh — базовый слой образа ноды.
#
# Что делает (соответствует разделу 1–2 docs/bootstrap-nodes.md и добавляет
# то, что нужно именно образу):
#   * пакеты, без которых не работает kubelet/диагностика (conntrack, socat,
#     iptables) и не работает firstboot (xfsprogs, cloud-guest-utils, lvm2);
#   * синхронизация времени через chrony (в закрытом контуре — MikroTik
#     192.168.88.1, сервер задаётся в mikrotik/ntp.rsc);
#   * swap выключен навсегда;
#   * модули overlay/br_netfilter и sysctl для kubeadm;
#   * grub-install --removable: образ должен грузиться там, где в NVRAM нет
#     записи Debian (запись создаст прошивка/гипервизор при первом старте);
#   * заготовка systemd-networkd вместо ifupdown: имя интерфейса в QEMU/VM
#     (ens3) и на физической ноде (enp0s31f6/wlp0s20f3) различаются, поэтому
#     конфиг сети матчится по шаблону имени, а не по конкретному интерфейсу.
#     Активация — в 99-cleanup.sh (иначе provisioning потеряет SSH).
#
# Читает HTTP_BASE (передаётся из debian-k8s-node.pkr.hcl): базовый URL
# HTTP-раздачи офлайн-артефактов на сборщике (гость видит его как 10.0.2.2).
#
# Скрипт идемпотентен: повторный запуск ничего не ломает.

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo "==> [01] /etc/hosts и настройки apt для нестабильного DNS"
# apt — единственный шаг сборки, которому нужен DNS внутри гостя, а DNS
# QEMU user-mode сети (slirp, 10.0.2.3) под нагрузкой отвечает таймаутом.
# Поэтому имена репозиториев резолвит сборщик (images/cloud/build.sh) и раздаёт по
# HTTP; 99-cleanup.sh эти строки удаляет — в образе они не остаются.
HTTP_BASE="${HTTP_BASE:-http://10.0.2.2:8321}"
HOSTS_MARK="# packer-offline-hosts"
if curl -fsS "${HTTP_BASE}/hosts.extra" -o /tmp/hosts.extra; then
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

echo "==> [01] apt: /etc/apt/sources.list (зеркало mirror.yandex.ru)"
# Cloud-образ Debian 13 использует deb822 (/etc/apt/sources.list.d/debian.sources):
# удаляем его, иначе репозитории дублируются и apt ругается. Один sources.list
# нужен и после сборки — для `apt upgrade` системных пакетов на ноде (пакеты
# Kubernetes/containerd удерживаются apt-mark hold). Строки совпадают с
# late-command.sh в images/onprem.
cat > /etc/apt/sources.list <<'EOF'
# Debian 13 (trixie), зеркало mirror.yandex.ru; каждая строка — с contrib,
# non-free и non-free-firmware.
deb https://mirror.yandex.ru/debian trixie main contrib non-free non-free-firmware
deb https://mirror.yandex.ru/debian trixie-updates main contrib non-free non-free-firmware
deb https://mirror.yandex.ru/debian-security trixie-security main contrib non-free non-free-firmware
EOF
rm -f /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources 2>/dev/null || true

echo "==> [01] Базовые пакеты"
apt-get update
apt-get install --no-install-recommends -y \
  apt-transport-https ca-certificates curl gpg \
  conntrack socat iptables \
  chrony xfsprogs cloud-guest-utils lvm2 \
  jq less vim-tiny

echo "==> [01] Синхронизация времени (chrony)"
mkdir -p /var/lib/chrony
cat > /etc/chrony/chrony.conf <<'EOF'
# В закрытом контуре внешний NTP недоступен: источник времени — MikroTik
# (192.168.88.1, сервер включается в mikrotik/ntp.rsc). Интернет-пулы не
# задаются, чтобы chrony не ждал недоступные серверы.
server 192.168.88.1 iburst
driftfile /var/lib/chrony/chrony.drift
makestep 1.0 3
rtcsync
EOF
systemctl enable --now chrony
# Пакет chrony при установке стартует с дефолтным debian-pool и успевает
# синхронизироваться до того, как мы перезаписали конфиг. Перезапуск применяет
# /etc/chrony/chrony.conf (единственный источник — MikroTik): в закрытом контуре
# интернет-пулы недоступны.
systemctl restart chrony
systemctl disable --now systemd-timesyncd >/dev/null 2>&1 || true
dpkg -s systemd-timesyncd >/dev/null 2>&1 && apt-get purge -y systemd-timesyncd || true
chronyc sources -v || true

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
# DHCP для любого проводного/беспроводного интерфейса: имя NIC в QEMU/VM и на
# физической ноде различаются, поэтому матчим по шаблону. Статический адрес
# (если нужен) добавляет /usr/local/sbin/nuc-setup в /etc/systemd/network/20-static.network
# — файлы с большим номером имеют приоритет.
[Match]
Name=en* eth* wl*
[Network]
DHCP=yes
EOF

echo "==> [01] Готово"

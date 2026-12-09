#!/bin/bash
# 99-cleanup.sh — финальная зачистка образа (последний provisioner).
#
# Что важно именно для образа-шаблона:
#   * cloud-init отключается: на ноде нет datasource, и незачем тратить время
#     загрузки на его поиск (настройки сети/имени уже сделаны в образе);
#   * machine-id и SSH host keys должны быть уникальны на каждой ноде — иначе
#     клоны получают одинаковые идентификаторы и ключи;
#   * сеть переводится с ifupdown/NetworkManager cloud-образа на
#     systemd-networkd: имя интерфейса в QEMU (enp0s2) и на NUC
#     (enp0s31f6/wlp0s20f3) различаются, а .network-файл матчится по шаблону;
#   * /etc/resolv.conf — DNS закрытого контура (MikroTik 192.168.88.1);
#   * apt-кэш и индексы пакетов удаляются: место в образе конечно (диск 6 GiB).
#     Сам /etc/apt/sources.list остаётся — на ноде он нужен для apt upgrade.

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo "==> [99] Убираем следы сборки (staging-файлы и строки /etc/hosts)"
sed -i '/^# packer-offline-hosts$/,/^# packer-offline-hosts-end$/d' /etc/hosts
rm -rf /tmp/offline /tmp/images.list /tmp/hosts.extra /tmp/kubeadm-images.list

echo "==> [99] Отключаем cloud-init (образ уже сконфигурирован)"
touch /etc/cloud/cloud-init.disabled
systemctl disable cloud-init.service cloud-init-local.service cloud-config.service cloud-final.service >/dev/null 2>&1 || true
rm -rf /var/lib/cloud/instances /var/lib/cloud/instance /var/lib/cloud/instance-data

echo "==> [99] Убираем авто-рост корня из initramfs"
# В cloud-образе есть cloud-initramfs-growroot: на КАЖДОЙ загрузке он растягивает
# последнюю партицию (корень) на весь диск. Тогда на ноде не остаётся места под
# партицию с VG nuc-vg, и TopoLVM не сможет работать. Ростом корня управляет
# nuc-firstboot (ROOT_GROW_PERCENT), поэтому пакет удаляем.
if dpkg -s cloud-initramfs-growroot >/dev/null 2>&1; then
  apt-get purge -y cloud-initramfs-growroot
  update-initramfs -u -k all
fi

echo "==> [99] apt: кэш и списки"
# sources.list оставляем: на ноде он нужен для `apt upgrade` системных пакетов
# (пакеты Kubernetes/containerd удерживаются apt-mark hold). Кэш и индексы
# удаляем — образ компактнее, индексы всё равно пересоздаются `apt update`.
apt-get -y clean
rm -rf /var/lib/apt/lists/*
rm -rf /var/cache/apt/archives/*.deb

echo "==> [99] Сеть: systemd-networkd вместо ifupdown/NetworkManager"
# ВАЖНО: только disable, без --now. Остановка networking прямо сейчас сняла бы
# адрес с интерфейса и оборвала SSH-сессию provisioning-а. systemd-networkd
# поднимет сеть при следующей загрузке (конфиг уже в /etc/systemd/network).
systemctl disable networking NetworkManager >/dev/null 2>&1 || true
: > /etc/network/interfaces
rm -f /etc/network/interfaces.d/* 2>/dev/null || true
systemctl enable systemd-networkd >/dev/null
# Никакого systemd-resolved на ноде: в закрытом контуре DNS — MikroTik, а
# статический файл предсказуемее. В cloud-образе /etc/resolv.conf — симлинк на
# stub systemd-resolved, поэтому сначала удаляем его, иначе запись уйдёт в /run.
systemctl disable --now systemd-resolved >/dev/null 2>&1 || true
rm -f /etc/resolv.conf
printf '# Резолвер закрытого контура: MikroTik (docs/plan.md)\nnameserver 192.168.88.1\n' > /etc/resolv.conf

echo "==> [99] Уникальность клонов: machine-id и SSH host keys"
truncate -s 0 /etc/machine-id
rm -f /var/lib/dbus/machine-id
rm -f /etc/ssh/ssh_host_*
echo "machine-id и host keys будут созданы при первом старте (nuc-firstboot)"

echo "==> [99] История, логи, временные файлы"
rm -f /root/.bash_history /home/user/.bash_history
rm -rf /root/.cache /home/user/.cache
find /var/log -type f -name '*.log' -exec truncate -s 0 {} \; 2>/dev/null || true
rm -rf /var/log/journal/* 2>/dev/null || true
rm -rf /tmp/* /var/tmp/* 2>/dev/null || true

echo "==> [99] Итоговое состояние образа"
echo "--- hold ---"
apt-mark showhold
echo "--- версии ---"
containerd --version
kubeadm version -o short
kubelet --version
helm version --short || true
echo "--- образы ---"
crictl images | awk '{print $1":"$2}' | tail -n +2
echo "--- swap ---"
swapon --show || true
echo "--- модули/sysctl ---"
sysctl -n net.ipv4.ip_forward net.bridge.bridge-nf-call-iptables
stat -fc %T /sys/fs/cgroup
echo "--- unit-ы ---"
systemctl is-enabled nuc-firstboot.service containerd.service kubelet.service systemd-networkd.service || true
echo "--- диск ---"
df -h /
echo "==> [99] Готово"

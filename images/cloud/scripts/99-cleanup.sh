#!/bin/bash
# 99-cleanup.sh — финальная зачистка образа (последний provisioner).
#
# Что важно именно для образа-шаблона:
#   * cloud-init ОСТАЁТСЯ включённым: образ доставляется в облако, где ключ и
#     метаданные приходят от datasource (ConfigDrive в OpenStack, NoCloud в
#     локальной VM). Состояние сборки из cloud-init вычищается (cloud-init
#     clean): иначе инстанс с новым instance-id может посчитать себя уже
#     инициализированным и не забрать SSH-ключ из облака. Политика для инстанса
#     создаётся ниже — /etc/cloud/cloud.cfg.d/99-homelab.cfg;
#   * machine-id и SSH host keys должны быть уникальны на каждом инстансе —
#     иначе клоны получают одинаковые идентификаторы и ключи;
#   * сеть переводится с ifupdown/NetworkManager cloud-образа на
#     systemd-networkd: имя интерфейса в QEMU/VM (enp0s2) и на физической ноде
#     (enp0s31f6/wlp0s20f3) различаются, а .network-файл матчится по шаблону;
#   * /etc/resolv.conf — через systemd-resolved: DNS приходит из DHCP облака,
#     статический MikroTik-резолвер в облаке недоступен;
#   * apt-кэш и индексы пакетов удаляются: место в образе конечно (диск 6 GiB).
#     Сам /etc/apt/sources.list остаётся — на инстансе он нужен для apt upgrade.

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo "==> [99] Убираем следы сборки (staging-файлы и строки /etc/hosts)"
sed -i '/^# packer-offline-hosts$/,/^# packer-offline-hosts-end$/d' /etc/hosts
rm -rf /tmp/offline /tmp/images.list /tmp/hosts.extra /tmp/kubeadm-images.list

echo "==> [99] cloud-init: включён, состояние сборки вычищено"
# Образ живёт в облаке (ConfigDrive) и в локальных VM (NoCloud): ключ и
# метаданные приходят от datasource, поэтому cloud-init НЕ отключаем.
# clean снимает следы seed'а сборки (instance-id, состояние datasource): без
# этого инстанс может решить, что уже инициализирован, и не забрать keypair.
rm -f /etc/cloud/cloud-init.disabled
# Юниты cloud-init по умолчанию включены пакетом, но образ должен быть
# идемпотентен: включаем явно и по одному. Список юнитов зависит от версии
# cloud-init (в 25.1 `cloud-init.service` стал `cloud-init-main.service`, плюс
# появился `cloud-init-network.service`), поэтому отсутствие юнита — это
# предупреждение, а не падение сборки: состояние всё равно печатается в итоговом
# отчёте.
for unit in cloud-init-local.service cloud-init-main.service cloud-init-network.service \
            cloud-config.service cloud-final.service cloud-init.target; do
  systemctl is-enabled "${unit}" >/dev/null 2>&1 && continue
  if ! systemctl enable "${unit}" >/dev/null 2>&1; then
    echo "ПРЕДУПРЕЖДЕНИЕ: не удалось enable ${unit} (static unit или другой имя в этой версии cloud-init)" >&2
  fi
done
cloud-init clean --logs || echo "ПРЕДУПРЕЖДЕНИЕ: cloud-init clean не удался — проверьте /var/lib/cloud" >&2

echo "==> [99] cloud-init: политика для инстанса (/etc/cloud/cloud.cfg.d/99-homelab.cfg)"
mkdir -p /etc/cloud/cloud.cfg.d
cat > /etc/cloud/cloud.cfg.d/99-homelab.cfg <<'EOF'
# Политика cloud-init в инстансе (образ ноды Kubernetes, images/cloud).
#
# Почему так:
#   * datasource_list: ключ/метаданные приходят из ConfigDrive (OpenStack) или
#     NoCloud (локальная VM). None — чтобы загрузка без метаданных (стенд QEMU,
#     тест образа) не висела на таймаутах поиска datasource;
#   * growpart/resize_rootfs выключены: если корень растянуть на весь диск
#     флейвора, не останется места под партицию с VG nuc-vg, а без неё нет
#     thin-pool TopoLVM. Место на диске делит nuc-firstboot
#     (scripts/06-firstboot.sh, ROOT_GROW_PERCENT). При сборке рост корня
#     работает как раньше: growpart включён в user-data из seed, а user-data
#     приоритетнее этого файла;
#   * network.config: disabled — сетью владеет systemd-networkd
#     (/etc/systemd/network/10-dhcp-uplink.network). Второй владелец сетевого
#     конфига конфликтовал бы с 20-static.network от nuc-setup;
#   * system_info.default_user: keypair из OpenStack выдаётся пользователю
#     дистрибутива по умолчанию (в Debian — debian), а sudo-пользователь образа
#     зовётся user. NOPASSWD — как в штатных cloud-образах; уберите строку sudo,
#     если нужен пароль на sudo;
#   * ssh_pwauth: пароль остаётся резервным входом (смените его на инстансе:
#     passwd и sudo passwd root).
datasource_list: [ConfigDrive, NoCloud, None]
growpart:
  # В кавычках: без них YAML 1.1 читает `off` как boolean False и cloud-init
  # ругается «Growpart's 'mode' key with value 'False' is deprecated».
  mode: "off"
resize_rootfs: false
network:
  config: disabled
ssh_pwauth: true
system_info:
  default_user:
    name: user
    gecos: Kubernetes
    groups: [sudo, adm]
    shell: /bin/bash
    lock_passwd: false
    sudo: ["ALL=(ALL) NOPASSWD:ALL"]
EOF

echo "==> [99] Убираем авто-рост корня из initramfs"
# В cloud-образе есть cloud-initramfs-growroot: на КАЖДОЙ загрузке он растягивает
# последнюю партицию (корень) на весь диск. Тогда не остаётся места под партицию
# с VG nuc-vg, и TopoLVM не сможет работать. Ростом корня управляет
# nuc-firstboot (ROOT_GROW_PERCENT), поэтому пакет удаляем. Модуль growpart
# самого cloud-init выключен в 99-homelab.cfg — иначе он сделал бы то же самое
# при загрузке инстанса.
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

echo "==> [99] DNS: systemd-resolved (адреса серверов — из DHCP облака)"
# Раньше здесь был статический nameserver MikroTik (закрытый контур). Для образа,
# который доставляется в облако/VM, это неверно: DNS приходит из DHCP-лиза
# (в OpenStack — DNS подсети), а 192.168.88.1 в облаке недоступен, и apt upgrade
# на инстансе падал бы на резолве. systemd-networkd сам /etc/resolv.conf не
# пишет — это делает systemd-resolved, поэтому включаем его.
systemctl enable systemd-resolved >/dev/null
rm -f /etc/resolv.conf
ln -s /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf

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
systemctl is-enabled nuc-firstboot.service containerd.service kubelet.service \
  systemd-networkd.service systemd-resolved.service cloud-init-local.service \
  cloud-init-main.service || true
echo "--- cloud-init (в образе ещё не запускался) ---"
cloud-init status --long || true
echo "--- диск ---"
df -h /
echo "==> [99] Готово"

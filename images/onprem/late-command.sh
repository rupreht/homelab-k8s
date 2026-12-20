#!/bin/bash
# late-command.sh — выполняется в chroot установленной системы (in-target) на
# последнем шаге d-i. Ставит containerd/Kubernetes из локальных .deb, кладёт
# helm, чарты, CRD Gateway API, манифесты PriorityClass, values Cilium/TopoLVM
# в /opt/offline, настраивает оболочку пользователя и первый старт ноды
# (nuc-firstboot + nuc-import-images + nuc-kube-vip + nuc-priority-classes +
#  nuc-bootstrap → kubeadm init на nuc1 + nuc-stack → Cilium/TopoLVM).
#
# Почему так: DVD-1 даёт базовую систему и стандартные пакеты БЕЗ сети, но не
# содержит containerd/Kubernetes. Сторонние .deb, образы из
# images/common/images.list, helm и чарты встроены в ISO (/offline);
# preseed/late_command скопировал их в /var/lib/nuc-offline до вызова этого
# скрипта.
#
# Токены @...@ подставляет build.sh (значения — переменные окружения, см. README).

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

OFFLINE="/var/lib/nuc-offline"
REGISTRY_HOST="@REGISTRY_HOST@"
log() { echo "[nuc-late] $*"; }

log "старт: $(date -u +%FT%TZ)"

# --- 0. Проверка offline-артефактов ---------------------------------------
# Если extras не встроены (носитель собран с NO_EXTRAS=1), установка базы всё
# равно должна завершиться: предупреждаем и пропускаем шаги с k8s (ноду можно
# доготовить позже).
if [ -d "${OFFLINE}/debs" ] && [ -n "$(ls -A "${OFFLINE}/debs" 2>/dev/null)" ]; then
  OFFLINE_READY=1
else
  OFFLINE_READY=0
  log "ПРЕДУПРЕЖДЕНИЕ: нет ${OFFLINE}/debs — containerd/Kubernetes НЕ установлены."
  log "ПРЕДУПРЕЖДЕНИЕ: пересоберите носитель без NO_EXTRAS=1 (extras встраиваются в ISO)."
fi

# --- 1. swap: НЕ используем (k8s) — выключаем и вычищаем ------------------
# В preseed-рецепте swap-раздела/LV нет, но подстрахуемся: выключаем всё,
# удаляем активные swap-строки из fstab, убираем swap-файлы и маскируем
# swap.target (даже если что-то останется, при загрузке swap не активируется).
swapoff -a 2>/dev/null || true
if [ -f /etc/fstab ]; then
  cp -n /etc/fstab /etc/fstab.bak 2>/dev/null || true
  sed -i -E '/^[^#].*[[:space:]]swap[[:space:]]/d' /etc/fstab || true
fi
rm -f /swapfile /swap.img 2>/dev/null || true
systemctl mask swap.target >/dev/null 2>&1 || true
log "swap выключен (swapoff + fstab + mask swap.target)"

# --- 2. Модули ядра и sysctl (применятся при первой загрузке) -------------
cat > /etc/modules-load.d/k8s.conf <<'EOF'
overlay
br_netfilter
EOF
cat > /etc/sysctl.d/k8s.conf <<'EOF'
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF

# --- 3. Время (chrony), сеть (systemd-networkd), DNS закрытого контура -----
# chrony вместо systemd-timesyncd: оба пакета объявляют `time-daemon` и не
# ставятся вместе. Источник времени в контуре — MikroTik (192.168.88.1);
# FallbackNTP-пулы интернета не задаются, чтобы не ждать недоступные серверы.
cat > /etc/chrony/chrony.conf <<'EOF'
# Клиент NTP закрытого контура: MikroTik (mikrotik/ntp.rsc).
server @NTP_SERVER@ iburst
driftfile /var/lib/chrony/chrony.drift
makestep 1.0 3
rtcsync
EOF
systemctl enable chrony >/dev/null 2>&1 || true

mkdir -p /etc/systemd/network
cat > /etc/systemd/network/10-dhcp-uplink.network <<'EOF'
# DHCP для любого проводного/беспроводного интерфейса: имя NIC в QEMU и на
# NUC различаются, поэтому матчим по шаблону. Статический адрес при
# необходимости добавляет nuc-setup в 20-static.network.
[Match]
Name=en* eth* wl*
[Network]
DHCP=yes
EOF
systemctl enable systemd-networkd >/dev/null 2>&1 || true
systemctl disable networking NetworkManager >/dev/null 2>&1 || true
: > /etc/network/interfaces
rm -f /etc/network/interfaces.d/* 2>/dev/null || true
systemctl disable systemd-resolved >/dev/null 2>&1 || true
rm -f /etc/resolv.conf
printf '# Резолвер закрытого контура: MikroTik (docs/plan.md)\nnameserver 192.168.88.1\n' > /etc/resolv.conf

# --- 3b. Wi-Fi: интерактивный мастер (консоль устройства) ------------------
# Пакеты wpasupplicant/iw/wireless-regdb ставятся pkgsel из preseed.cfg (DVD).
# Мастер нужен и без offline-extras, поэтому вне блока OFFLINE_READY.
if [ -f /tmp/nuc-scripts/wifi-setup.sh ]; then
  install -m 0755 /tmp/nuc-scripts/wifi-setup.sh /usr/local/sbin/nuc-wifi
  cat > /etc/profile.d/zz-nuc-wifi.sh <<'EOF'
# На КОНСОЛИ ноды (не по SSH), если сети нет и Wi-Fi ещё не настроен —
# запускаем интерактивный мастер. Ctrl-C пропускает; позже: sudo nuc-wifi.
case $- in *i*) ;; *) return 0 ;; esac
[ -n "${SSH_CONNECTION:-}" ] && return 0
[ -f /var/lib/nuc-wifi.done ] && return 0
ip route show default 2>/dev/null | grep -q . && return 0
[ -x /usr/local/sbin/nuc-wifi ] || return 0
echo
echo ">>> Wi-Fi не настроен. Запускаю мастер (Ctrl-C — пропустить; позже: sudo nuc-wifi)"
/usr/local/sbin/nuc-wifi || true
EOF
  chmod 0644 /etc/profile.d/zz-nuc-wifi.sh
  log "установлен nuc-wifi + хук для консоли (sudo nuc-wifi)"
fi

# --- 3d. Приватная сеть кластера (10.10.200.0/24 на eno1) ------------------
# Скрипт ставит /usr/local/sbin/nuc-private-net (идемпотентно): статический
# адрес из 10.10.200.0/24 на eno1 без DHCP/шлюза/DNS, IPv4Forwarding=yes,
# /etc/hosts и --node-ip в /etc/default/kubelet. Автоматически не запускается:
# адрес зависит от hostname (nuc1/nuc2/nuc3), поэтому после nuc-setup:
#   sudo nuc-private-net   (см. k8s/private-network/README.md)
if [ -f /tmp/nuc-scripts/private-net-setup.sh ]; then
  bash /tmp/nuc-scripts/private-net-setup.sh
  log "установлен nuc-private-net (sudo nuc-private-net после nuc-setup)"
fi

# --- 3c. Оболочка пользователя: алиасы и umask -----------------------------
# Настройки для удобной работы на ноде: алиасы ls и umask 022.
# Пишем в /home/user (owner user) и /root; повторный запуск не дублирует строки.
ensure_shell_defaults() {
  local dir="$1" owner="$2" group="$3" bashrc profile
  [ -d "${dir}" ] || return 0
  bashrc="${dir}/.bashrc"
  profile="${dir}/.profile"
  if [ ! -f "${bashrc}" ]; then
    install -o "${owner}" -g "${group}" -m 0644 /dev/null "${bashrc}"
  fi
  if [ ! -f "${profile}" ]; then
    install -o "${owner}" -g "${group}" -m 0644 /dev/null "${profile}"
  fi
  if ! grep -q '^alias ll=' "${bashrc}"; then
    cat >> "${bashrc}" <<'EOF'

# some more ls aliases
alias ll='ls -l'
alias la='ls -A'
alias l='ls -CF'
EOF
  fi
  if ! grep -qE '^[[:space:]]*umask[[:space:]]+022([[:space:]]|$)' "${profile}"; then
    cat >> "${profile}" <<'EOF'

# Разрешения по умолчанию: каталоги 755, файлы 644
umask 022
EOF
  fi
  chown "${owner}:${group}" "${bashrc}" "${profile}"
}
ensure_shell_defaults /home/user user user
ensure_shell_defaults /root root root
log "оболочка: алиасы ll/la/l и umask 022 добавлены в /home/user и /root"

# --- 4. containerd + Kubernetes из локальных .deb -------------------------
if [ "${OFFLINE_READY}" = "1" ]; then
  log "dpkg -i локальные .deb"
  # Все пакеты ставим одной командой: dpkg разрешает зависимости между ними
  # (kubeadm -> kubelet/kubectl/kubernetes-cni). Зависимости от базовых
  # библиотек обеспечены задачами standard и pkgsel/include из preseed.cfg.
  if ! dpkg -i "${OFFLINE}/debs/"*.deb; then
    log "ОШИБКА: dpkg не смог установить пакеты (не хватает зависимостей?)."
    log "Содержимое ${OFFLINE}/debs: $(ls "${OFFLINE}/debs")"
    exit 1
  fi
  apt-mark hold containerd.io kubelet kubeadm kubectl cri-tools kubernetes-cni >/dev/null 2>&1 || true

  log "containerd: SystemdCgroup=true + certs.d для ${REGISTRY_HOST}"
  mkdir -p /etc/containerd
  containerd config default > /etc/containerd/config.toml
  sed -i -E 's|^([[:space:]]*)SystemdCgroup[[:space:]]*=[[:space:]]*false[[:space:]]*$|\1SystemdCgroup = true|' /etc/containerd/config.toml
  grep -q 'SystemdCgroup = true' /etc/containerd/config.toml || {
    log "ОШИБКА: SystemdCgroup не включён в /etc/containerd/config.toml"; exit 1; }
  sed -i -E "s|^([[:space:]]*)config_path[[:space:]]*=[[:space:]]*''[[:space:]]*\$|\1config_path = \"/etc/containerd/certs.d\"|" /etc/containerd/config.toml

  install -d -m 0755 "/etc/containerd/certs.d/${REGISTRY_HOST}"
  cat > "/etc/containerd/certs.d/${REGISTRY_HOST}/hosts.toml" <<EOF
# Private registry закрытого контура (Service LoadBalancer, LB-IP .200–240).
# TLS не используется: сеть — доверенный LAN.
server = "http://${REGISTRY_HOST}"

[host."http://${REGISTRY_HOST}"]
  capabilities = ["pull", "resolve", "push"]
EOF

  cat > /etc/crictl.yaml <<'EOF'
runtime-endpoint: unix:///run/containerd/containerd.sock
image-endpoint: unix:///run/containerd/containerd.sock
timeout: 10
debug: false
EOF
  systemctl enable containerd >/dev/null 2>&1 || true
  systemctl enable kubelet >/dev/null 2>&1 || true
fi

# --- 5. helm и чарты в /opt/offline --------------------------------------
if [ "${OFFLINE_READY}" = "1" ]; then
  if [ -f "${OFFLINE}/helm/helm-v3.22.1-linux-amd64.tar.gz" ]; then
    tmp="$(mktemp -d)"
    tar -xzf "${OFFLINE}/helm/helm-v3.22.1-linux-amd64.tar.gz" -C "${tmp}"
    install -m 0755 "${tmp}/linux-amd64/helm" /usr/local/bin/helm
    rm -rf "${tmp}"
  fi
  install -d -m 0755 /opt/offline/charts
  cp -f "${OFFLINE}/charts/"*.tgz /opt/offline/charts/ 2>/dev/null || true

  # CRD Gateway API (Cilium Gateway API v1.6.3). Один файл standard-install.yaml
  # из релиза Gateway API; применяется на ноде после kubeadm init без сети:
  #   kubectl apply --server-side -f /opt/offline/gateway-api/standard-install.yaml
  # Сами контроллеры — в cilium-operator/cilium-envoy (образы уже в containerd),
  # поэтому отдельных образов для Gateway API не нужно.
  install -d -m 0755 /opt/offline/gateway-api
  cp -f "${OFFLINE}/gateway-api/"*.yaml /opt/offline/gateway-api/ 2>/dev/null || true

  # Шаблон kube-vip (static pod VIP API-сервера). Интерфейс VIP у нод разный,
  # а до настройки Wi-Fi default route отсутствует, поэтому подстановку делает
  # nuc-kube-vip уже на ноде (раздел 6b).
  install -d -m 0755 /opt/offline/kube-vip
  cp -f "${OFFLINE}/kube-vip/"*.yaml /opt/offline/kube-vip/ 2>/dev/null || true

  # Манифесты PriorityClass + защита high-priority (k8s/priority-classes).
  # Применяются на ноде автоматически после kubeadm init (nuc-priority-classes,
  # раздел 6c): до инициализации кластера cluster-scoped объекты создать некуда.
  install -d -m 0755 /opt/offline/priority-classes
  cp -f "${OFFLINE}/priority-classes/"*.yaml /opt/offline/priority-classes/ 2>/dev/null || true

  # Helm values и LB IPAM/BGP/L2-манифесты Cilium (k8s/cilium). Ставит nuc-stack
  # после kubeadm init: CRD Gateway API -> Cilium -> LB IPAM/BGP -> L2-анонсы.
  install -d -m 0755 /opt/offline/cilium
  cp -f "${OFFLINE}/cilium/"* /opt/offline/cilium/ 2>/dev/null || true

  # Helm values TopoLVM (k8s/storage/topolvm). Ставит nuc-stack после Cilium.
  install -d -m 0755 /opt/offline/topolvm
  cp -f "${OFFLINE}/topolvm/"* /opt/offline/topolvm/ 2>/dev/null || true

  # --- 6. Первый старт: thin-pool в VG nuc-vg + импорт образов -----------
  # Установщик уже создал VG nuc-vg на всём диске и три LV фиксированного
  # размера (/ , /var/lib/containerd , /var/log); остаток VG — свободные
  # экстенты. firstboot-storage.sh создаёт из них thin-pool TopoLVM (с резервом
  # ~3% VFree). nuc-setup.sh — общий скрипт обеих сборок (images/common).
  bash /tmp/nuc-scripts/nuc-setup.sh

  install -m 0755 /tmp/nuc-scripts/firstboot-storage.sh /usr/local/sbin/nuc-firstboot
  cat > /etc/systemd/system/nuc-firstboot.service <<'EOF'
# Одноразовый первый старт: thin-pool TopoLVM (VG nuc-vg), SSH host keys.
# Флаг /var/lib/nuc-firstboot.done делает unit неактивным на следующих загрузках.
[Unit]
Description=NUC first boot: create TopoLVM thin pool, ssh host keys
After=local-fs.target
Before=ssh.service containerd.service kubelet.service
ConditionPathExists=!/var/lib/nuc-firstboot.done

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nuc-firstboot
RemainAfterExit=yes
StandardOutput=journal+console
StandardError=journal+console
TimeoutStartSec=10min

[Install]
WantedBy=multi-user.target
EOF
  # enable без PID1 в chroot: создаём симлинк вручную.
  mkdir -p /etc/systemd/system/multi-user.target.wants
  ln -sf /etc/systemd/system/nuc-firstboot.service \
         /etc/systemd/system/multi-user.target.wants/nuc-firstboot.service

  # Автоактивация VG nuc-vg при загрузке. В lvm2 2.03.31-2 (Debian 13) нет
  # lvm2-activation-generator, поэтому thin-pool TopoLVM и его LV не
  # активируются автоматически: fstab-юнимы поднимают только root/logs/containerd,
  # а kubelet получает "open /dev/nuc-vg/<uuid>: no such file or directory".
  cat > /etc/systemd/system/topolvm-vg-activate.service <<'EOF'
[Unit]
Description=Activate nuc-vg (TopoLVM thin pool) at boot
DefaultDependencies=no
After=dm-event.socket lvm2-monitor.service
Before=kubelet.service local-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/sbin/vgchange -ay nuc-vg

[Install]
WantedBy=multi-user.target
EOF
  ln -sf /etc/systemd/system/topolvm-vg-activate.service \
         /etc/systemd/system/multi-user.target.wants/topolvm-vg-activate.service

  install -m 0755 /tmp/nuc-scripts/firstboot-import.sh /usr/local/sbin/nuc-import-images
  cat > /etc/systemd/system/nuc-import-images.service <<'EOF'
# Импорт образов из images/common/images.list в containerd при первом старте ноды.
# При установке containerd не запущен, поэтому импорт отложен на загрузку.
# Флаг /var/lib/nuc-offline/.imported делает unit неактивным после успеха.
[Unit]
Description=Import offline images (images/common/images.list) into containerd
After=containerd.service
Wants=containerd.service
Before=kubelet.service
ConditionPathExists=!/var/lib/nuc-offline/.imported

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nuc-import-images
RemainAfterExit=yes
StandardOutput=journal+console
StandardError=journal+console
TimeoutStartSec=30min

[Install]
WantedBy=multi-user.target
EOF
  # enable без PID1: создаём симлинк вручную (в chroot systemctl enable ненадёжен).
  mkdir -p /etc/systemd/system/multi-user.target.wants
  ln -sf /etc/systemd/system/nuc-import-images.service \
         /etc/systemd/system/multi-user.target.wants/nuc-import-images.service

  # --- 6b. kube-vip: static pod VIP API-сервера (автодеплой) --------------
  # Шаблон манифеста — /opt/offline/kube-vip/kube-vip.yaml. Имя интерфейса у
  # нод разное (wlp0s20f3/wlo1/eno1), а до настройки Wi-Fi default route ещё
  # нет, поэтому юнит определяет интерфейс на ноде и кладёт манифест в
  # /etc/kubernetes/manifests ДО kubeadm init. Пока сети нет, юнит повторяет
  # попытку (Restart=on-failure, вывод — только в journal, без консоли).
  # После успеха ConditionPathExists отключает юнит; смена uplink:
  #   sudo nuc-kube-vip   (перезапишет манифест, kubelet перезапустит под)
  install -m 0755 /tmp/nuc-scripts/kube-vip-setup.sh /usr/local/sbin/nuc-kube-vip
  cat > /etc/systemd/system/nuc-kube-vip.service <<'EOF'
# kube-vip static pod: vip_interface из default route -> /etc/kubernetes/manifests.
# Повторяет попытки каждые 30 с, пока сеть не настроена (Wi-Fi — вручную).
[Unit]
Description=NUC: deploy kube-vip static pod (vip_interface from default route)
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0
ConditionPathExists=/opt/offline/kube-vip/kube-vip.yaml
ConditionPathExists=!/etc/kubernetes/manifests/kube-vip.yaml

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nuc-kube-vip
Restart=on-failure
RestartSec=30
StandardOutput=journal
StandardError=journal
TimeoutStartSec=2min

[Install]
WantedBy=multi-user.target
EOF
  mkdir -p /etc/systemd/system/multi-user.target.wants
  ln -sf /etc/systemd/system/nuc-kube-vip.service \
         /etc/systemd/system/multi-user.target.wants/nuc-kube-vip.service

  # --- 6c. PriorityClass + защита high-priority (автодеплой после init) ----
  # Кластер в preseed-варианте поднимается вручную (kubeadm init/join), поэтому
  # юнит ждёт admin.conf и рабочий API, повторяя попытку каждые 30 с (как
  # nuc-kube-vip). После успеха флаг /var/lib/nuc-priority.done отключает юнит.
  install -m 0755 /tmp/nuc-scripts/priority-classes-setup.sh /usr/local/sbin/nuc-priority-classes
  cat > /etc/systemd/system/nuc-priority-classes.service <<'EOF'
# PriorityClass + ResourceQuota/ValidatingAdmissionPolicy для high-priority.
# Применяется один раз, когда появится admin.conf (после kubeadm init/join).
[Unit]
Description=NUC: apply PriorityClass + high-priority guard (after kubeadm init)
After=network-online.target kubelet.service
Wants=network-online.target
StartLimitIntervalSec=0
ConditionPathExists=/opt/offline/priority-classes/priorityclass.yaml
ConditionPathExists=!/var/lib/nuc-priority.done

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nuc-priority-classes
Restart=on-failure
RestartSec=30
StandardOutput=journal
StandardError=journal
TimeoutStartSec=5min

[Install]
WantedBy=multi-user.target
EOF
  mkdir -p /etc/systemd/system/multi-user.target.wants
  ln -sf /etc/systemd/system/nuc-priority-classes.service \
         /etc/systemd/system/multi-user.target.wants/nuc-priority-classes.service

  # --- 6d. Автоматический kubeadm init первой control-plane (nuc1) ---------
  # Скрипт ждёт default route и адрес из DHCP-резерваций, сам ставит hostname
  # через nuc-setup и выполняет kubeadm init только на nuc1 (.11). Остальные
  # ноды join-ятся вручную командой из /var/lib/nuc-bootstrap/control-plane-join.sh.
  # exit 2 = ждать (сеть/IP/образы), exit 1 = фатальная ошибка без повторов.
  install -m 0755 /tmp/nuc-scripts/node-bootstrap.sh /usr/local/sbin/nuc-bootstrap
  cat > /etc/systemd/system/nuc-bootstrap.service <<'EOF'
# Автоматический kubeadm init на первой control-plane ноде.
# Повторяет попытки, пока нет default route/IP/образов; после init ставит флаг.
[Unit]
Description=NUC: kubeadm init on first control-plane (nuc1)
After=local-fs.target network-online.target containerd.service
Wants=network-online.target containerd.service
StartLimitIntervalSec=0
ConditionPathExists=/usr/local/sbin/nuc-bootstrap
ConditionPathExists=!/var/lib/nuc-bootstrap.done

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nuc-bootstrap
Restart=on-failure
RestartSec=30
RestartPreventExitStatus=1
StandardOutput=journal+console
StandardError=journal+console
TimeoutStartSec=30min

[Install]
WantedBy=multi-user.target
EOF
  mkdir -p /etc/systemd/system/multi-user.target.wants
  ln -sf /etc/systemd/system/nuc-bootstrap.service \
         /etc/systemd/system/multi-user.target.wants/nuc-bootstrap.service

  # --- 6e. Автоматическая установка стека после init -----------------------
  # CRD Gateway API -> Cilium (локальный чарт) -> LB IPAM/BGP -> TopoLVM.
  # При числе нод <= 3 снимает taint control-plane со всех нод.
  install -m 0755 /tmp/nuc-scripts/stack-setup.sh /usr/local/sbin/nuc-stack
  cat > /etc/systemd/system/nuc-stack.service <<'EOF'
# Установка Gateway API + Cilium + TopoLVM после kubeadm init/join.
# Ждёт admin.conf/API; helm и kubectl apply идемпотентны.
[Unit]
Description=NUC: install Gateway API + Cilium + TopoLVM after kubeadm init
After=network-online.target kubelet.service
Wants=network-online.target
StartLimitIntervalSec=0
ConditionPathExists=/usr/local/bin/helm
ConditionPathExists=/opt/offline/charts/cilium-1.20.5.tgz
ConditionPathExists=/opt/offline/charts/topolvm-17.4.0.tgz
ConditionPathExists=!/var/lib/nuc-stack.done

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nuc-stack
Restart=on-failure
RestartSec=30
RestartPreventExitStatus=1
StandardOutput=journal
StandardError=journal
TimeoutStartSec=30min

[Install]
WantedBy=multi-user.target
EOF
  mkdir -p /etc/systemd/system/multi-user.target.wants
  ln -sf /etc/systemd/system/nuc-stack.service \
         /etc/systemd/system/multi-user.target.wants/nuc-stack.service

  # --- 7. Освобождаем место: debs/helm/charts/gateway-api/priority-classes ---
  # уже установлены в /opt/offline, в /var/lib/nuc-offline они больше не нужны.
  rm -rf "${OFFLINE}/debs" "${OFFLINE}/helm" "${OFFLINE}/charts" \
         "${OFFLINE}/gateway-api" "${OFFLINE}/kube-vip" \
         "${OFFLINE}/priority-classes" "${OFFLINE}/cilium" \
         "${OFFLINE}/topolvm"
fi

# --- 8. apt: sources.list с зеркалом (для будущих обновлений) --------------
# Репозитории нужны не при установке (она офлайн, пакеты — с DVD и из локальных
# .deb), а позже: `apt update && apt upgrade` обновляет системные пакеты и
# security-фиксы. Пакеты Kubernetes/containerd удерживаются (`apt-mark hold`
# выше) — их обновляют через kubeadm upgrade.
cat > /etc/apt/sources.list <<'EOF'
# Debian 13 (trixie), зеркало mirror.yandex.ru. Каждая строка — с non-free и
# non-free-firmware (нужны для firmware-iwlwifi и подобных).
deb https://mirror.yandex.ru/debian trixie main contrib non-free non-free-firmware
deb https://mirror.yandex.ru/debian trixie-updates main contrib non-free non-free-firmware
deb https://mirror.yandex.ru/debian-security trixie-security main contrib non-free non-free-firmware
EOF
# Установщик добавляет cdrom-строку, cloud-образ Debian — deb822-файл; оба
# дублировали бы репозитории, поэтому удаляем.
rm -f /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources 2>/dev/null || true
apt-get clean >/dev/null 2>&1 || true
rm -rf /var/lib/apt/lists/* 2>/dev/null || true
log "sources.list: mirror.yandex.ru (trixie, trixie-updates, trixie-security)"

log "готово"


#!/bin/bash
# kube-vip-setup.sh — автодеплой kube-vip (static pod VIP API-сервера) на ноду.
#
# Устанавливается как /usr/local/sbin/nuc-kube-vip. Вызывается:
#   * systemd-юнитом nuc-kube-vip.service при загрузке — повторяет попытки,
#     пока не появится default route (Wi-Fi настраивается уже после установки);
#   * из nuc-wifi сразу после успешного подключения Wi-Fi;
#   * вручную: sudo nuc-kube-vip (идемпотентно; после смены uplink-интерфейса).
#
# Почему так:
#   - env vip_interface в k8s/kube-vip/kube-vip.yaml — имя физического
#     интерфейса, а оно у нод разное (wlp0s20f3 / wlo1 / eno1). Здесь имя
#     определяется по default route (`ip route show default`) и подставляется
#     в копию манифеста — один шаблон подходит всем нодам;
#   - манифест кладётся в /etc/kubernetes/manifests ДО `kubeadm init`: до init
#     kubelet ещё не настроен и под просто ждёт файла, после init — стартует;
#   - /opt/offline/kube-vip/kube-vip.yaml — шаблон из offline-extras (его
#     положил late-command.sh при установке), в git он не меняется.
#
# VIP_INTERFACE — переопределение интерфейса (по умолчанию — из default route).

set -euo pipefail

SRC="/opt/offline/kube-vip/kube-vip.yaml"
DEST_DIR="/etc/kubernetes/manifests"
DEST="${DEST_DIR}/kube-vip.yaml"
VIP_INTERFACE="${VIP_INTERFACE:-}"

log() { echo "[nuc-kube-vip] $*"; }

[ "$(id -u)" -eq 0 ] || exec sudo -- "$0" "$@"

if [ ! -f "${SRC}" ]; then
  log "ОШИБКА: нет ${SRC} — offline-extras не встроены (см. packer/preseed/README.md)"
  exit 1
fi

# --- 1. Интерфейс для VIP --------------------------------------------------
# default route может быть не один (провод + Wi-Fi): берём маршрут с
# наименьшей метрикой — это и есть активный uplink ноды.
if [ -z "${VIP_INTERFACE}" ]; then
  VIP_INTERFACE="$(ip -o -4 route show default 2>/dev/null | awk '
    {
      dev = ""; metric = ""
      for (i = 1; i <= NF; i++) {
        if ($i == "dev")    dev = $(i + 1)
        if ($i == "metric") metric = $(i + 1)
      }
      if (dev != "" && (best == "" || (metric == "" ? 0 : metric) < best_metric)) {
        best = dev
        best_metric = (metric == "" ? 0 : metric)
      }
    }
    END { if (best != "") print best }')"
fi
if [ -z "${VIP_INTERFACE}" ]; then
  log "нет default route — интерфейс VIP неизвестен (Wi-Fi не настроен? sudo nuc-wifi)"
  exit 1
fi
if ! ip -o link show dev "${VIP_INTERFACE}" >/dev/null 2>&1; then
  log "ОШИБКА: интерфейса ${VIP_INTERFACE} нет (проверьте ip -br link)"
  exit 1
fi
log "default route: $(ip -o -4 route show default | head -n1)"

# --- 2. Манифест с подставленным интерфейсом -------------------------------
install -d -m 0755 "${DEST_DIR}"
tmp="$(mktemp "${DEST_DIR}/.kube-vip.yaml.XXXXXX")"
trap 'rm -f "${tmp}"' EXIT

# Меняем только value у env vip_interface (строка сразу после name).
sed -E '/^[[:space:]]*-[[:space:]]*name:[[:space:]]*vip_interface[[:space:]]*$/{
n
s/^([[:space:]]*value:[[:space:]]*).*$/\1'"${VIP_INTERFACE}"'/
}' "${SRC}" > "${tmp}"

got="$(awk '/name:[[:space:]]*vip_interface/{
  getline
  sub(/^[[:space:]]*value:[[:space:]]*/, "")
  gsub(/[[:space:]]+$/, "")
  print
  exit
}' "${tmp}")"
if [ "${got}" != "${VIP_INTERFACE}" ]; then
  log "ОШИБКА: в ${SRC} нет env vip_interface (шаблон повреждён?)"
  exit 1
fi

chmod 0644 "${tmp}"
mv -f "${tmp}" "${DEST}"
trap - EXIT

# --- 3. Отчёт --------------------------------------------------------------
log "манифест: ${DEST} (vip_interface=${VIP_INTERFACE})"
if [ -f /etc/kubernetes/admin.conf ]; then
  log "кластер уже инициализирован — kubelet перезапустит под kube-vip автоматически"
else
  log "кластера ещё нет — манифест ждёт kubeadm init (это нормально)"
fi

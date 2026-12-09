#!/bin/bash
# node-bootstrap.sh — автоматическая инициализация первой control-plane ноды.
#
# Устанавливается как /usr/local/sbin/nuc-bootstrap. systemd-юнит
# nuc-bootstrap.service запускает его при загрузке, пока не появится флаг
# /var/lib/nuc-bootstrap.done.
#
# Почему так:
#   - Wi-Fi и SSID/пароль — секрет, настраиваются на устройстве (nuc-wifi);
#     пока нет default route и адреса из DHCP-резерваций .11–.13, скрипт
#     повторяет попытку (exit 2 -> Restart=on-failure через 30 с);
#   - hostname и /etc/hosts выставляются через nuc-setup (images/common/nuc-setup.sh) без
#     интерактивного ввода: имя определяется по IP (.11 -> nuc1 и т.д.);
#   - kubeadm init выполняется ТОЛЬКО на nuc1 (.11). Остальные ноды join-ятся
#     вручную командой из /var/lib/nuc-bootstrap/control-plane-join.sh:
#     bootstrap-token и certificate-key — секреты, в git их нет;
#   - после init admin.conf копируется пользователю user, а join-команда
#     сохраняется на ноде (root, 0600).
#
# Коды выхода:
#   0 — успех или не первая control-plane (флаг поставлен);
#   1 — фатальная ошибка (юнит не перезапускает: RestartPreventExitStatus=1);
#   2 — предусловия ещё не выполнены (сеть, IP, kube-vip, образы) — повтор.

set -euo pipefail

FIRST_NODE_IP="192.168.88.11"
FIRST_NODE_HOSTNAME="nuc1"
KUBECONFIG_FILE="/etc/kubernetes/admin.conf"
DONE_FLAG="/var/lib/nuc-bootstrap.done"
JOIN_DIR="/var/lib/nuc-bootstrap"
JOIN_SCRIPT="${JOIN_DIR}/control-plane-join.sh"
INIT_LOG="/var/log/nuc-bootstrap-init.log"
IMPORT_FLAG="/var/lib/nuc-offline/.imported"

log() { echo "[nuc-bootstrap] $*"; }

[ "$(id -u)" -eq 0 ] || exec sudo -- "$0" "$@"

if [ -f "${DONE_FLAG}" ]; then
  log "уже выполнено (${DONE_FLAG}) — выходим"
  exit 0
fi

# Кластер уже инициализирован (например, ручной kubeadm init) — только флаг.
if [ -f "${KUBECONFIG_FILE}" ]; then
  log "кластер уже инициализирован (${KUBECONFIG_FILE}) — init не нужен"
  install -d -m 0755 "$(dirname "${DONE_FLAG}")"
  date -u +%FT%TZ > "${DONE_FLAG}"
  exit 0
fi

# --- 1. Сеть: default route, интерфейс и адрес -----------------------------
default_iface="$(ip -o -4 route show default 2>/dev/null | awk '{print $5; exit}')"
if [ -z "${default_iface}" ]; then
  log "нет default route — Wi-Fi не настроен? sudo nuc-wifi"
  exit 2
fi
node_ip="$(ip -o -4 addr show dev "${default_iface}" 2>/dev/null \
  | awk '{print $4; exit}' | cut -d/ -f1)"
if [ -z "${node_ip}" ]; then
  log "на ${default_iface} нет IPv4 — ждём DHCP"
  exit 2
fi
case "${node_ip}" in
  192.168.88.11) node_host="nuc1" ;;
  192.168.88.12) node_host="nuc2" ;;
  192.168.88.13) node_host="nuc3" ;;
  *)
    log "адрес ${node_ip} вне DHCP-резерваций .11–.13 — ждём адрес из плана"
    exit 2
    ;;
esac
log "default route: ${node_ip} на ${default_iface} (hostname ${node_host})"

# --- 2. hostname и /etc/hosts ----------------------------------------------
if [ ! -x /usr/local/sbin/nuc-setup ]; then
  log "ОШИБКА: нет /usr/local/sbin/nuc-setup (nuc-setup.sh не выполнен?)"
  exit 1
fi
if [ "$(hostname)" != "${node_host}" ] \
   || ! getent hosts "${node_host}" >/dev/null 2>&1; then
  log "настраиваю hostname ${node_host} через nuc-setup"
  if ! /usr/local/sbin/nuc-setup --hostname "${node_host}"; then
    log "ОШИБКА: nuc-setup не смог настроить hostname"
    exit 1
  fi
fi
if ! getent hosts "${node_host}" >/dev/null 2>&1; then
  log "ОШИБКА: ${node_host} не резолвится — проверьте /etc/hosts"
  exit 1
fi

# --- 3. На остальных нодах init не выполняем -------------------------------
if [ "${node_ip}" != "${FIRST_NODE_IP}" ] \
   || [ "${node_host}" != "${FIRST_NODE_HOSTNAME}" ]; then
  log "это не первая control-plane (${node_host}/${node_ip}); kubeadm init не выполняется"
  log "join-команда — в ${JOIN_SCRIPT} на ${FIRST_NODE_HOSTNAME} (см. README)"
  install -d -m 0755 "$(dirname "${DONE_FLAG}")"
  date -u +%FT%TZ > "${DONE_FLAG}"
  exit 0
fi

# --- 4. Предусловия kubeadm init -------------------------------------------
if [ ! -f /etc/kubernetes/manifests/kube-vip.yaml ]; then
  log "манифеста kube-vip нет — пытаюсь создать через nuc-kube-vip"
  if ! /usr/local/sbin/nuc-kube-vip; then
    log "kube-vip ещё не готов — повторю позже"
    exit 2
  fi
fi
if [ ! -f "${IMPORT_FLAG}" ]; then
  log "образы ещё не импортированы (${IMPORT_FLAG}) — ждём nuc-import-images"
  exit 2
fi
if ! systemctl is-active --quiet containerd; then
  log "containerd не активен — ждём"
  exit 2
fi

# --- 5. kubeadm init -------------------------------------------------------
log "запускаю kubeadm init (control-plane endpoint 192.168.88.2:6443)"
install -d -m 0755 "$(dirname "${INIT_LOG}")" "$(dirname "${JOIN_SCRIPT}")"
# Лог содержит bootstrap-token/certificate-key: создаём его сразу 0600,
# tee открывает существующий файл и сохраняет права.
install -m 0600 /dev/null "${INIT_LOG}"
if ! kubeadm init \
      --pod-network-cidr=10.42.0.0/16 \
      --service-cidr=10.96.0.0/12 \
      --control-plane-endpoint=192.168.88.2:6443 \
      --upload-certs \
      --skip-phases=addon/kube-proxy 2>&1 | tee "${INIT_LOG}"; then
  chmod 0640 "${INIT_LOG}" 2>/dev/null || true
  log "ОШИБКА: kubeadm init завершился с ошибкой; автоматический reset не выполняю."
  log "        лог: ${INIT_LOG}; разберитесь и повторите после kubeadm reset -f"
  exit 1
fi
chmod 0640 "${INIT_LOG}" 2>/dev/null || true

# --- 6. kubeconfig пользователя и join-команда ------------------------------
if [ ! -f "${KUBECONFIG_FILE}" ]; then
  log "ОШИБКА: kubeadm init завершился, но нет ${KUBECONFIG_FILE}"
  exit 1
fi
install -d -o user -g user -m 0700 /home/user/.kube
install -o user -g user -m 0600 "${KUBECONFIG_FILE}" /home/user/.kube/config
log "kubeconfig: /home/user/.kube/config"

join_cmd="$(grep -E '^[[:space:]]*kubeadm join .*--control-plane .*--certificate-key ' \
  "${INIT_LOG}" | head -n1 | sed -E 's/^[[:space:]]+//' || true)"
if [ -n "${join_cmd}" ]; then
  cat > "${JOIN_SCRIPT}" <<EOF
#!/bin/bash
# Команда подключения control-plane ноды (создана nuc-bootstrap на ${FIRST_NODE_HOSTNAME}).
# ВНИМАНИЕ: содержит bootstrap-token и certificate-key. Не коммитить в git.
# Срок действия по умолчанию: token — 24 ч, certificate-key — 2 ч.
# При истечении на ${FIRST_NODE_HOSTNAME}:
#   sudo kubeadm token create --print-join-command
#   sudo kubeadm init phase upload-certs --upload-certs
${join_cmd}
EOF
  chmod 0600 "${JOIN_SCRIPT}"
  log "join-команда сохранена: ${JOIN_SCRIPT} (root, 0600)"
else
  log "ПРЕДУПРЕЖДЕНИЕ: не нашёл join-команду в ${INIT_LOG}"
fi

install -d -m 0755 "$(dirname "${DONE_FLAG}")"
date -u +%FT%TZ > "${DONE_FLAG}"
log "готово: первая control-plane инициализирована"

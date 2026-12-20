#!/bin/bash
# private-net-setup.sh — установка /usr/local/sbin/nuc-private-net (приватная
# сеть кластера 10.10.200.0/24 на eno1).
#
# Запускается late-command.sh при сборке образа ноды (как nuc-kube-vip и др.).
# На уже установленных нодах скрипт можно выполнить вручную:
#   scp images/onprem/private-net-setup.sh node:/tmp/ && ssh node sudo bash /tmp/private-net-setup.sh
#   ssh node sudo nuc-private-net
#
# Сеть логически изолирована: статический адрес из 10.10.200.0/24, без DHCP,
# шлюза и DNS, IPv4Forwarding=yes на eno1 (трафик подов к InternalIP других
# нод); Wi-Fi остаётся единственным uplink.
# Идемпотентность: повторный запуск не меняет уже настроенное состояние
# (networkd reconfigure выполняется только при изменении файла).

set -euo pipefail

echo "==> private-net-setup: /usr/local/sbin/nuc-private-net"
cat > /usr/local/sbin/nuc-private-net <<'RUNTIME'
#!/bin/bash
# nuc-private-net — приватная сеть кластера 10.10.200.0/24 на eno1. Идемпотентен.
#
# Использование:
#   sudo nuc-private-net                 # адрес по hostname: nuc1=.11, nuc2=.12, nuc3=.13
#   sudo nuc-private-net --ip 10.10.200.11 [--iface eno1]
#
# Что делает:
#   * пишет /etc/systemd/network/05-private-net.network (статика без шлюза/DNS/DHCP,
#     IPv4Forwarding=yes, RequiredForOnline=no) — файл 05- сортируется раньше
#     10-dhcp-uplink.network и перекрывает DHCP для eno1;
#   * убирает устаревший /etc/systemd/network/20-static.network, если он матчит eno1;
#   * переводит запись своей hostname в /etc/hosts на приватный адрес (дубликаты
#     убираются), резолвер (MikroTik 192.168.88.1) не трогает;
#   * выставляет KUBELET_EXTRA_ARGS="--node-ip=<private-ip>" в /etc/default/kubelet;
#   * применяет networkd и проверяет адрес/маршруты/forwarding.

set -euo pipefail

IFACE="eno1"
PRIVATE_IP=""
BACKUP="/var/backups/private-net-$(date +%Y%m%d)"
NETFILE="/etc/systemd/network/05-private-net.network"

if [ "$(id -u)" -ne 0 ]; then
  exec sudo -- "$0" "$@"
fi

while [ "$#" -gt 0 ]; do
  case "$1" in
    --ip)    PRIVATE_IP="${2:-}"; shift 2 ;;
    --iface) IFACE="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) echo "[nuc-private-net] неизвестный аргумент: $1" >&2; exit 2 ;;
  esac
done

HOST="$(hostname)"
if [ -z "${PRIVATE_IP}" ]; then
  case "${HOST}" in
    nuc1) PRIVATE_IP="10.10.200.11" ;;
    nuc2) PRIVATE_IP="10.10.200.12" ;;
    nuc3) PRIVATE_IP="10.10.200.13" ;;
    *)
      echo "[nuc-private-net] ОШИБКА: hostname '${HOST}' не из nuc1/nuc2/nuc3 — укажите --ip 10.10.200.N" >&2
      exit 2
      ;;
  esac
fi
case "${PRIVATE_IP}" in
  10.10.200.11|10.10.200.12|10.10.200.13) ;;
  *) echo "[nuc-private-net] ОШИБКА: ${PRIVATE_IP} не из 10.10.200.11–13 (см. docs/plan.md)" >&2; exit 2 ;;
esac
if ! ip link show dev "${IFACE}" >/dev/null 2>&1; then
  echo "[nuc-private-net] ОШИБКА: интерфейса ${IFACE} нет (ip -br link)" >&2
  exit 1
fi
log() { echo "[nuc-private-net] $*"; }

# --- 0. Бэкап текущих файлов (один раз в день, не перезаписывает более ранний) ---
install -d -m 0700 "${BACKUP}/network"
[ -e "${BACKUP}/hosts" ] || [ ! -f /etc/hosts ] || cp -a /etc/hosts "${BACKUP}/hosts"
[ -e "${BACKUP}/kubelet.default" ] || [ ! -f /etc/default/kubelet ] || cp -a /etc/default/kubelet "${BACKUP}/kubelet.default"
for f in 10-dhcp-uplink.network 20-static.network; do
  [ -e "${BACKUP}/network/${f}" ] || [ ! -f "/etc/systemd/network/${f}" ] || \
    cp -a "/etc/systemd/network/${f}" "${BACKUP}/network/${f}"
done

# --- 1. /etc/systemd/network/05-private-net.network -------------------------
NEW_CONTENT="$(cat <<EOF
# Приватная сеть кластера (10.10.200.0/24, ${IFACE}): статика без шлюза/DNS/DHCP,
# forwarding включён (поды обращаются к InternalIP других нод, kubelet:10250);
# Wi-Fi остаётся единственным uplink.
# Создано nuc-private-net (k8s/private-network, images/onprem/private-net-setup.sh).
[Match]
Name=${IFACE}

[Link]
RequiredForOnline=no

[Network]
Address=${PRIVATE_IP}/24
DHCP=no
IPv6AcceptRA=no
LinkLocalAddressing=no
IPv4Forwarding=yes
EOF
)"
NET_CHANGED=0
if [ ! -f "${NETFILE}" ] || [ "$(cat "${NETFILE}")" != "${NEW_CONTENT}" ]; then
  install -d -m 0755 /etc/systemd/network
  printf '%s\n' "${NEW_CONTENT}" > "${NETFILE}.tmp"
  chmod 0644 "${NETFILE}.tmp"
  mv -f "${NETFILE}.tmp" "${NETFILE}"
  NET_CHANGED=1
  log "записан ${NETFILE} (${PRIVATE_IP}/24 на ${IFACE})"
else
  log "${NETFILE} уже актуален"
fi

# --- 2. Удалить устаревший 20-static.network с Name=eno1 --------------------
if [ -f /etc/systemd/network/20-static.network ] && \
   awk -F= '/^\[Match\]/{m=1;next} /^\[/{m=0} m && $1=="Name"{print $2}' \
       /etc/systemd/network/20-static.network | tr ',' '\n' | \
       sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | grep -qx "${IFACE}"; then
  rm -f /etc/systemd/network/20-static.network
  log "удалён устаревший 20-static.network (матчил eno1; бэкап в ${BACKUP}/network/)"
fi

# --- 3. /etc/hosts: hostname -> приватный адрес -----------------------------
tmp_hosts="$(mktemp)"
trap 'rm -f "${tmp_hosts}"' EXIT
awk -v host="${HOST}" -v ip="${PRIVATE_IP}" '
  BEGIN { done = 0 }
  /^[[:space:]]*#/ || NF == 0 { print; next }
  {
    if ($2 == host) {
      if (!done) { print ip "\t" host; done = 1 }
      next
    }
    print
  }
  END { if (!done) print ip "\t" host }
' /etc/hosts > "${tmp_hosts}"
if ! cmp -s "${tmp_hosts}" /etc/hosts; then
  install -m 0644 "${tmp_hosts}" /etc/hosts
  log "/etc/hosts: ${HOST} -> ${PRIVATE_IP}"
else
  log "/etc/hosts уже указывает ${HOST} -> ${PRIVATE_IP}"
fi
rm -f "${tmp_hosts}"
trap - EXIT

# --- 4. kubelet: --node-ip в /etc/default/kubelet ----------------------------
install -d -m 0755 /etc/default
tmp_kubelet="$(mktemp)"
trap 'rm -f "${tmp_kubelet}"' EXIT
if [ -f /etc/default/kubelet ]; then
  grep -vE '^[[:space:]]*KUBELET_EXTRA_ARGS=' /etc/default/kubelet > "${tmp_kubelet}" || true
fi
printf 'KUBELET_EXTRA_ARGS="--node-ip=%s"\n' "${PRIVATE_IP}" >> "${tmp_kubelet}"
if [ ! -f /etc/default/kubelet ] || ! cmp -s "${tmp_kubelet}" /etc/default/kubelet; then
  install -m 0644 "${tmp_kubelet}" /etc/default/kubelet
  log "/etc/default/kubelet: KUBELET_EXTRA_ARGS=--node-ip=${PRIVATE_IP}"
else
  log "/etc/default/kubelet уже содержит --node-ip=${PRIVATE_IP}"
fi
rm -f "${tmp_kubelet}"
trap - EXIT

# --- 5. Применить networkd ---------------------------------------------------
if [ "${NET_CHANGED}" -eq 1 ] || ! ip -4 addr show dev "${IFACE}" | grep -q "inet ${PRIVATE_IP}/24"; then
  systemctl enable systemd-networkd >/dev/null 2>&1 || true
  networkctl reload || true
  networkctl reconfigure "${IFACE}" || true
  for _ in $(seq 1 15); do
    if ip -4 addr show dev "${IFACE}" | grep -q "inet ${PRIVATE_IP}/24"; then
      break
    fi
    sleep 1
  done
fi

# --- 6. Проверки -------------------------------------------------------------
ip -4 addr show dev "${IFACE}" | grep -q "inet ${PRIVATE_IP}/24" || {
  echo "[nuc-private-net] ОШИБКА: на ${IFACE} нет ${PRIVATE_IP}/24" >&2
  ip -br addr show "${IFACE}" >&2
  exit 1
}
for _ in $(seq 1 10); do
  if ! ip route show default | grep -q "dev ${IFACE}"; then
    break
  fi
  sleep 1
done
if ip route show default | grep -q "dev ${IFACE}"; then
  echo "[nuc-private-net] ОШИБКА: default route через ${IFACE} остался (DHCP не выключен?)" >&2
  ip route show default >&2
  exit 1
fi
fwd="$(cat "/proc/sys/net/ipv4/conf/${IFACE}/forwarding" 2>/dev/null || echo 0)"
if [ "${fwd}" != "1" ]; then
  echo "[nuc-private-net] ОШИБКА: net.ipv4.conf.${IFACE}.forwarding=${fwd} (ожидался 1; проверьте IPv4Forwarding=yes в ${NETFILE})" >&2
  exit 1
fi
log "OK: $(ip -br addr show "${IFACE}" | tr -s ' ')"
log "default route: $(ip route show default | tr '\n' ' ')"
log "forwarding ${IFACE}=${fwd}"
RUNTIME
chmod 0755 /usr/local/sbin/nuc-private-net
echo "==> private-net-setup: готово; запуск: sudo nuc-private-net"

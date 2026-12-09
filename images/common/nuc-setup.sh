#!/bin/bash
# nuc-setup.sh — первичная настройка ноды (hostname / статический адрес) при
# первом SSH-входе. Общий скрипт обеих сборок: его запускает provisioner
# images/cloud и late-command.sh в images/onprem (как /usr/local/sbin/nuc-setup).
#
# Зачем: если DHCP не выдал резервированный адрес (.11/.12/.13) или нода
# «безымянная», настраивать её нужно интерактивно. kubeadm падает, если hostname
# не резолвится или повторяется на другой ноде, поэтому hostname и /etc/hosts —
# обязательный шаг.
#
# Как работает:
#   * /usr/local/sbin/nuc-setup — интерактивный (или с флагами) настройщик:
#     hostname, запись в /etc/hosts, опционально статический адрес через
#     systemd-networkd (конфиг матчится по имени интерфейса, поэтому работает
#     и в QEMU, и на NUC);
#   * /etc/profile.d/zz-nuc-setup.sh — хук: запускает nuc-setup один раз при
#     первом интерактивном SSH-входе (не мешает неинтерактивным командам и
#     provisioning-у образа).

set -euo pipefail

echo "==> nuc-setup: /usr/local/sbin/nuc-setup"
cat > /usr/local/sbin/nuc-setup <<'RUNTIME'
#!/bin/bash
# nuc-setup — hostname / статический IP для ноды. Идемпотентен.
#
# Использование:
#   sudo nuc-setup                      # интерактивно
#   sudo nuc-setup --hostname nuc2 --ip 192.168.88.12
#   sudo nuc-setup --hostname nuc3      # hostname без смены адресации
#
# Адреса — из docs/plan.md: LAN 192.168.88.0/24, шлюз .1, ноды .11–.13.

set -uo pipefail

GATEWAY="192.168.88.1"
PREFIX="24"
DONE_FLAG="/var/lib/nuc-setup.done"

if [ "$(id -u)" -ne 0 ]; then
  exec sudo -- "$0" "$@"
fi

HOSTNAME_ARG=""
IP_ARG=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --hostname) HOSTNAME_ARG="${2:-}"; shift 2 ;;
    --ip)       IP_ARG="${2:-}"; shift 2 ;;
    -h|--help)  sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "неизвестный аргумент: $1" >&2; exit 2 ;;
  esac
done

iface="$(ip -o -4 route show default 2>/dev/null | awk '{print $5}' | head -n1)"
ip_now="$(ip -o -4 addr show "${iface:-lo}" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)"
host_now="$(hostname)"

echo "--- текущее состояние ---"
echo "hostname : ${host_now}"
echo "interface: ${iface:-<нет default route>}"
echo "address  : ${ip_now:-<нет адреса>}"
echo

suggest_host=""
case "${ip_now:-}" in
  192.168.88.11) suggest_host="nuc1" ;;
  192.168.88.12) suggest_host="nuc2" ;;
  192.168.88.13) suggest_host="nuc3" ;;
esac
# Запасной вариант — валидное по RFC 1123 имя (не «nucX»: заглавные буквы в
# hostname недопустимы, и Enter без ввода не должен приводить к ошибке).
[ -n "${suggest_host}" ] || suggest_host="nuc-node"

new_host="${HOSTNAME_ARG}"
if [ -z "${new_host}" ]; then
  attempts=0
  while :; do
    read -r -p "hostname [${suggest_host}]: " new_host
    new_host="${new_host:-${suggest_host}}"
    if printf '%s' "${new_host}" | grep -qE '^[a-z0-9]([a-z0-9-]*[a-z0-9])?$'; then
      break
    fi
    attempts=$((attempts + 1))
    if [ "${attempts}" -ge 3 ]; then
      echo "ОШИБКА: hostname '${new_host}' не по RFC 1123 (a-z0-9 и дефис)" >&2
      exit 1
    fi
    echo "  имя должно состоять из a-z, 0-9 и дефиса; попробуйте ещё раз"
    new_host=""
  done
fi
if ! printf '%s' "${new_host}" | grep -qE '^[a-z0-9]([a-z0-9-]*[a-z0-9])?$'; then
  echo "ОШИБКА: hostname '${new_host}' не по RFC 1123 (a-z0-9 и дефис)" >&2
  exit 1
fi

# Статический адрес: спрашиваем, только если DHCP дал не резервированный адрес
# и адрес не передан флагом.
new_ip="${IP_ARG}"
if [ -z "${new_ip}" ] && [ -z "${HOSTNAME_ARG}" ] && [ -t 0 ]; then
  case "${ip_now:-}" in
    192.168.88.11|192.168.88.12|192.168.88.13) ;;
    *)
      echo
      echo "Адрес ${ip_now:-<нет>} не из резерваций нод (.11/.12/.13)."
      read -r -p "Задать статический адрес 192.168.88.N (N=11..13, пусто — оставить DHCP): " n
      case "${n}" in
        11|12|13) new_ip="192.168.88.${n}" ;;
      esac
      ;;
  esac
fi

if [ -n "${new_ip}" ]; then
  case "${new_ip}" in
    192.168.88.11|192.168.88.12|192.168.88.13) ;;
    *) echo "ОШИБКА: ${new_ip} вне резерваций нод (см. docs/plan.md)" >&2; exit 1 ;;
  esac
  if [ -z "${iface}" ]; then
    echo "ОШИБКА: нет интерфейса с default route — статический адрес задать нельзя" >&2
    exit 1
  fi
fi

echo
echo "--- применяю ---"
hostnamectl set-hostname "${new_host}"
echo "hostname -> ${new_host}"

# /etc/hosts: убираем строку 127.0.1.1 (её ставит установщик Debian) и пишем
# пару hostname <-> реальный адрес ноды. Именно это проверяет kubeadm
# (docs/bootstrap-nodes.md, «Проверка перед init»): hostname должен резолвиться
# в адрес ноды, а не в loopback.
sed -i -E '/^[[:space:]]*127\.0\.1\.1[[:space:]]/d' /etc/hosts
{
  if [ -n "${new_ip}" ]; then
    printf '%s\t%s\n' "${new_ip}" "${new_host}"
  elif [ -n "${ip_now}" ]; then
    printf '%s\t%s\n' "${ip_now}" "${new_host}"
  fi
} >> /etc/hosts
echo "/etc/hosts -> $(getent hosts "${new_host}" | head -n1)"

if [ -n "${new_ip}" ]; then
  install -d -m 0755 /etc/systemd/network
  cat > /etc/systemd/network/20-static.network <<EOF
# Создано nuc-setup: статический адрес ноды. Имя интерфейса берётся из
# текущего default route; файлы 2x-*.network имеют приоритет над 10-dhcp-uplink.
[Match]
Name=${iface}

[Network]
Address=${new_ip}/${PREFIX}
Gateway=${GATEWAY}
DNS=${GATEWAY}
EOF
  systemctl enable systemd-networkd >/dev/null 2>&1 || true
  networkctl reload 2>/dev/null || true
  # Сознательно НЕ вызываем `networkctl reconfigure`: это снимет текущий адрес и
  # оборвёт SSH-сессию прямо посреди настройки. Адрес применится после
  # перезагрузки либо вручную: sudo networkctl reconfigure <iface>.
  echo "адрес -> ${new_ip}/${PREFIX} на ${iface}"
  echo "  применится после перезагрузки (или: sudo networkctl reconfigure ${iface})"
fi

install -d -m 0755 "$(dirname "${DONE_FLAG}")"
date -u +%FT%TZ > "${DONE_FLAG}"

cat <<EOF

--- готово: ${new_host} ---
Дальше (docs/bootstrap-nodes.md, раздел 5):
  getent hosts "\$(hostname)"           # должен вернуть адрес ноды
  swapon --show                         # пусто
  sudo crictl version                   # RuntimeName: containerd
Сменить placeholder-пароли:
  passwd && sudo passwd
EOF
RUNTIME
chmod 0755 /usr/local/sbin/nuc-setup

echo "==> nuc-setup: /etc/profile.d/zz-nuc-setup.sh"
cat > /etc/profile.d/zz-nuc-setup.sh <<'EOF'
# Запускает первичную настройку ноды при первом интерактивном SSH-входе.
# Не срабатывает для неинтерактивных команд (scp/ssh cmd) и после успешной
# настройки (флаг /var/lib/nuc-setup.done), поэтому provisioning Packer-а и
# автоматизация не ломаются.
case $- in
  *i*) ;;
  *) return 0 ;;
esac
[ -n "${SSH_CONNECTION:-}" ] || return 0
[ -f /var/lib/nuc-setup.done ] && return 0
[ -x /usr/local/sbin/nuc-setup ] || return 0

echo
echo ">>> Первичная настройка ноды (hostname/IP). Ctrl-C — пропустить,"
echo ">>> позже: sudo nuc-setup"
/usr/local/sbin/nuc-setup || true
EOF
chmod 0644 /etc/profile.d/zz-nuc-setup.sh

echo "==> [07] Готово"

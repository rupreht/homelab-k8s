#!/bin/bash
# wifi-setup.sh — интерактивная настройка Wi-Fi на ноде (закрытый контур).
#
# Устанавливается как /usr/local/sbin/nuc-wifi. Запуск на устройстве:
#   sudo nuc-wifi                      # интерактивно: интерфейс, скан, SSID, пароль
#   sudo nuc-wifi --list               # только список сетей (скан)
#   sudo nuc-wifi --ssid Home --password 'secret' [--iface wlp0s20f3]
#   sudo nuc-wifi --forget             # удалить сохранённые профили Wi-Fi
#
# Почему так: Debian + systemd-networkd сами WPA не умеют. Связка:
#   wpa_supplicant@<iface>.service (WPA2-PSK)
#   + 10-dhcp-uplink.network (DHCP для wl*, уже в образе).
# Пароль не хранится в git: вводится на устройстве и пишется в
# /etc/wpa_supplicant/wpa_supplicant-<iface>.conf (chmod 600).
#
# Переменная WIFI_COUNTRY (по умолчанию RU) — регуляторный домен для wireless-regdb.

set -uo pipefail
COUNTRY="${WIFI_COUNTRY:-RU}"
FLAG="/var/lib/nuc-wifi.done"

[ "$(id -u)" -eq 0 ] || exec sudo -- "$0" "$@"

die()  { echo "ОШИБКА: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "нужен '$1' (пакет: $2)"; }
wifi_ifaces() { iw dev 2>/dev/null | awk '/Interface/{print $2}'; }

SSID="${WIFI_SSID:-}"
PASSWORD="${WIFI_PASSWORD:-}"
IFACE="${WIFI_IFACE:-}"
DO_LIST=0
DO_FORGET=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --ssid)     SSID="${2:-}"; shift 2 ;;
    --password) PASSWORD="${2:-}"; shift 2 ;;
    --iface)    IFACE="${2:-}"; shift 2 ;;
    --list)     DO_LIST=1; shift ;;
    --forget)   DO_FORGET=1; shift ;;
    -h|--help)  sed -n '2,16p' "$0"; exit 0 ;;
    *) die "неизвестный аргумент: $1" ;;
  esac
done

need iw iw
need wpa_passphrase wpasupplicant
command -v rfkill >/dev/null 2>&1 && rfkill unblock wifi 2>/dev/null || true

if [ "${DO_FORGET}" = "1" ]; then
  rm -f /etc/wpa_supplicant/wpa_supplicant-*.conf
  rm -f "${FLAG}"
  echo "Сохранённые профили Wi-Fi удалены."
  exit 0
fi

mapfile -t IFACES < <(wifi_ifaces)
[ "${#IFACES[@]}" -gt 0 ] || \
  die "Wi-Fi интерфейс не найден. Проверьте: dmesg | grep -i iwlwifi; rfkill list"

if [ -z "${IFACE}" ]; then
  IFACE="${IFACES[0]}"
  if [ "${#IFACES[@]}" -gt 1 ]; then
    echo "Wi-Fi интерфейсы: ${IFACES[*]}"
    read -r -p "Интерфейс [${IFACE}]: " a
    IFACE="${a:-$IFACE}"
  fi
fi
printf '%s\n' "${IFACES[@]}" | grep -Fxq "${IFACE}" || die "нет Wi-Fi интерфейса ${IFACE}"

ip link set "${IFACE}" up 2>/dev/null || true

scan_ssids() {
  iw dev "$1" scan 2>/dev/null | awk '
    /^[ \t]*SSID:/ { s=$0; sub(/^[ \t]*SSID:[ \t]*/, "", s);
      if (s != "" && !seen[s]++) print s }'
}

if [ "${DO_LIST}" = "1" ]; then
  echo "Сети на ${IFACE}:"
  scan_ssids "${IFACE}" | sed 's/^/    /'
  exit 0
fi

# --- SSID ------------------------------------------------------------------
if [ -z "${SSID}" ]; then
  mapfile -t NETS < <(scan_ssids "${IFACE}")
  echo "Доступные сети на ${IFACE}:"
  i=0
  for n in "${NETS[@]}"; do i=$((i+1)); printf '  %2d) %s\n' "${i}" "${n}"; done
  [ "${i}" -gt 0 ] || echo "  (ничего не найдено — введите SSID вручную)"
  read -r -p "SSID (номер или имя): " sel
  if printf '%s' "${sel}" | grep -qE '^[0-9]+$' && [ "${sel}" -ge 1 ] && [ "${sel}" -le "${i}" ]; then
    SSID="${NETS[$((sel-1))]}"
  else
    SSID="${sel}"
  fi
fi
[ -n "${SSID}" ] || die "пустой SSID"

# --- Пароль (скрытый ввод) -------------------------------------------------
if [ -z "${PASSWORD}" ]; then
  read -r -s -p "Пароль Wi-Fi (WPA2, пусто — открытая сеть): " PASSWORD
  echo
fi

# --- Профиль wpa_supplicant -------------------------------------------------
CONF="/etc/wpa_supplicant/wpa_supplicant-${IFACE}.conf"
install -d -m 0755 /etc/wpa_supplicant
umask 077
{
  echo "ctrl_interface=/run/wpa_supplicant"
  echo "update_config=1"
  echo "country=${COUNTRY}"
  if [ -n "${PASSWORD}" ]; then
    wpa_passphrase "${SSID}" "${PASSWORD}" | sed -n '/^network={/,$p'
  else
    printf 'network={\n\tssid="%s"\n\tkey_mgmt=NONE\n}\n' "${SSID}"
  fi
} > "${CONF}"
chmod 600 "${CONF}"
umask 022
echo "профиль: ${CONF} (SSID: ${SSID})"

# --- Запуск: WPA + DHCP -----------------------------------------------------
systemctl enable "wpa_supplicant@${IFACE}.service" >/dev/null 2>&1 || true
systemctl restart "wpa_supplicant@${IFACE}.service" || die "не удалось запустить wpa_supplicant@${IFACE}"
systemctl enable systemd-networkd >/dev/null 2>&1 || true
systemctl restart systemd-networkd >/dev/null 2>&1 || true
networkctl reconfigure "${IFACE}" >/dev/null 2>&1 || true

echo "ожидаю подключение ..."
ok=0
for _ in $(seq 1 30); do
  if iw dev "${IFACE}" link 2>/dev/null | grep -q 'Connected to'; then ok=1; break; fi
  sleep 1
done

iw dev "${IFACE}" link 2>/dev/null | sed 's/^/    /'
ip -4 addr show "${IFACE}" 2>/dev/null | sed 's/^/    /'
if [ "${ok}" -ne 1 ]; then
  echo "ПРЕДУПРЕЖДЕНИЕ: подключение не подтверждено (проверьте пароль/SSID/сигнал)."
  echo "  journalctl -u wpa_supplicant@${IFACE} -b --no-pager"
  exit 3
fi
if ! ip route show default | grep -q .; then
  echo "ПРЕДУПРЕЖДЕНИЕ: Wi-Fi подключён, но DHCP не выдал маршрут по умолчанию."
fi

mkdir -p "$(dirname "${FLAG}")"
date -u +%FT%TZ > "${FLAG}"

# --- kube-vip: интерфейс VIP = интерфейс default route ----------------------
# Манифест static pod кладётся в /etc/kubernetes/manifests ДО kubeadm init:
# без него VIP 192.168.88.2 никто не поднимет. Не фатально: юнит
# nuc-kube-vip.service повторит попытку при следующей загрузке.
if [ -x /usr/local/sbin/nuc-kube-vip ]; then
  /usr/local/sbin/nuc-kube-vip || \
    echo "ПРЕДУПРЕЖДЕНИЕ: kube-vip не развёрнут (повтор: sudo nuc-kube-vip)"
fi

echo "готово: ${IFACE} подключён к '${SSID}'"

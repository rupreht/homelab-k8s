#!/bin/bash
# images/onprem/write-flash.sh — запись preseed-ISO на флешку (macOS).
#
# Extras встроены в ISO (/offline, см. build.sh), поэтому второй раздел не
# создаётся: достаточно одного `dd` на весь диск.
#
# Использование (macOS):
#   DISK=/dev/disk5 ./write-flash.sh                    # с подтверждением
#   DISK=/dev/disk5 YES=1 ./write-flash.sh              # без подтверждения
#   DISK=/dev/disk5 YES=1 SKIP_ISO=1 ./write-flash.sh   # ISO уже записан
#
# ВНИМАНИЕ: всё содержимое флешки будет уничтожено. Номер диска (`/dev/diskN`,
# НЕ раздел `diskNs1`) проверяется по diskutil: только external/removable.
# Требования: ISO собран build.sh; штатные diskutil/dd (pv — опционально).

set -euo pipefail
cd "$(dirname "$0")"
HERE="$(pwd)"

ISO="${ISO:-${HERE}/output/debian-13.8.0-amd64-DVD-1-preseed.iso}"
DISK="${DISK:-}"
YES="${YES:-0}"

say() { printf '==> %s\n' "$*"; }
die() { printf 'ОШИБКА: %s\n' "$*" >&2; exit 1; }

[ -f "${ISO}" ] || die "нет ISO: ${ISO} (соберите ./build.sh)"
printf '%s' "${DISK}" | grep -qE '^/dev/disk[0-9]+$' || \
  die "DISK должен быть целым диском /dev/diskN (например, /dev/disk5), а не разделом"

RAW="/dev/r${DISK#/dev/}"

say "ISO   : ${ISO} ($(du -sh "${ISO}" | awk '{print $1}'))"
say "диск  : ${DISK} (raw ${RAW})"
echo "--- diskutil list ---"
diskutil list "${DISK}" | sed 's/^/    /'
INFO="$(diskutil info "${DISK}")"
printf '%s\n' "${INFO}" | grep -qiE '(Device Location: *External|Removable Media: *Removable)' \
  || die "${DISK} не похож на внешний/съёмный диск — проверьте номер"
printf '%s\n' "${INFO}" | grep -qi 'Whole: *Yes' \
  || die "${DISK} не является целым диском"

if [ "${YES}" != "1" ]; then
  die "подтвердите вручную: DISK=${DISK} YES=1 ./write-flash.sh (всё содержимое диска будет уничтожено)"
fi

if [ "${SKIP_ISO:-0}" != "1" ]; then
  say "размонтирую и пишу ISO"
  diskutil unmountDisk "${DISK}" >/dev/null
  if command -v pv >/dev/null 2>&1; then
    pv "${ISO}" | sudo dd of="${RAW}" bs=4m && sync
  else
    sudo dd if="${ISO}" of="${RAW}" bs=4m && sync
  fi
else
  say "SKIP_ISO=1: ISO не перезаписываю"
fi

sync && say "sync Ok"
diskutil eject "${DISK}" >/dev/null || true
say "готово. Загрузка ноды: F10 -> флешка (UEFI), меню -> Install."

#!/bin/bash
# write-flash.sh — запись preseed-ISO на флешку и создание второго раздела
# OFFLINE (FAT32) с offline-extras (packer/preseed/assets/offline).
#
# Зачем: preseed-ISO ~3.7 GiB (DVD-1), а extras (deb + образы + helm) лежат
# отдельным FAT32-разделом с меткой OFFLINE — так ISO остаётся штатным, без
# вшивания гигабайтов, а установщик находит extras по метке (preseed/late_command).
#
# Использование (macOS):
#   DISK=/dev/disk5 ./write-flash.sh             # интерактивное подтверждение
#   DISK=/dev/disk5 YES=1 ./write-flash.sh       # без подтверждения
#
# ВНИМАНИЕ: всё содержимое флешки будет уничтожено. Номер диска (`/dev/diskN`,
# НЕ раздел `diskNs1`) проверяется по diskutil: только external physical.
# Требования: gptfdisk (sgdisk), newfs_msdos/diskutil (штатные), ISO собран
# build.sh, extras подготовлены (assets/offline).

set -euo pipefail
cd "$(dirname "$0")"
HERE="$(pwd)"

ISO="${ISO:-${HERE}/output/debian-13.8.0-amd64-DVD-1-preseed.iso}"
EXTRAS="${EXTRAS:-${HERE}/assets/offline}"
DISK="${DISK:-}"
YES="${YES:-0}"

say() { printf '==> %s\n' "$*"; }
die() { printf 'ОШИБКА: %s\n' "$*" >&2; exit 1; }

[ -f "${ISO}" ] || die "нет ISO: ${ISO} (соберите ./build.sh)"
printf '%s' "${DISK}" | grep -qE '^/dev/disk[0-9]+$' || \
  die "DISK должен быть целым диском /dev/diskN (например, /dev/disk5), а не разделом"

RAW="/dev/r${DISK#/dev/}"

# Автоопределение: extras внутри ISO (/offline) -> режим «только dd».
# (у Debian isohybrid GPT нестандартный, sgdisk его не правит — второй раздел
#  делаем только в явном режиме EMBED_EXTRAS=0.)
if [ -z "${EMBEDDED:-}" ]; then
  if command -v xorriso >/dev/null 2>&1 && \
     xorriso -indev "${ISO}" -find /offline -exec lsdl 2>/dev/null | grep -q '/offline'; then
    EMBEDDED=1
  else
    EMBEDDED=0
  fi
fi
if [ "${EMBEDDED}" = "1" ]; then
  say "ISO   : ${ISO}"
  say "extras: ВНУТРИ ISO (/offline) — второй раздел не нужен"
else
  command -v sgdisk >/dev/null 2>&1 || die "нужен sgdisk (brew install gptfdisk)"
  [ -d "${EXTRAS}" ] && [ -n "$(ls -A "${EXTRAS}" 2>/dev/null)" ] || \
    die "нет extras: ${EXTRAS} (соберите ./build.sh без NO_EXTRAS=1)"
  say "ISO   : ${ISO}"
  say "extras: ${EXTRAS} ($(du -sh "${EXTRAS}" | awk '{print $1}'))"
fi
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

# --- Режим EMBEDDED: extras уже в ISO, нужен только dd ---------------------
if [ "${EMBEDDED}" = "1" ]; then
  say "режим EMBEDDED: пишу ISO, раздел OFFLINE не создаётся"
  if [ "${SKIP_ISO:-0}" != "1" ]; then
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
  say "готово: флешка с ISO (extras внутри). Загрузка: F10 -> флешка (UEFI)."
  exit 0
fi

# 1. Пишем ISO (кроме повторного запуска с SKIP_ISO=1)
if [ "${SKIP_ISO:-0}" != "1" ]; then
  say "размонтирую и пишу ISO (~3.7 GiB, несколько минут)"
  diskutil unmountDisk "${DISK}" >/dev/null
  if command -v pv >/dev/null 2>&1; then
    pv "${ISO}" | sudo dd of="${RAW}" bs=4m && sync
  else
    sudo dd if="${ISO}" of="${RAW}" bs=4m && sync
  fi
else
  say "SKIP_ISO=1: ISO не перезаписываю"
fi

# 2. Backup-GPT в конец флешки + раздел OFFLINE (ВСЕ sgdisk-вызовы под sudo!)
diskutil unmountDisk "${DISK}" >/dev/null 2>&1 || true
say "переношу backup-GPT в конец флешки"
sudo sgdisk -e "${RAW}" >/dev/null || die "sgdisk -e не удался (нет GPT на образе?)"
COUNT="$(sudo sgdisk -p "${RAW}" | awk '/^Number/{f=1;next} f&&/^[ ]*[0-9]+/{c++} END{print c+0}')"
if [ "${COUNT}" -ge 3 ]; then
  say "разделов уже ${COUNT} — OFFLINE-раздел создавать не нужно"
else
  NEW=$((COUNT + 1))
  say "разделов в ISO: ${COUNT}; создаю p${NEW} в свободном хвосте"
  sudo sgdisk -n "${NEW}:0:0" -t "${NEW}:0700" "${RAW}" >/dev/null
fi
diskutil unmountDisk "${DISK}" >/dev/null 2>&1 || true
sync

# Индекс последнего раздела (OFFLINE) — не хардкодим s3.
LAST="$(sudo sgdisk -p "${RAW}" | awk '/^Number/{f=1;next} f&&/^[ ]*[0-9]+/{print $1}' | sort -n | tail -1)"
[ -n "${LAST}" ] || die "не удалось определить номер раздела OFFLINE"
P3="${DISK}s${LAST}"
RP3="/dev/r${DISK#/dev/}s${LAST}"
say "раздел OFFLINE: ${P3}"

# 3. Дадим ядру перечитать GPT; без p3 дальше идти нельзя.
diskutil list "${DISK}" >/dev/null 2>&1 || true
if [ ! -e "${P3}" ]; then
  say "ПРЕДУПРЕЖДЕНИЕ: ${P3} ещё не виден. Выньте и вставьте флешку, затем:"
  say "  DISK=${DISK} YES=1 SKIP_ISO=1 ./write-flash.sh"
  exit 1
fi

say "форматирую ${P3} в FAT32 (LABEL=OFFLINE)"
sudo newfs_msdos -F 32 -v OFFLINE "${RP3}" >/dev/null
diskutil info "${P3}" 2>/dev/null | grep -qiE 'Volume Name: *OFFLINE|Name.*OFFLINE' \
  || say "ВНИМАНИЕ: метка OFFLINE не подтверждена (проверьте: diskutil info ${P3})"

say "монтирую и копирую extras"
diskutil mount "${P3}" >/dev/null
MP="$(mount | awk -v d="${P3}" '$1 == d {print $3; exit}')"
[ -n "${MP}" ] && [ -d "${MP}" ] || die "не удалось смонтировать ${P3}"
mkdir -p "${MP}/offline"
COPYFILE_DISABLE=1 cp -R "${EXTRAS}/." "${MP}/offline/"
rm -rf "${MP}/.fseventsd" 2>/dev/null || true
sync && say "sync Ok"

say "готово: ${P3} -> ${MP}/offline"
ls -la "${MP}/offline" | sed 's/^/    /'
diskutil unmount "${P3}" >/dev/null || true
diskutil eject "${DISK}" >/dev/null || true
say "флешка извлечена. Загрузка NUC: F10 -> флешка (UEFI), меню -> Install."

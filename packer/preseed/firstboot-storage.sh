#!/bin/bash
# firstboot-storage.sh — первый старт ноды (установка из preseed + LVM).
#
# Установщик (preseed) уже создал VG `nuc-vg` на всём диске и три LV
# фиксированного размера (/ , /var/lib/containerd , /var/log); остальные
# экстенты VG свободны. Здесь мы создаём из них thin-pool `topolvm_thinpool` —
# его ищет lvmd TopoLVM (k8s/storage/topolvm) — оставляя ~VGFREE_RESERVE_PCT%
# свободных экстентов VG (VFree) как резерв под метаданные/рост пула.
# Партиции/VG повторно не создаём (в отличие от golden-образа, scripts/06).
#
# Устанавливается как /usr/local/sbin/nuc-firstboot, юнит nuc-firstboot.service
# запускает его один раз (флаг /var/lib/nuc-firstboot.done).

set -euo pipefail

VG="nuc-vg"
THINPOOL="topolvm_thinpool"
FLAG="/var/lib/nuc-firstboot.done"
# Резерв свободных экстентов VG (VFree), который НЕ отдаём thin-pool: запас под
# метаданные пула, будущее расширение LV и страховку от «VG заполнена на 100%».
# 0 — отдать пулу весь остаток (VFree может стать ~0). Переопределяется
# переменной окружения VGFREE_RESERVE_PCT.
VGFREE_RESERVE_PCT="${VGFREE_RESERVE_PCT:-3}"

log() { echo "[nuc-firstboot] $*"; }

log "старт: $(date -u +%FT%TZ)"

case "${VGFREE_RESERVE_PCT}" in
  ''|*[!0-9]*) VGFREE_RESERVE_PCT=3 ;;
esac
if [ "${VGFREE_RESERVE_PCT}" -ge 99 ]; then
  log "ВНИМАНИЕ: VGFREE_RESERVE_PCT=${VGFREE_RESERVE_PCT} слишком велик, использую 3"
  VGFREE_RESERVE_PCT=3
fi

if ! vgs "${VG}" >/dev/null 2>&1; then
  log "ОШИБКА: VG ${VG} не найдена — установщик не создал LVM (см. preseed.cfg)."
  log "        TopoLVM не заработает. Проверьте разметку при установке."
elif lvs "${VG}/${THINPOOL}" >/dev/null 2>&1; then
  log "thin-pool ${VG}/${THINPOOL} уже существует"
else
  POOL_PCT=$((100 - VGFREE_RESERVE_PCT))
  log "создаю thin-pool ${VG}/${THINPOOL} из ${POOL_PCT}%FREE (резерв VG ${VGFREE_RESERVE_PCT}%)"
  # --extents принимает проценты (%FREE — от текущих СВОБОДНЫХ экстентов VG),
  # --size проценты не понимает. (100-RESERVE)%FREE оставляет ~RESERVE% VFree.
  lvcreate --type thin-pool --name "${THINPOOL}" \
    --extents "${POOL_PCT}%FREE" "${VG}" \
    || log "ВНИМАНИЕ: не удалось создать thin-pool (нет свободных экстентов VG?)"
fi

# SSH host keys: установщик обычно их создаёт, но подстрахуемся для клонов.
if [ ! -s /etc/ssh/ssh_host_ed25519_key ]; then
  log "генерирую SSH host keys"
  ssh-keygen -A
fi

log "итог:"
df -h / /var/lib/containerd /var/log 2>/dev/null || df -h / | tail -n1 || true
echo "--- VG (VFree = резерв, ~${VGFREE_RESERVE_PCT}%) ---"
vgs 2>/dev/null || true
lvs 2>/dev/null || true

install -d -m 0755 "$(dirname "${FLAG}")"
date -u +%FT%TZ > "${FLAG}"
log "готово"

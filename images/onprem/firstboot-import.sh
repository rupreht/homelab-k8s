#!/bin/bash
# firstboot-import.sh — импорт образов из images/common/images.list в containerd.
#
# Устанавливается как /usr/local/sbin/nuc-import-images и запускается systemd
# юнитом nuc-import-images.service при ПЕРВОМ старте ноды (в процессе установки
# containerd ещё не запущен, поэтому импорт нельзя сделать в late-command).
#
# Логика повторяет images/cloud/scripts/04-images.sh: тарболы лежат на диске в
# /var/lib/nuc-offline/images, имя файла — санитизированная ссылка; после
# импорта создаются алиасы digest-ссылок (Cilium/TopoLVM ищутся по repo@sha256).
# По завершении тарболы удаляются (место на корне конечно), ставится флаг.
#
# Токен @K8S_VERSION@ подставляет build.sh.

set -euo pipefail

OFFLINE="/var/lib/nuc-offline"
LIST="${OFFLINE}/images.list"
IMGDIR="${OFFLINE}/images"
FLAG="${OFFLINE}/.imported"
K8S_VERSION="@K8S_VERSION@"

log() { echo "[nuc-import] $*"; }

if [ -f "${FLAG}" ]; then
  log "образы уже импортированы (${FLAG}) — выходим"
  exit 0
fi
[ -f "${LIST}" ] || { log "ОШИБКА: нет ${LIST} — нечего импортировать"; exit 1; }

# containerd должен быть запущен (unit имеет After=containerd.service).
systemctl is-active --quiet containerd || systemctl start containerd
systemctl is-active --quiet containerd || { log "ОШИБКА: containerd не запущен"; exit 1; }
# CRI-плагин поднимается сразу после старта containerd — дадим ему секунду.
sleep 2

sanitize() { printf '%s' "$1" | sed -E 's|[/:@]|_|g'; }

log "импорт образов из ${IMGDIR}"
while IFS= read -r line; do
  ref="$(printf '%s' "${line%%#*}" | tr -d '[:space:]')"
  [ -n "${ref}" ] || continue
  tar="${IMGDIR}/$(sanitize "${ref}").tar"
  [ -f "${tar}" ] || { log "ОШИБКА: нет ${tar}"; exit 1; }
  log "--> ${ref}"
  ctr -n k8s.io images import "${tar}" >/dev/null
done < "${LIST}"

# --- Алиасы digest-ссылок ------------------------------------------------
# containerd при импорте docker-archive присваивает имя только repo:tag; образы
# с digest в манифестах ищутся как repo@sha256:... — создаём такие имена.
create_alias() {
  local ref="$1" tag_ref digest canonical dst
  case "${ref}" in
    *@sha256:*) ;;
    *) return 0 ;;
  esac
  tag_ref="${ref%@*}"
  digest="${ref#*@}"
  canonical="${tag_ref%:*}@${digest}"
  for dst in "${canonical}" "${ref}"; do
    if ctr -n k8s.io images ls -q | grep -Fxq "${dst}"; then
      continue
    fi
    log "    alias ${tag_ref} -> ${dst}"
    ctr -n k8s.io images tag "${tag_ref}" "${dst}"
  done
}

while IFS= read -r line; do
  ref="$(printf '%s' "${line%%#*}" | tr -d '[:space:]')"
  [ -n "${ref}" ] || continue
  create_alias "${ref}"
done < "${LIST}"

# --- Проверка: образы images.list + образы, которые ждёт kubeadm ----------
missing=0
while IFS= read -r line; do
  ref="$(printf '%s' "${line%%#*}" | tr -d '[:space:]')"
  [ -n "${ref}" ] || continue
  crictl inspecti "${ref}" >/dev/null 2>&1 || { log "  ОТСУТСТВУЕТ: ${ref}"; missing=1; }
done < "${LIST}"

if kubeadm config images list --kubernetes-version "${K8S_VERSION}" >/tmp/kubeadm-images.list 2>/dev/null; then
  while IFS= read -r ref; do
    [ -n "${ref}" ] || continue
    crictl inspecti "${ref}" >/dev/null 2>&1 || { log "  ОТСУТСТВУЕТ: ${ref}"; missing=1; }
  done < /tmp/kubeadm-images.list
fi
rm -f /tmp/kubeadm-images.list

if [ "${missing}" -ne 0 ]; then
  log "ОШИБКА: часть образов не импортирована — kubeadm init без сети не пройдёт"
  crictl images >&2 || true
  exit 1
fi

# --- Успех: убираем тарболы, ставим флаг ---------------------------------
log "все образы на месте, удаляю тарболы для экономии места"
rm -rf "${IMGDIR}"
date -u +%FT%TZ > "${FLAG}"
log "готово"

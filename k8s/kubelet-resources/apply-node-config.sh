#!/bin/bash
# apply-node-config.sh — применить KubeletConfiguration (резервы памяти/CPU и
# пороги вытеснения) из kube-system/kubelet-config на ноду, по которой запущен
# скрипт (nuc1/nuc2/nuc3).
#
# Зачем (openspec/changes/nuc3-memory-rebalance-and-alerts, design D1):
# ConfigMap kubelet-config — источник для kubeadm join/upgrade, но живой kubelet
# читает /var/lib/kubelet/config.yaml; скрипт переносит значения из ConfigMap в
# локальный конфиг (systemReserved/kubeReserved memory 256Mi, evictionHard
# memory.available 200Mi, evictionSoft 350Mi/1m — пересчитано под nuc3 3.9 GiB),
# бэкапит старый и перезапускает kubelet. Запускать по одной ноде
# (nuc1 → nuc2 → nuc3), между нодами проверять кворум etcd 2/3.
# Ожидаемо: allocatable.memory nuc1 11418792Ki, nuc2 15515076Ki, nuc3 3217544Ki;
# на nuc3 kubepods.slice/memory.max=3504480256.
#
# Запуск на ноде (root; sudo без пароля):
#   sudo bash apply-node-config.sh
# Откат (вернуть /var/lib/kubelet/config.yaml из бэкапа):
#   sudo bash apply-node-config.sh --rollback /var/backups/kubelet-resources-<ts>
#
# Что делает (идемпотентно):
#   1) проверяет hostname (nuc1/nuc2/nuc3);
#   2) читает data.kubelet из kube-system/kubelet-config через
#      /etc/kubernetes/admin.conf и собирает целевой конфиг (сохраняет
#      локальный непустой containerRuntimeEndpoint, если в ConfigMap он пуст);
#   3) если /var/lib/kubelet/config.yaml уже совпадает — печатает «уже
#      актуально», ничего не меняет и kubelet не перезапускает;
#   4) иначе бэкапит конфиг в /var/backups/kubelet-resources-<timestamp>/,
#      атомарно заменяет /var/lib/kubelet/config.yaml, перезапускает kubelet,
#      ждёт статус Ready и печатает allocatable.memory и memory.max
#      kubepods.slice.

set -euo pipefail

ROLLBACK=0
BACKUP_PATH=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --rollback)
      ROLLBACK=1
      if [ "${2:-}" != "" ] && [ "${2#-}" = "${2}" ]; then
        BACKUP_PATH="$2"; shift 2
      else
        shift 1
      fi
      ;;
    -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
    *) echo "[kubelet-res] неизвестный аргумент: $1" >&2; exit 2 ;;
  esac
done
if [ "$(id -u)" -ne 0 ]; then
  exec sudo -- "$0" "$@"
fi

HOST="$(hostname)"
case "${HOST}" in
  nuc1|nuc2|nuc3) : ;;
  *) echo "[kubelet-res] ОШИБКА: hostname ${HOST} не из nuc1/nuc2/nuc3" >&2; exit 2 ;;
esac
log() { echo "[kubelet-res] $*"; }

KCFG="/etc/kubernetes/admin.conf"
KCFG_FILE="/var/lib/kubelet/config.yaml"
BK_ROOT="/var/backups"
KUBECTL=(kubectl --kubeconfig "${KCFG}")

[ -f "${KCFG}" ] || { echo "[kubelet-res] ОШИБКА: нет ${KCFG}" >&2; exit 2; }
[ -f "${KCFG_FILE}" ] || { echo "[kubelet-res] ОШИБКА: нет ${KCFG_FILE}" >&2; exit 2; }

wait_ready() {
  local i st active
  for i in $(seq 1 60); do
    active="$(systemctl is-active kubelet 2>/dev/null || true)"
    st="$("${KUBECTL[@]}" get node "${HOST}" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
    if [ "${active}" = "active" ] && [ "${st}" = "True" ]; then
      # Ready в API остаётся True, пока kubelet перезапускается; ждём
      # обновления status (allocatable/conditions) от нового процесса kubelet
      # (nodeStatusUpdateFrequency по умолчанию 10s), чтобы print_result
      # показывал фактические значения.
      sleep 12
      return 0
    fi
    sleep 2
  done
  echo "[kubelet-res] ОШИБКА: нода ${HOST} не стала Ready за 120 с" >&2
  return 1
}

print_result() {
  local alloc memmax active
  alloc="$("${KUBECTL[@]}" get node "${HOST}" -o jsonpath='{.status.allocatable.memory}')"
  memmax="$(cat /sys/fs/cgroup/kubepods.slice/memory.max 2>/dev/null || echo n/a)"
  active="$(systemctl is-active kubelet || true)"
  log "kubelet: ${active}"
  log "allocatable.memory=${alloc}"
  log "kubepods.slice/memory.max=${memmax}"
}

atomic_install() {
  # Использует исходный файл как источник; временный файл — в том же каталоге
  # (та же ФС), права 0644 root:root как у штатного config.yaml.
  local src="$1"
  local tmp="/var/lib/kubelet/.config.yaml.tmp.$$"
  cp "${src}" "${tmp}"
  chmod 0644 "${tmp}"
  chown root:root "${tmp}"
  mv -f "${tmp}" "${KCFG_FILE}"
}

if [ "${ROLLBACK}" -eq 1 ]; then
  if [ -z "${BACKUP_PATH}" ]; then
    echo "[kubelet-res] ОШИБКА: --rollback требует путь к каталогу/файлу бэкапа" >&2; exit 2
  fi
  if [ -d "${BACKUP_PATH}" ]; then
    BACKUP_PATH="${BACKUP_PATH}/config.yaml"
  fi
  [ -f "${BACKUP_PATH}" ] || { echo "[kubelet-res] ОШИБКА: бэкап не найден: ${BACKUP_PATH}" >&2; exit 2; }
  log "откат ${KCFG_FILE} из ${BACKUP_PATH}"
  atomic_install "${BACKUP_PATH}"
  systemctl restart kubelet
  wait_ready
  print_result
  log "откат завершён"
  exit 0
fi

TMPDIR_NODE="$(mktemp -d /tmp/kubelet-res.XXXXXX)"
trap 'rm -rf "${TMPDIR_NODE}"' EXIT

"${KUBECTL[@]}" -n kube-system get cm kubelet-config -o jsonpath='{.data.kubelet}' \
  > "${TMPDIR_NODE}/cm-kubelet.yaml"
if [ ! -s "${TMPDIR_NODE}/cm-kubelet.yaml" ]; then
  echo "[kubelet-res] ОШИБКА: data.kubelet в kubelet-config пуст" >&2; exit 1
fi

# Целевой конфиг = data.kubelet из ConfigMap; если в ConfigMap
# containerRuntimeEndpoint пуст (""), сохраняем локальное непустое значение
# (на нодах там unix:///var/run/containerd/containerd.sock).
python3 - "${TMPDIR_NODE}/cm-kubelet.yaml" "${KCFG_FILE}" "${TMPDIR_NODE}/target.yaml" <<'PY'
import pathlib, sys
cm_path, local_path, out_path = sys.argv[1], sys.argv[2], sys.argv[3]
cm = pathlib.Path(cm_path).read_text()
local = pathlib.Path(local_path).read_text()


def local_value(key):
    for line in local.splitlines():
        if line.startswith(f"{key}: "):
            return line.split(":", 1)[1].strip()
    return None


lines = cm.splitlines(keepends=True)
changed = False
for i, line in enumerate(lines):
    for key in ("containerRuntimeEndpoint",):
        if line.startswith(f"{key}: "):
            val = line.split(":", 1)[1].strip()
            lval = local_value(key)
            if val in ('""', "''", "") and lval and lval not in ('""', "''"):
                lines[i] = f"{key}: {lval}\n"
                changed = True
out = "".join(lines)
if out and not out.endswith("\n"):
    out += "\n"
pathlib.Path(out_path).write_text(out)
PY

if python3 - "${TMPDIR_NODE}/target.yaml" "${KCFG_FILE}" <<'PY'
import pathlib, sys
a = pathlib.Path(sys.argv[1]).read_text().rstrip("\n")
b = pathlib.Path(sys.argv[2]).read_text().rstrip("\n")
sys.exit(0 if a == b else 1)
PY
then
  log "уже актуально: ${KCFG_FILE} совпадает с kubelet-config (изменений нет)"
  print_result
  exit 0
fi

STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="${BK_ROOT}/kubelet-resources-${STAMP}"
mkdir -p "${BACKUP_DIR}"
chmod 0700 "${BACKUP_DIR}"
cp -a "${KCFG_FILE}" "${BACKUP_DIR}/config.yaml"
log "бэкап: ${BACKUP_DIR}/config.yaml"

atomic_install "${TMPDIR_NODE}/target.yaml"
log "обновлён ${KCFG_FILE} (резервы/пороги вытеснения kubelet)"
systemctl restart kubelet
wait_ready
print_result
log "готово на ${HOST}; откат: sudo bash $0 --rollback ${BACKUP_DIR}"

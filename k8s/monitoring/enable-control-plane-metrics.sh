#!/bin/bash
# enable-control-plane-metrics.sh — открыть метрики control-plane компонентов
# (kube-scheduler :10259, kube-controller-manager :10257, etcd :2381) на всех
# интерфейсах ноды, чтобы ServiceMonitor'ы kube-prometheus-stack (VMAgent)
# успешно скрейпили InternalIP нод и штатные алерты TargetDown/
# KubeSchedulerInstanceUnreachable/KubeControllerManagerInstanceUnreachable/
# etcd* не горели.
#
# Запуск на ноде (root; по одной ноде: nuc1 → nuc2 → nuc3 с проверкой
# кворума etcd между нодами):
#   sudo bash enable-control-plane-metrics.sh
# Откат (вернуть 127.0.0.1 из последнего/указанного бэкапа):
#   sudo bash enable-control-plane-metrics.sh --rollback [BACKUP_DIR]
#
# Что делает (идемпотентно):
#   1) проверяет hostname (nuc1/nuc2/nuc3) и здоровье etcd до изменений;
#   2) если манифесты ещё не пропатчены — бэкапит kube-scheduler.yaml /
#      kube-controller-manager.yaml / etcd.yaml в
#      /var/backups/control-plane-metrics-<timestamp>/ (mode 0700);
#   3) меняет в манифестах --bind-address=127.0.0.1 → 0.0.0.0 (scheduler,
#      controller-manager) и --listen-metrics-urls=http://127.0.0.1:2381 →
#      http://0.0.0.0:2381 (etcd); запись атомарная, временный файл вне
#      /etc/kubernetes/manifests (kubelet читает все файлы каталога);
#   4) ждёт etcd healthy (3 started), прослушивание 0.0.0.0/*:10257/10259/2381
#      и ответы локальных /livez, /healthz, /metrics.
#
# Почему так (design.md, D1–D2): kubeadm-config патчится отдельным скриптом
# (patch-kubeadm-config-metrics.py) для сохранения настроек при upgrade, а
# живые static-манифесты правятся здесь — kubeadm-config не перегенерирует их
# до следующего upgrade.

set -euo pipefail

ROLLBACK=0
BACKUP_DIR=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --rollback)
      ROLLBACK=1
      if [ "${2:-}" != "" ] && [ "${2#-}" = "${2}" ]; then
        BACKUP_DIR="$2"; shift 2
      else
        shift 1
      fi
      ;;
    -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
    *) echo "[cp-metrics] неизвестный аргумент: $1" >&2; exit 2 ;;
  esac
done
if [ "$(id -u)" -ne 0 ]; then
  exec sudo -- "$0" "$@"
fi

HOST="$(hostname)"
case "${HOST}" in
  nuc1) NODE_IP="10.10.200.11" ;;
  nuc2) NODE_IP="10.10.200.12" ;;
  nuc3) NODE_IP="10.10.200.13" ;;
  *) echo "[cp-metrics] ОШИБКА: hostname ${HOST} не из nuc1/nuc2/nuc3" >&2; exit 2 ;;
esac
log() { echo "[cp-metrics] $*"; }

MANIFESTS="/etc/kubernetes/manifests"
SCHED="${MANIFESTS}/kube-scheduler.yaml"
CM="${MANIFESTS}/kube-controller-manager.yaml"
ETCD="${MANIFESTS}/etcd.yaml"

# Атомарная замена файла манифеста: временный файл вне каталога manifests
# (kubelet читает все файлы каталога и принял бы *.tmp за под — инцидент на
# nuc2 20.12.2026). Содержимое читается/пишется в python, без потери
# завершающего перевода строки.
atomic_write_py() {
  python3 - "$@" <<'PY'
import os, pathlib, sys
# argv: mode path [src|old new]
mode, path = sys.argv[1], pathlib.Path(sys.argv[2])
if mode == "restore":
    content = pathlib.Path(sys.argv[3]).read_text()
elif mode == "replace":
    text = path.read_text()
    old, new = sys.argv[3], sys.argv[4]
    if new in text:
        sys.exit(0)
    if old not in text:
        sys.exit(3)
    content = text.replace(old, new)
elif mode == "check":
    text = path.read_text()
    old, new = sys.argv[3], sys.argv[4]
    if new in text:
        print("ok")
        sys.exit(0)
    if old in text:
        print("needs")
        sys.exit(0)
    print("unexpected")
    sys.exit(3)
else:
    sys.exit(2)
tmp = pathlib.Path("/etc/kubernetes") / (f".tmp-{path.name}.{os.getpid()}")
tmp.write_text(content)
os.chmod(tmp, 0o600)
os.replace(tmp, path)
PY
}

run_etcdctl() {
  local ctr
  ctr="$(crictl ps -q --name etcd 2>/dev/null | head -n1)"
  [ -n "${ctr}" ] || { echo "[cp-metrics] ОШИБКА: контейнер etcd не найден" >&2; return 1; }
  crictl exec "${ctr}" etcdctl \
    --endpoints=https://127.0.0.1:2379 \
    --cacert=/etc/kubernetes/pki/etcd/ca.crt \
    --cert=/etc/kubernetes/pki/etcd/server.crt \
    --key=/etc/kubernetes/pki/etcd/server.key "$@"
}

etcd_healthy() {
  run_etcdctl endpoint health --endpoints=https://127.0.0.1:2379 >/dev/null 2>&1 || return 1
  local out
  out="$(run_etcdctl member list 2>/dev/null)" || return 1
  [ -n "${out}" ] || return 1
  echo "${out}" | awk -F',' '
    { for (i = 1; i <= 6; i++) gsub(/^[ \t]+|[ \t]+$/, "", $i)
      if ($2 == "started") c++
    }
    END { exit !(c >= 3) }'
}

listening_all() {
  ss -ltnH 2>/dev/null | awk '{print $4}' | grep -Eq "(0\.0\.0\.0|\*|\[::\]):$1$"
}
listening_loopback() {
  ss -ltnH 2>/dev/null | awk '{print $4}' | grep -Eq "(127\.0\.0\.1|\[::1\]):$1$"
}

http_code() {
  curl -sk --max-time 5 -o /dev/null -w '%{http_code}' "$1" 2>/dev/null || true
}

state_ok_components() {
  listening_all 10257 || return 1
  listening_all 10259 || return 1
  [ "$(http_code https://127.0.0.1:10259/livez)" = "200" ] || return 1
  [ "$(http_code https://127.0.0.1:10257/healthz)" = "200" ] || return 1
}

state_ok_open() {
  etcd_healthy || return 1
  state_ok_components || return 1
  listening_all 2381 || return 1
  [ "$(http_code http://127.0.0.1:2381/metrics)" = "200" ] || return 1
}

state_ok_loopback() {
  etcd_healthy || return 1
  listening_loopback 10257 || return 1
  listening_loopback 10259 || return 1
  listening_loopback 2381 || return 1
}

wait_state() {
  local fn="$1" desc="$2" i ok=0
  # 180 × 2 с = 360 с: рестарт etcd может кратковременно уронить liveness
  # локального kube-apiserver (он ходит в etcd на 127.0.0.1:2379), apiserver
  # перезапускается — это занимает до ~3 минут (наблюдалось на nuc2 20.12.2026),
  # кворум etcd при этом сохраняется (2/3).
  for i in $(seq 1 180); do
    if "${fn}"; then ok=1; break; fi
    sleep 2
  done
  if [ "${ok}" -ne 1 ]; then
    echo "[cp-metrics] ОШИБКА: не достигнуто состояние (${desc}) за 360 с" >&2
    ss -ltnH | grep -E ':(10257|10259|2381)\s' >&2 || true
    run_etcdctl member list >&2 || true
    exit 1
  fi
}

# --- Откат -------------------------------------------------------------------
if [ "${ROLLBACK}" -eq 1 ]; then
  if [ -z "${BACKUP_DIR}" ]; then
    BACKUP_DIR="$(ls -1dt /var/backups/control-plane-metrics-* 2>/dev/null | head -n1 || true)"
  fi
  [ -n "${BACKUP_DIR}" ] && [ -d "${BACKUP_DIR}" ] || {
    echo "[cp-metrics] ОШИБКА: не найден каталог бэкапа (--rollback [BACKUP_DIR])" >&2
    exit 1
  }
  log "откат из ${BACKUP_DIR}"
  changed=0
  for f in kube-scheduler.yaml kube-controller-manager.yaml etcd.yaml; do
    src="${BACKUP_DIR}/${f}"
    dst="${MANIFESTS}/${f}"
    [ -f "${src}" ] || { echo "[cp-metrics] ОШИБКА: в бэкапе нет ${f}" >&2; exit 1; }
    if ! cmp -s "${src}" "${dst}"; then
      atomic_write_py restore "${dst}" "${src}"
      changed=$((changed + 1))
    fi
  done
  if [ "${changed}" -eq 0 ]; then
    log "манифесты уже соответствуют бэкапу (изменений нет)"
  else
    log "восстановлены манифесты (${changed} шт.) — жду 127.0.0.1:10257/10259/2381 и etcd healthy"
  fi
  wait_state state_ok_loopback "loopback-порты и etcd healthy"
  log "ГОТОВО (откат): ${HOST}, порты метрик снова на 127.0.0.1, etcd healthy"
  exit 0
fi

# --- 0. Проверка etcd до изменений ------------------------------------------
etcd_healthy || {
  echo "[cp-metrics] ОШИБКА: etcd не healthy (нужно 3 started) — работы прерваны до изменений" >&2
  run_etcdctl member list >&2 || true
  exit 1
}
log "etcd healthy (3 started), нода ${HOST} (${NODE_IP})"

# --- 1. Нужны ли изменения (проверка до бэкапа, чтобы бэкап всегда был исходным) ---
needs=0
check_manifest() {
  local path="$1" old="$2" new="$3" res
  set +e
  res="$(atomic_write_py check "${path}" "${old}" "${new}")"
  local rc=$?
  set -e
  case "${res}:${rc}" in
    ok:0) return 0 ;;
    needs:0) needs=$((needs + 1)); return 0 ;;
    *)
      echo "[cp-metrics] ОШИБКА: в ${path} не найдено ни '${new}', ни '${old}' (ручная правка манифеста?)" >&2
      exit 1
      ;;
  esac
}
check_manifest "${SCHED}" "--bind-address=127.0.0.1" "--bind-address=0.0.0.0"
check_manifest "${CM}" "--bind-address=127.0.0.1" "--bind-address=0.0.0.0"
check_manifest "${ETCD}" "--listen-metrics-urls=http://127.0.0.1:2381" "--listen-metrics-urls=http://0.0.0.0:2381"

if [ "${needs}" -eq 0 ]; then
  log "уже применено (изменений нет)"
  wait_state state_ok_open "0.0.0.0/*:10257/10259/2381, etcd healthy (3 started), локальные /livez_/healthz/metrics"
  log "ГОТОВО: ${HOST}, метрики control-plane слушают 0.0.0.0 (10257/10259/2381), etcd healthy"
  exit 0
fi

# --- 2. Бэкап исходных манифестов --------------------------------------------
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="/var/backups/control-plane-metrics-${STAMP}"
install -d -m 0700 "${BACKUP}"
cp -a "${SCHED}" "${CM}" "${ETCD}" "${BACKUP}/"
log "бэкап: ${BACKUP}"

# --- 3. Патч манифестов ------------------------------------------------------
patch_manifest() {
  local path="$1" old="$2" new="$3"
  atomic_write_py check "${path}" "${old}" "${new}" | grep -q needs || return 0
  atomic_write_py replace "${path}" "${old}" "${new}"
  log "patched: $(basename "${path}"): ${old} -> ${new}"
}

# Сначала scheduler/controller-manager (не влияют на apiserver), ждём их
# готовность, и только потом трогаем etcd — меньше одновременных рестартов.
patch_manifest "${SCHED}" "--bind-address=127.0.0.1" "--bind-address=0.0.0.0"
patch_manifest "${CM}" "--bind-address=127.0.0.1" "--bind-address=0.0.0.0"
log "жду scheduler/controller-manager на 0.0.0.0 (10257/10259)..."
wait_state state_ok_components "0.0.0.0/*:10257/10259, локальные /livez и /healthz"

patch_manifest "${ETCD}" "--listen-metrics-urls=http://127.0.0.1:2381" "--listen-metrics-urls=http://0.0.0.0:2381"
log "манифест etcd обновлён — static-под etcd перезапускается, жду готовности"
wait_state state_ok_open "0.0.0.0/*:10257/10259/2381, etcd healthy (3 started), локальные /livez_/healthz/metrics"
log "ГОТОВО: ${HOST}, метрики control-plane слушают 0.0.0.0 (10257/10259/2381), etcd healthy"
log "проверьте с рабочей машины: kubectl get nodes; up{job=~\"kube-scheduler|kube-controller-manager|kube-etcd\"}"

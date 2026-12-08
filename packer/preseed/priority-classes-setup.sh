#!/bin/bash
# priority-classes-setup.sh — автодеплой PriorityClass и защиты high-priority.
#
# Устанавливается как /usr/local/sbin/nuc-priority-classes. Вызывается
# systemd-юнитом nuc-priority-classes.service при загрузке ноды: ждёт, пока
# появится /etc/kubernetes/admin.conf (kubeadm init на первой control-plane или
# kubeadm join --control-plane на остальных) и API станет доступен, затем
# применяет манифесты из /opt/offline/priority-classes и ставит флаг
# /var/lib/nuc-priority.done.
#
# Почему так:
#   - кластер в preseed-варианте поднимается ВРУЧНУЮ (kubeadm init/join), поэтому
#     на этапе установки применять cluster-scoped объекты некуда. Юнит повторяет
#     попытку каждые 30 с (Restart=on-failure), как nuc-kube-vip до появления
#     default route;
#   - применяются только манифесты из k8s/priority-classes: три PriorityClass и
#     два ограничения high-priority (ResourceQuota + ValidatingAdmissionPolicy),
#     подробности — k8s/priority-classes/README.md;
#   - идемпотентность: kubectl apply + флаг-файл. Повторный запуск вручную
#     безопасен: sudo rm -f /var/lib/nuc-priority.done && sudo nuc-priority-classes.
#
# KUBECONFIG_FILE — admin.conf control-plane ноды (создаётся kubeadm init/join).

set -euo pipefail

SRC_DIR="/opt/offline/priority-classes"
KUBECONFIG_FILE="/etc/kubernetes/admin.conf"
FLAG="/var/lib/nuc-priority.done"

log() { echo "[nuc-priority] $*"; }

[ "$(id -u)" -eq 0 ] || exec sudo -- "$0" "$@"

if [ -f "${FLAG}" ]; then
  log "уже применено (${FLAG}) — выходим"
  exit 0
fi

if [ ! -d "${SRC_DIR}" ]; then
  log "ОШИБКА: нет ${SRC_DIR} — offline-extras не встроены (см. packer/preseed/README.md)"
  exit 1
fi
for f in priorityclass.yaml validatingadmissionpolicy-high-priority.yaml \
         resourcequota-deny-high-priority.yaml; do
  [ -f "${SRC_DIR}/${f}" ] || { log "ОШИБКА: нет ${SRC_DIR}/${f}"; exit 1; }
done

# admin.conf появляется только после kubeadm init (nuc1) или join (nuc2/nuc3).
if [ ! -f "${KUBECONFIG_FILE}" ]; then
  log "кластер ещё не инициализирован (нет ${KUBECONFIG_FILE}) — ждём kubeadm init/join"
  exit 1
fi

export KUBECONFIG="${KUBECONFIG_FILE}"

# API может быть недоступен первые секунды после init — короткий ретрай.
ready=0
for _ in $(seq 1 10); do
  if kubectl get --raw='/readyz' >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 3
done
if [ "${ready}" != "1" ]; then
  log "API недоступен — повторим позже"
  exit 1
fi

# Порядок важен: сначала классы, затем ограничения (k8s/priority-classes/README.md).
kubectl apply -f "${SRC_DIR}/priorityclass.yaml"
kubectl apply -f "${SRC_DIR}/validatingadmissionpolicy-high-priority.yaml"
kubectl apply -f "${SRC_DIR}/resourcequota-deny-high-priority.yaml"

date -u +%FT%TZ > "${FLAG}"
log "готово: PriorityClass + ограничения high-priority применены"

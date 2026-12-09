#!/bin/bash
# stack-setup.sh — автоматическая установка кластерного стека после kubeadm init.
#
# Устанавливается как /usr/local/sbin/nuc-stack. Юнит nuc-stack.service ждёт
# появления admin.conf (kubeadm init на nuc1 или join на nuc2/nuc3) и ставит:
#   1) CRD Gateway API (до Cilium);
#   2) Cilium из локального чарта + values;
#   3) LB IPAM + BGP-манифесты Cilium;
#   4) TopoLVM из локального чарта + values;
#   5) при числе нод <= 3 снимает taint control-plane со всех нод.
#
# Всё берётся из /opt/offline: интернет в закрытом контуре не нужен.
# helm upgrade --install и kubectl apply идемпотентны; на join-нодах уже
# установленный стек пропускается, но taint снимается (если нод <= 3).
#
# Коды выхода: 0 — успех, 1 — фатальная ошибка, 2 — ждём кластер/API.

set -euo pipefail

KUBECONFIG_FILE="/etc/kubernetes/admin.conf"
FLAG="/var/lib/nuc-stack.done"
GATEWAY_API_FILE="/opt/offline/gateway-api/standard-install.yaml"
CILIUM_CHART="/opt/offline/charts/cilium-1.20.5.tgz"
CILIUM_DIR="/opt/offline/cilium"
TOPOLVM_CHART="/opt/offline/charts/topolvm-17.4.0.tgz"
TOPOLVM_DIR="/opt/offline/topolvm"
# Порог автоматического снятия taint control-plane: до 3 нод включительно.
# Переопределяется переменной окружения NODE_LIMIT при ручном запуске.
NODE_LIMIT="${NODE_LIMIT:-3}"

log() { echo "[nuc-stack] $*"; }

[ "$(id -u)" -eq 0 ] || exec sudo -- "$0" "$@"

if [ -f "${FLAG}" ]; then
  log "уже установлено (${FLAG}) — выходим"
  exit 0
fi
for f in "${GATEWAY_API_FILE}" "${CILIUM_CHART}" \
         "${CILIUM_DIR}/values.yaml" "${TOPOLVM_CHART}" \
         "${TOPOLVM_DIR}/values.yaml"; do
  [ -f "${f}" ] || { log "ОШИБКА: нет ${f} — offline-extras не встроены"; exit 1; }
done

# --- 1. Ждём kubeadm init/join и рабочий API --------------------------------
if [ ! -f "${KUBECONFIG_FILE}" ]; then
  log "кластер ещё не инициализирован (нет ${KUBECONFIG_FILE}) — ждём kubeadm init/join"
  exit 2
fi
export KUBECONFIG="${KUBECONFIG_FILE}"
ready=0
for _ in $(seq 1 20); do
  if kubectl get --raw='/readyz' >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 3
done
if [ "${ready}" != "1" ]; then
  log "API недоступен — повторим позже"
  exit 2
fi

# --- 2. Gateway API CRD (строго до Cilium) ----------------------------------
log "Gateway API CRD: ${GATEWAY_API_FILE}"
kubectl apply --server-side -f "${GATEWAY_API_FILE}"

# --- 3. Cilium --------------------------------------------------------------
helm_installed=0
if kubectl -n kube-system get daemonset cilium >/dev/null 2>&1; then
  log "Cilium уже установлен — helm пропускаю"
else
  log "helm upgrade --install cilium ${CILIUM_CHART}"
  helm upgrade --install cilium "${CILIUM_CHART}" \
    --namespace kube-system \
    -f "${CILIUM_DIR}/values.yaml"
  helm_installed=1
fi
log "жду готовности ds/cilium"
if ! kubectl -n kube-system rollout status daemonset/cilium --timeout=5m; then
  log "Cilium ещё не готов — повторим позже"
  exit 2
fi

# --- 4. LB IPAM + BGP + L2-анонсы -------------------------------------------
log "LB IPAM + BGP + L2-анонсы (манифесты Cilium)"
bgp_changed=0
for f in lb-ipam-pool.yaml bgp-cluster-config.yaml \
         bgp-peer-config.yaml bgp-advertisement.yaml \
         l2-announcement-policy.yaml; do
  out="$(kubectl apply -f "${CILIUM_DIR}/${f}")"
  printf '%s\n' "${out}" | sed 's/^/    /'
  if printf '%s\n' "${out}" | grep -Eq '(created|configured)$'; then
    bgp_changed=1
  fi
done
if [ "${helm_installed}" = "1" ] || [ "${bgp_changed}" = "1" ]; then
  log "перезапускаю Cilium для подхвата BGP"
  kubectl -n kube-system rollout restart daemonset/cilium
  if ! kubectl -n kube-system rollout status daemonset/cilium --timeout=5m; then
    log "Cilium после рестарта ещё не готов — повторим позже"
    exit 2
  fi
else
  log "BGP-конфигурация без изменений — Cilium не перезапускаю"
fi

# --- 5. TopoLVM -------------------------------------------------------------
if helm -n topolvm-system status topolvm >/dev/null 2>&1; then
  log "TopoLVM уже установлен — helm пропускаю"
else
  if ! lvs nuc-vg/topolvm_thinpool >/dev/null 2>&1; then
    log "thin-pool nuc-vg/topolvm_thinpool ещё не создан — ждём nuc-firstboot"
    exit 2
  fi
  log "helm upgrade --install topolvm ${TOPOLVM_CHART}"
  helm upgrade --install topolvm "${TOPOLVM_CHART}" \
    --namespace topolvm-system --create-namespace \
    -f "${TOPOLVM_DIR}/values.yaml"
fi
# Контроллер TopoLVM — Deployment с replicaCount: 3 и anti-affinity по
# hostname. До join остальных нод он физически не может собрать 3/3, поэтому
# здесь НЕ ждём полного rollout: helm уже создал ресурсы, а поды дособерутся
# по мере входа нод (tolerations на control-plane в values.yaml есть).
log "TopoLVM установлен (контроллер дособерётся после join остальных нод)"

# --- 6. Taint control-plane: снимаем только при числе нод <= 3 --------------
node_count="$(kubectl get nodes --no-headers 2>/dev/null | wc -l | tr -d '[:space:]' || true)"
case "${node_count}" in
  ''|*[!0-9]*) node_count=0 ;;
esac
if [ "${node_count}" -eq 0 ]; then
  log "не вижу нод в кластере — повторим позже"
  exit 2
fi
if [ "${node_count}" -le "${NODE_LIMIT}" ]; then
  log "нод ${node_count} <= ${NODE_LIMIT} — снимаю taint control-plane со всех нод"
  if ! kubectl taint nodes --all node-role.kubernetes.io/control-plane-; then
    log "ВНИМАНИЕ: kubectl taint вернул ошибку (taint мог уже отсутствовать)"
  fi
  log "control-plane taint снят со всех нод (нод: ${node_count})"
else
  log "нод ${node_count} > ${NODE_LIMIT} — taint control-plane не снимаю"
fi

install -d -m 0755 "$(dirname "${FLAG}")"
date -u +%FT%TZ > "${FLAG}"
log "готово: Gateway API, Cilium, TopoLVM установлены"

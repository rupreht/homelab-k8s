#!/bin/bash
# migrate-node.sh — перевод внутренних адресов control-plane ноды на
# приватную сеть 10.10.200.0/24 (eno1).
#
# Запуск на ноде (root; prerequisites: nuc-private-net уже настроил сеть на
# всех трёх нодах, иначе ping приватных адресов не пройдёт):
#   sudo bash migrate-node.sh --ip 10.10.200.11
#
# Что делает (идемпотентно, по шагам):
#   1) проверяет сеть eno1 и связность с двумя другими приватными адресами;
#   2) бэкапит манифесты, сертификаты, kubelet.conf, /etc/default/kubelet;
#   3) перегенерирует etcd peer/server и apiserver сертификаты с SAN
#      приватной сети (старые LAN-SAN сохраняются);
#   4) etcd: member update peer URL -> https://10.10.200.x:2380, правит
#      static-манифест etcd, ждёт healthy/3 started;
#   5) kube-apiserver: --advertise-address и пробы на приватный IP, ждёт readyz;
#   6) kubelet: kubelet.conf server -> https://10.10.200.x:6443, Node InternalIP
#      -> 10.10.200.x, self-signed serving cert с новым IP;
#   7) ждёт обновления CiliumNode InternalIP.
#
# Не трогает: VIP kube-vip, BGP (закреплён CiliumBGPNodeConfigOverride на LAN),
# L2-анонсы, kubeadm-config (его патчит k8s/private-network/patch-kubeadm-config.py),
# Wi-Fi-адреса и маршруты (единственный uplink).

set -euo pipefail

IP=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --ip) IP="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
    *) echo "[migrate-node] неизвестный аргумент: $1" >&2; exit 2 ;;
  esac
done
if [ "$(id -u)" -ne 0 ]; then
  exec sudo -- "$0" "$@"
fi

HOST="$(hostname)"
if [ -z "${IP}" ]; then
  case "${HOST}" in
    nuc1) IP="10.10.200.11" ;;
    nuc2) IP="10.10.200.12" ;;
    nuc3) IP="10.10.200.13" ;;
    *) echo "[migrate-node] ОШИБКА: укажите --ip 10.10.200.11|12|13" >&2; exit 2 ;;
  esac
fi
case "${IP}" in
  10.10.200.11) EXPECT_HOST="nuc1" ;;
  10.10.200.12) EXPECT_HOST="nuc2" ;;
  10.10.200.13) EXPECT_HOST="nuc3" ;;
  *) echo "[migrate-node] ОШИБКА: IP ${IP} не из 10.10.200.11–13" >&2; exit 2 ;;
esac
[ "${HOST}" = "${EXPECT_HOST}" ] || {
  echo "[migrate-node] ОШИБКА: hostname ${HOST} не соответствует ${IP} (ожидался ${EXPECT_HOST})" >&2
  exit 2
}
LAN_IP="192.168.88.${IP##*.}"

log() { echo "[migrate-node] $*"; }

# --- 0. Сеть и связность -----------------------------------------------------
if ! ip -4 addr show dev eno1 2>/dev/null | grep -q "inet ${IP}/24"; then
  if [ -x /usr/local/sbin/nuc-private-net ]; then
    log "сеть на eno1 не настроена — запускаю nuc-private-net --ip ${IP}"
    /usr/local/sbin/nuc-private-net --ip "${IP}"
  else
    echo "[migrate-node] ОШИБКА: нет /usr/local/sbin/nuc-private-net — установите images/onprem/private-net-setup.sh" >&2
    exit 1
  fi
fi
ip -4 addr show dev eno1 | grep -q "inet ${IP}/24" || {
  echo "[migrate-node] ОШИБКА: eno1 не имеет ${IP}/24" >&2; exit 1;
}
if ip route show default | grep -q "dev eno1"; then
  echo "[migrate-node] ОШИБКА: default route через eno1 остался" >&2; exit 1
fi
for peer in 10.10.200.11 10.10.200.12 10.10.200.13; do
  [ "${peer}" = "${IP}" ] && continue
  ping -c 2 -W 2 -q "${peer}" >/dev/null 2>&1 || {
    echo "[migrate-node] ОШИБКА: нет связи с ${peer} по eno1 (сначала nuc-private-net на всех нодах)" >&2
    exit 1
  }
done
log "сеть eno1: ${IP}/24, пиры 10.10.200.11–13 доступны"

# --- 1. Бэкап ----------------------------------------------------------------
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="/var/backups/private-net-${STAMP}"
install -d -m 0700 "${BACKUP}/pki/etcd"
cp -a /etc/kubernetes/manifests/etcd.yaml "${BACKUP}/etcd.yaml"
cp -a /etc/kubernetes/manifests/kube-apiserver.yaml "${BACKUP}/kube-apiserver.yaml"
cp -a /etc/kubernetes/kubelet.conf "${BACKUP}/kubelet.conf"
if [ -f /etc/default/kubelet ]; then cp -a /etc/default/kubelet "${BACKUP}/kubelet.default"; fi
cp -a /etc/hosts "${BACKUP}/hosts"
mkdir -p "${BACKUP}/network"
cp -a /etc/systemd/network/. "${BACKUP}/network/"
cp -a /etc/kubernetes/pki/apiserver.crt /etc/kubernetes/pki/apiserver.key "${BACKUP}/pki/" 2>/dev/null || true
cp -a /etc/kubernetes/pki/etcd/peer.crt /etc/kubernetes/pki/etcd/peer.key \
      /etc/kubernetes/pki/etcd/server.crt /etc/kubernetes/pki/etcd/server.key "${BACKUP}/pki/etcd/" 2>/dev/null || true
log "бэкап: ${BACKUP}"

ETCD_MANIFEST="/etc/kubernetes/manifests/etcd.yaml"
API_MANIFEST="/etc/kubernetes/manifests/kube-apiserver.yaml"
KUBELET_CONF="/etc/kubernetes/kubelet.conf"
K8S_VERSION="$(kubeadm version -o short)"

# --- 2. Сертификаты ----------------------------------------------------------
cert_has_ip() {
  openssl x509 -in "$1" -noout -ext subjectAltName 2>/dev/null | grep -qE "IP Address:${2}(,|[[:space:]]|$)"
}
cert_has_dns() {
  openssl x509 -in "$1" -noout -ext subjectAltName 2>/dev/null | grep -q "DNS:${2}"
}
apiserver_cert_ok() {
  local f=/etc/kubernetes/pki/apiserver.crt ip
  [ -f "${f}" ] || return 1
  for ip in 192.168.88.11 192.168.88.12 192.168.88.13 10.10.200.11 10.10.200.12 10.10.200.13 192.168.88.2 10.96.0.1; do
    cert_has_ip "${f}" "${ip}" || return 1
  done
  cert_has_dns "${f}" kube.homelab.rupreht.ru || return 1
  cert_has_dns "${f}" kubernetes.default.svc || return 1
}
etcd_certs_ok() {
  local d=/etc/kubernetes/pki/etcd
  [ -f "${d}/peer.crt" ] && [ -f "${d}/server.crt" ] || return 1
  cert_has_ip "${d}/peer.crt" "${IP}" || return 1
  cert_has_ip "${d}/server.crt" "${IP}" || return 1
  cert_has_ip "${d}/server.crt" 127.0.0.1 || return 1
}

ETCD_CERT_REGEN=0
API_CERT_REGEN=0

if ! apiserver_cert_ok; then
  log "перегенерирую сертификат kube-apiserver (SAN: LAN + 10.10.200.0/24)"
  rm -f /etc/kubernetes/pki/apiserver.crt /etc/kubernetes/pki/apiserver.key
  kubeadm init phase certs apiserver \
    --apiserver-advertise-address="${IP}" \
    --control-plane-endpoint=192.168.88.2:6443 \
    --apiserver-cert-extra-sans=192.168.88.11,192.168.88.12,192.168.88.13,10.10.200.11,10.10.200.12,10.10.200.13,kube.homelab.rupreht.ru \
    --service-cidr=10.96.0.0/12 \
    --service-dns-domain=cluster.local \
    --kubernetes-version="${K8S_VERSION}"
  apiserver_cert_ok || { echo "[migrate-node] ОШИБКА: новый apiserver.crt не прошёл проверку SAN" >&2; exit 1; }
  API_CERT_REGEN=1
fi

if ! etcd_certs_ok; then
  log "перегенерирую сертификаты etcd (peer/server, SAN включает ${IP} и LAN)"
  CFG="$(mktemp /tmp/etcd-certs.XXXXXX.yaml)"
  cat > "${CFG}" <<EOF
apiVersion: kubeadm.k8s.io/v1beta4
kind: ClusterConfiguration
kubernetesVersion: ${K8S_VERSION}
certificatesDir: /etc/kubernetes/pki
etcd:
  local:
    serverCertSANs:
    - 192.168.88.11
    - 192.168.88.12
    - 192.168.88.13
    - 10.10.200.11
    - 10.10.200.12
    - 10.10.200.13
    peerCertSANs:
    - 192.168.88.11
    - 192.168.88.12
    - 192.168.88.13
    - 10.10.200.11
    - 10.10.200.12
    - 10.10.200.13
networking:
  serviceSubnet: 10.96.0.0/12
  podSubnet: 10.42.0.0/16
EOF
  rm -f /etc/kubernetes/pki/etcd/peer.crt /etc/kubernetes/pki/etcd/peer.key \
        /etc/kubernetes/pki/etcd/server.crt /etc/kubernetes/pki/etcd/server.key
  kubeadm init phase certs etcd-peer --config "${CFG}"
  kubeadm init phase certs etcd-server --config "${CFG}"
  rm -f "${CFG}"
  etcd_certs_ok || { echo "[migrate-node] ОШИБКА: новые сертификаты etcd не прошли проверку SAN" >&2; exit 1; }
  ETCD_CERT_REGEN=1
fi
log "сертификаты: apiserver/etcd SAN OK"

# --- 3. etcd -----------------------------------------------------------------
run_etcdctl() {
  local ctr
  ctr="$(crictl ps -q --name etcd 2>/dev/null | head -n1)"
  [ -n "${ctr}" ] || { echo "[migrate-node] ОШИБКА: контейнер etcd не найден" >&2; return 1; }
  crictl exec "${ctr}" etcdctl \
    --endpoints=https://127.0.0.1:2379 \
    --cacert=/etc/kubernetes/pki/etcd/ca.crt \
    --cert=/etc/kubernetes/pki/etcd/server.crt \
    --key=/etc/kubernetes/pki/etcd/server.key "$@"
}

etcd_member_ready() {
  local out
  out="$(run_etcdctl member list 2>/dev/null || true)"
  [ -n "${out}" ] || return 1
  echo "${out}" | awk -F',' -v n="${HOST}" '
    { for (i = 1; i <= 6; i++) gsub(/^[ \t]+|[ \t]+$/, "", $i)
      if ($3 == n) { ok_name = 1 }
      if ($4 ~ /10\.10\.200\./) ok_new++
      if ($2 == "started") started++
    }
    END { exit !(ok_name && started >= 3 && ok_new >= 1) }' && \
  echo "${out}" | awk -F',' -v n="${HOST}" -v want="https://${IP}:2380" '
    { for (i = 1; i <= 6; i++) gsub(/^[ \t]+|[ \t]+$/, "", $i)
      if ($3 == n && $4 == want) found = 1 }
    END { exit !found }'
}

ETCD_MANIFEST_CHANGED=0
if grep -q "${LAN_IP}" "${ETCD_MANIFEST}"; then
  MID="$(run_etcdctl member list | awk -F',' -v n="${HOST}" '{ for (i=1;i<=6;i++) gsub(/^[ \t]+|[ \t]+$/, "", $i); if ($3 == n) print $1 }' | head -n1)"
  [ -n "${MID}" ] || { echo "[migrate-node] ОШИБКА: не найден member id для ${HOST}" >&2; exit 1; }
  cur_peer="$(run_etcdctl member list | awk -F',' -v n="${HOST}" '{ for (i=1;i<=6;i++) gsub(/^[ \t]+|[ \t]+$/, "", $i); if ($3 == n) print $4 }' | head -n1)"
  if [ "${cur_peer}" != "https://${IP}:2380" ]; then
    log "etcd member update ${MID}: peer URL ${cur_peer} -> https://${IP}:2380"
    run_etcdctl member update "${MID}" --peer-urls="https://${IP}:2380"
  fi
  python3 - "${ETCD_MANIFEST}" "${LAN_IP}" "${IP}" <<'PY'
import os, pathlib, re, sys
path, lan, ip = sys.argv[1:4]
p = pathlib.Path(path)
text = p.read_text()
new = text.replace(lan, ip)
peers = ("nuc1=https://10.10.200.11:2380,"
         "nuc2=https://10.10.200.12:2380,"
         "nuc3=https://10.10.200.13:2380")
lines = new.splitlines(keepends=True)
for i, line in enumerate(lines):
    m = re.match(r'^(\s*-\s*)--initial-cluster=.*$', line.rstrip("\n"))
    if m:
        lines[i] = m.group(1) + "--initial-cluster=" + peers + "\n"
new = "".join(lines)
if new != text:
    # временный файл ВНЕ /etc/kubernetes/manifests: kubelet читает все файлы
    # каталога манифестов и принял бы *.tmp за под (инцидент на nuc2 20.12.2026)
    tmp = pathlib.Path("/etc/kubernetes") / (f".tmp-{p.name}.{os.getpid()}")
    tmp.write_text(new)
    os.chmod(tmp, 0o600)
    os.replace(tmp, p)
    print("etcd manifest обновлён")
else:
    print("etcd manifest без изменений")
PY
  ETCD_MANIFEST_CHANGED=1
fi

if [ "${ETCD_CERT_REGEN}" -eq 1 ] && [ "${ETCD_MANIFEST_CHANGED}" -eq 0 ]; then
  log "сертификаты etcd обновлены — перезапускаю etcd static pod"
  ctr="$(crictl ps -q --name etcd | head -n1 || true)"
  if [ -n "${ctr}" ]; then crictl stop "${ctr}" >/dev/null 2>&1 || true; fi
fi

log "жду готовности etcd (healthy, 3 started, peer URL ${IP}:2380)..."
ok=0
for _ in $(seq 1 60); do
  if run_etcdctl endpoint health --endpoints=https://127.0.0.1:2379 >/dev/null 2>&1 && etcd_member_ready; then
    ok=1; break
  fi
  sleep 2
done
if [ "${ok}" -ne 1 ]; then
  echo "[migrate-node] ОШИБКА: etcd не стал healthy за 120 с" >&2
  run_etcdctl member list >&2 || true
  exit 1
fi
run_etcdctl member list

# --- 4. kube-apiserver -------------------------------------------------------
API_MANIFEST_CHANGED=0
if grep -q "${LAN_IP}" "${API_MANIFEST}"; then
  log "kube-apiserver: ${LAN_IP} -> ${IP} (advertise-address, аннотация, пробы)"
  python3 - "${API_MANIFEST}" "${LAN_IP}" "${IP}" <<'PY'
import os, pathlib, sys
path, lan, ip = sys.argv[1:4]
p = pathlib.Path(path)
text = p.read_text()
new = text.replace(lan, ip)
if new != text:
    # временный файл ВНЕ /etc/kubernetes/manifests: kubelet читает все файлы
    # каталога манифестов и принял бы *.tmp за под (инцидент на nuc2 20.12.2026)
    tmp = pathlib.Path("/etc/kubernetes") / (f".tmp-{p.name}.{os.getpid()}")
    tmp.write_text(new)
    os.chmod(tmp, 0o600)
    os.replace(tmp, p)
PY
  API_MANIFEST_CHANGED=1
fi
if [ "${API_CERT_REGEN}" -eq 1 ] && [ "${API_MANIFEST_CHANGED}" -eq 0 ]; then
  log "сертификат apiserver обновлён — перезапускаю kube-apiserver static pod"
  ctr="$(crictl ps -q --name kube-apiserver | head -n1 || true)"
  if [ -n "${ctr}" ]; then crictl stop "${ctr}" >/dev/null 2>&1 || true; fi
  sleep 2
fi

log "жду readyz apiserver на https://${IP}:6443 ..."
ok=0
for _ in $(seq 1 90); do
  if [ "$(curl -fsS --cacert /etc/kubernetes/pki/ca.crt "https://${IP}:6443/readyz" 2>/dev/null || true)" = "ok" ]; then
    ok=1; break
  fi
  sleep 2
done
if [ "${ok}" -ne 1 ]; then
  echo "[migrate-node] ОШИБКА: kube-apiserver не ready на ${IP}:6443" >&2
  exit 1
fi

# --- 5. kubelet --------------------------------------------------------------
KUBECTL="kubectl --kubeconfig=/etc/kubernetes/admin.conf"
KUBELET_CONF_CHANGED=0
if grep -q "https://${LAN_IP}:6443" "${KUBELET_CONF}"; then
  log "kubelet.conf: server -> https://${IP}:6443"
  python3 - "${KUBELET_CONF}" "https://${LAN_IP}:6443" "https://${IP}:6443" <<'PY'
import os, pathlib, sys
path, old, new = sys.argv[1:4]
p = pathlib.Path(path)
text = p.read_text()
new_text = text.replace(old, new)
if new_text != text:
    mode = p.stat().st_mode
    tmp = pathlib.Path(str(p) + ".tmp")
    tmp.write_text(new_text)
    os.chmod(tmp, mode)
    os.replace(tmp, p)
PY
  KUBELET_CONF_CHANGED=1
fi
grep -q -- "--node-ip=${IP}" /etc/default/kubelet || {
  echo "[migrate-node] ОШИБКА: в /etc/default/kubelet нет --node-ip=${IP} (запустите nuc-private-net)" >&2
  exit 1
}

node_internal_ip() {
  ${KUBECTL} get node "${HOST}" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}' 2>/dev/null || true
}
node_ready() {
  [ "$(${KUBECTL} get node "${HOST}" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)" = "True" ]
}

if [ "${KUBELET_CONF_CHANGED}" -eq 1 ] || [ "$(node_internal_ip)" != "${IP}" ]; then
  log "перезапускаю kubelet (Node InternalIP -> ${IP})"
  systemctl restart kubelet
fi

log "жду Node ${HOST} Ready с InternalIP ${IP} ..."
ok=0
for _ in $(seq 1 120); do
  if [ "$(node_internal_ip)" = "${IP}" ] && node_ready; then
    ok=1; break
  fi
  sleep 2
done
if [ "${ok}" -ne 1 ]; then
  echo "[migrate-node] ОШИБКА: Node ${HOST} не стал Ready с InternalIP ${IP} (сейчас: $(node_internal_ip))" >&2
  exit 1
fi

# --- 6. CiliumNode / cilium-agent -------------------------------------------
# Cilium agent записывает InternalIP в CiliumNode только при старте (на смену
# Node InternalIP сам не реагирует), поэтому при расхождении перезапускаем
# pod агента на этой ноде (DaemonSet пересоздаст его) и ждём Ready.
ciliumnode_ip() {
  ${KUBECTL} -n kube-system get ciliumnode "${HOST}" -o jsonpath='{.spec.addresses[?(@.type=="InternalIP")].ip}' 2>/dev/null || true
}
ok=0
for _ in $(seq 1 5); do
  [ "$(ciliumnode_ip)" = "${IP}" ] && { ok=1; break; }
  sleep 2
done
if [ "${ok}" -ne 1 ]; then
  log "CiliumNode ${HOST} ещё с InternalIP=$(ciliumnode_ip) — перезапускаю cilium-agent на ${HOST}"
  ${KUBECTL} -n kube-system delete pod -l k8s-app=cilium --field-selector "spec.nodeName=${HOST}" --wait=false >/dev/null
  # Ждём ровно один Running/Ready под агента на ноде (kubectl wait ненадёжен:
  # может зацепить удаляемый старый под/зависнуть — инцидент на nuc3).
  cilium_ready=0
  for _ in $(seq 1 90); do
    if ${KUBECTL} -n kube-system get pods -l k8s-app=cilium --field-selector "spec.nodeName=${HOST}" -o json 2>/dev/null | \
       jq -e '(.items | length) == 1 and (.items[0].status.phase == "Running") and (.items[0].status.containerStatuses | length > 0) and (.items[0].status.containerStatuses | all(.ready == true))' >/dev/null 2>&1; then
      cilium_ready=1; break
    fi
    sleep 2
  done
  if [ "${cilium_ready}" -ne 1 ]; then
    echo "[migrate-node] ОШИБКА: cilium-agent на ${HOST} не стал Ready за 180 с" >&2
    ${KUBECTL} -n kube-system get pods -l k8s-app=cilium --field-selector "spec.nodeName=${HOST}" -o wide >&2 || true
    exit 1
  fi
  for _ in $(seq 1 60); do
    [ "$(ciliumnode_ip)" = "${IP}" ] && { ok=1; break; }
    sleep 2
  done
fi
if [ "${ok}" -ne 1 ]; then
  echo "[migrate-node] ОШИБКА: CiliumNode ${HOST} не обновил InternalIP на ${IP} (сейчас: $(ciliumnode_ip))" >&2
  exit 1
fi
log "CiliumNode ${HOST}: InternalIP=${IP}"

log "ГОТОВО: ${HOST} -> ${IP}; бэкап ${BACKUP}"
log "проверьте: kubectl get nodes -o wide; etcdctl member list; cilium-dbg status; BGP/LB с LAN"

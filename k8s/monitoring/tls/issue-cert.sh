#!/usr/bin/env bash
# issue-cert.sh — выпуск серверного TLS-сертификата для LAN-входов мониторинга
# (grafana.homelab.lan, alertmanager.homelab.lan) от лабораторного CA homelab-ca.
#
# Назначение: TLS для Cilium Gateway в namespace monitoring —
#   * monitoring-gateway (LB-IP 192.168.88.212:443, один Gateway на оба hostname:
#     k8s/monitoring/monitoring-gateway.yaml — grafana.homelab.lan и
#     alertmanager.homelab.lan, сертификаты выбираются по SNI).
#
# Что где лежит:
#   * CA (ключ + сертификат) и выпущенный серверный сертификат с ключом —
#     ВНЕ git: каталог $HOMELAB_CA_DIR (по умолчанию ~/.homelab-ca), права 0700/0600;
#     это тот же CA, что у Keycloak (k8s/keycloak/tls/issue-cert.sh), поэтому
#     CA уже доверен нодам и ноутбукам;
#   * в git попадает только этот скрипт.
#
# Использование:
#   k8s/monitoring/tls/issue-cert.sh                         # grafana.homelab.lan (по умолчанию)
#   k8s/monitoring/tls/issue-cert.sh alertmanager.homelab.lan
#   HOMELAB_CA_DIR=/path k8s/monitoring/tls/issue-cert.sh
#   CERT_DAYS=365 k8s/monitoring/tls/issue-cert.sh  # плановый перевыпуск
#
# Каталог ключей — $CA_DIR/<первая метка DNS-имени> (grafana, alertmanager).
#
# Дальше (см. k8s/monitoring/README.md, «Установка»):
#   kubectl -n monitoring create secret tls grafana-tls \
#     --cert="$HOME/.homelab-ca/grafana/tls.crt" \
#     --key="$HOME/.homelab-ca/grafana/tls.key" \
#     --dry-run=client -o yaml | kubectl apply -f -
#   kubectl -n monitoring create secret tls alertmanager-tls \
#     --cert="$HOME/.homelab-ca/alertmanager/tls.crt" \
#     --key="$HOME/.homelab-ca/alertmanager/tls.key" \
#     --dry-run=client -o yaml | kubectl apply -f -

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CA_DIR="${HOMELAB_CA_DIR:-$HOME/.homelab-ca}"
NAME="${1:-${CERT_NAME:-grafana.homelab.lan}}"
SERVICE="${NAME%%.*}"
OUT_DIR="${CERT_OUT_DIR:-$CA_DIR/$SERVICE}"
DAYS="${CERT_DAYS:-365}"
CA_DAYS="${CA_DAYS:-3650}"
CA_CN="${CA_CN:-homelab-ca}"
CA_CERT="${CA_DIR}/homelab-ca.crt"
CA_KEY="${CA_DIR}/homelab-ca.key"

command -v openssl >/dev/null 2>&1 || { echo "нужен openssl" >&2; exit 1; }

mkdir -p "$CA_DIR" "$OUT_DIR"
chmod 700 "$CA_DIR" "$OUT_DIR"

# 1) CA: создать, если его ещё нет (ключ CA никогда не попадает в git)
if [ ! -f "$CA_CERT" ] || [ ! -f "$CA_KEY" ]; then
  echo "==> CA ${CA_CN} не найден в ${CA_DIR} — выпускаю (ключ вне git)"
  (
    umask 077
    openssl req -x509 -newkey rsa:4096 -nodes \
      -keyout "$CA_KEY" -out "$CA_CERT" -days "$CA_DAYS" \
      -subj "/CN=${CA_CN}" \
      -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
      -addext "keyUsage=critical,keyCertSign,cRLSign"
  )
  chmod 600 "$CA_KEY"
else
  echo "==> CA ${CA_CN} уже есть: ${CA_CERT}"
fi

# 2) серверный сертификат ${NAME} от homelab-ca (365 дней)
(
  umask 077
  openssl req -newkey rsa:2048 -nodes \
    -keyout "$OUT_DIR/tls.key" -out "$OUT_DIR/tls.csr" \
    -subj "/CN=${NAME}"
  openssl x509 -req -in "$OUT_DIR/tls.csr" \
    -CA "$CA_CERT" -CAkey "$CA_KEY" -CAcreateserial \
    -out "$OUT_DIR/tls.crt" -days "$DAYS" \
    -extfile <(printf 'subjectAltName=DNS:%s\nbasicConstraints=CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n' "$NAME")
  rm -f "$OUT_DIR/tls.csr"
)
chmod 600 "$OUT_DIR/tls.key"

echo "==> сертификат выпущен: ${OUT_DIR}/tls.crt (${DAYS} дней, CN=${NAME})"
openssl x509 -in "$OUT_DIR/tls.crt" -noout -subject -issuer -dates
echo "==> ключи вне git: ${CA_KEY}, ${OUT_DIR}/tls.key"

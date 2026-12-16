#!/usr/bin/env bash
# issue-cert.sh — выпуск серверного TLS-сертификата для IdP (sso.homelab.lan)
# от лабораторного CA homelab-ca.
#
# Назначение: TLS для Keycloak (Service LB 192.168.88.211:443) и доверие
# homelab-ca на нодах, ноутбуках и в API-сервере (issuer.certificateAuthority).
# Решение 3 в openspec/changes/oidc-dev-namespaces/design.md.
#
# Что где лежит:
#   * CA (ключ + сертификат) и выпущенный серверный сертификат с ключом —
#     ВНЕ git: каталог $HOMELAB_CA_DIR (по умолчанию ~/.homelab-ca), права 0700/0600;
#   * публичный сертификат CA — в git: k8s/keycloak/tls/homelab-ca.crt
#     (скрипт копирует его сюда сам);
#   * в git попадает только этот скрипт.
#
# Использование:
#   k8s/keycloak/tls/issue-cert.sh              # первый выпуск: создаст CA (если нет) и сертификат
#   HOMELAB_CA_DIR=/path k8s/keycloak/tls/issue-cert.sh
#   CERT_DAYS=365 k8s/keycloak/tls/issue-cert.sh  # плановый перевыпуск (шаг 7.1 tasks.md)
#
# Дальше (см. k8s/keycloak/README.md, «Установка» и «Перевыпуск сертификата»):
#   kubectl -n keycloak create secret tls keycloak-tls \
#     --cert="$HOMELAB_CA_DIR/server/tls.crt" --key="$HOMELAB_CA_DIR/server/tls.key" \
#     --dry-run=client -o yaml | kubectl apply -f -

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CA_DIR="${HOMELAB_CA_DIR:-$HOME/.homelab-ca}"
OUT_DIR="${CERT_OUT_DIR:-$CA_DIR/server}"
NAME="${CERT_NAME:-sso.homelab.lan}"
DAYS="${CERT_DAYS:-365}"
CA_DAYS="${CA_DAYS:-3650}"
CA_CN="${CA_CN:-homelab-ca}"
CA_CERT="${CA_DIR}/homelab-ca.crt"
CA_KEY="${CA_DIR}/homelab-ca.key"
CA_PUBLIC_IN_GIT="${HERE}/homelab-ca.crt"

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

# 2) публичный сертификат CA — в git (рядом со скриптом)
if [ ! -f "$CA_PUBLIC_IN_GIT" ] || ! cmp -s "$CA_CERT" "$CA_PUBLIC_IN_GIT"; then
  install -m 0644 "$CA_CERT" "$CA_PUBLIC_IN_GIT"
  echo "==> публичный CA обновлён: ${CA_PUBLIC_IN_GIT}"
else
  echo "==> публичный CA в git актуален: ${CA_PUBLIC_IN_GIT}"
fi

# 3) серверный сертификат sso.homelab.lan от homelab-ca (365 дней)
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
echo "==> публичный CA в git: ${CA_PUBLIC_IN_GIT}"

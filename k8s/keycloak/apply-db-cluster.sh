#!/usr/bin/env bash
# Применение k8s/keycloak/db-cluster.yaml с подстановкой параметров внешнего S3
# из Secret keycloak/keycloak-db-backup-s3.
#
# ObjectStore.barmancloud.cnpg.io/v1 не поддерживает secretKeyRef для
# destinationPath/endpointURL, поэтому в манифесте — placeholder'ы
# ${DESTINATION_PATH} и ${ENDPOINT_URL}, а значения читаются из Secret
# (ключи DESTINATION_PATH и ENDPOINT_URL). Значения не печатаются и не
# сохраняются на диск: рендер идёт в памяти и передаётся в kubectl apply по stdin.
#
# Использование:
#   k8s/keycloak/apply-db-cluster.sh                # применить
#   k8s/keycloak/apply-db-cluster.sh --dry-run=server
#   k8s/keycloak/apply-db-cluster.sh --dry-run=client
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE="${SCRIPT_DIR}/db-cluster.yaml"
NS="keycloak"
SECRET="keycloak-db-backup-s3"

get_secret_key() {
  local key="$1"
  local value
  value="$(kubectl -n "$NS" get secret "$SECRET" \
    -o jsonpath="{.data.${key}}" 2>/dev/null | base64 -d 2>/dev/null || true)"
  if [ -z "$value" ]; then
    echo "error: Secret ${NS}/${SECRET} не содержит ключа ${key} (или он пуст)" >&2
    exit 1
  fi
  printf '%s' "$value"
}

DESTINATION_PATH="$(get_secret_key DESTINATION_PATH)"
ENDPOINT_URL="$(get_secret_key ENDPOINT_URL)"

if [ ! -f "$TEMPLATE" ]; then
  echo "error: не найден шаблон ${TEMPLATE}" >&2
  exit 1
fi

content="$(cat "$TEMPLATE")"
content="${content//'${DESTINATION_PATH}'/$DESTINATION_PATH}"
content="${content//'${ENDPOINT_URL}'/$ENDPOINT_URL}"

printf '%s\n' "$content" | kubectl apply "$@" -f -
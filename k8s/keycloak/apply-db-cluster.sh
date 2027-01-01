#!/usr/bin/env bash
# Применение ObjectStore + Cluster + ScheduledBackup keycloak-db с подстановкой
# параметров внешнего S3 из Secret keycloak/keycloak-db-backup-s3.
#
# ObjectStore.barmancloud.cnpg.io/v1 не поддерживает secretKeyRef для
# destinationPath/endpointURL, поэтому шаблон k8s/keycloak/db-objectstore.yaml
# содержит placeholder'ы ${DESTINATION_PATH} и ${ENDPOINT_URL}, а значения
# читаются из Secret (ключи DESTINATION_PATH и ENDPOINT_URL). Значения не
# печатаются и не сохраняются на диск: рендер идёт в памяти и передаётся в
# kubectl apply по stdin (ObjectStore → Cluster → ScheduledBackup одним потоком).
#
# db-objectstore.yaml намеренно НЕ входит в include Argo CD Application ключа
# keycloak — иначе `argocd app sync keycloak` применит placeholder'ы в живой
# ObjectStore и сломает архивирование WAL (инцидент 01.01.2027). Cluster и
# ScheduledBackup (k8s/keycloak/db-cluster.yaml) — без placeholder'ов и
# синхронизируются Argo CD как раньше.
#
# Использование:
#   k8s/keycloak/apply-db-cluster.sh                # применить
#   k8s/keycloak/apply-db-cluster.sh --dry-run=server
#   k8s/keycloak/apply-db-cluster.sh --dry-run=client
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OBJECTSTORE_TEMPLATE="${SCRIPT_DIR}/db-objectstore.yaml"
CLUSTER_TEMPLATE="${SCRIPT_DIR}/db-cluster.yaml"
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

for t in "$OBJECTSTORE_TEMPLATE" "$CLUSTER_TEMPLATE"; do
  if [ ! -f "$t" ]; then
    echo "error: не найден шаблон ${t}" >&2
    exit 1
  fi
done

render_objectstore() {
  local content
  content="$(cat "$OBJECTSTORE_TEMPLATE")"
  content="${content//'${DESTINATION_PATH}'/$DESTINATION_PATH}"
  content="${content//'${ENDPOINT_URL}'/$ENDPOINT_URL}"
  printf '%s\n' "$content"
}

render_cluster() {
  cat "$CLUSTER_TEMPLATE"
}

{
  render_objectstore
  printf '\n---\n'
  render_cluster
} | kubectl apply "$@" -f -
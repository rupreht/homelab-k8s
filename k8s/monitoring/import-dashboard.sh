#!/usr/bin/env bash
# Импорт Grafana-дашборда «Network Health (NUC8)» через HTTP API.
#
# Зачем: дашборд хранится как чистый JSON (k8s/monitoring/network-dashboard.json)
# и доставляется в Grafana через POST /api/dashboards/db — без ConfigMap и
# sidecar-провижининга. Это одноразовый/идемпотентный импорт: повторный запуск
# перезаписывает дашборд (overwrite: true).
#
# Использование (из корня репозитория):
#   k8s/monitoring/import-dashboard.sh              # импорт в кластерный Grafana
#   k8s/monitoring/import-dashboard.sh --url https://grafana.homelab.lan  # внешний URL
#
# Требуется admin-пароль Grafana (break-glass; в кластере Grafana за Keycloak
# OIDC, локальный admin — резервный вход). Пароль берётся из секрета
# monitoring/grafana-admin.
set -euo pipefail

dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
json="${dir}/network-dashboard.json"

if [[ ! -f "${json}" ]]; then
  echo "ERROR: ${json} не найден" >&2
  exit 1
fi

# Валидация JSON.
python3 -c "import json,sys; json.load(open('${json}'))" || {
  echo "ERROR: ${json} — невалидный JSON" >&2
  exit 1
}

# URL по умолчанию — кластерный Grafana через port-forward (локально).
url=""
if [[ "${1:-}" == "--url" ]]; then
  url="${2:-}"
fi

# Пароль admin из секрета (break-glass).
pass="$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' 2>/dev/null | base64 -d)"
if [[ -z "${pass}" ]]; then
  echo "ERROR: не удалось получить admin-пароль из секрета monitoring/grafana-admin" >&2
  exit 1
fi

# Если URL не задан — поднимаем port-forward до svc/grafana.
pf_pid=""
if [[ -z "${url}" ]]; then
  url="http://localhost:13000"
  kubectl -n monitoring port-forward svc/grafana 13000:80 >/tmp/grafana-pf-network-import.log 2>&1 &
  pf_pid=$!
  sleep 3
fi

cleanup() {
  if [[ -n "${pf_pid}" ]]; then
    kill "${pf_pid}" 2>/dev/null || true
    wait "${pf_pid}" 2>/dev/null || true
  fi
}
trap cleanup EXIT

# Обёртка для API: {"dashboard": {...}, "overwrite": true, "message": ...}.
payload="$(python3 -c "
import json
d = json.load(open('${json}'))
print(json.dumps({'dashboard': d, 'overwrite': True, 'message': 'import via import-dashboard.sh'}))
")"

resp="$(curl -s -u "admin:${pass}" -X POST "${url}/api/dashboards/db" \
  -H 'Content-Type: application/json' \
  --data "${payload}")"

echo "${resp}" | python3 -c "
import json, sys
d = json.load(sys.stdin)
if d.get('status') == 'success':
    print('OK: дашборд импортирован — uid:', d.get('uid'), ', version:', d.get('version'))
else:
    print('ERROR:', d.get('message'), file=sys.stderr)
    sys.exit(1)
"
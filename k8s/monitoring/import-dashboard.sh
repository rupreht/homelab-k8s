#!/usr/bin/env bash
# Импорт Grafana-дашбордов из k8s/monitoring/ через HTTP API.
#
# Зачем: дашборды хранятся как чистые JSON (`*-dashboard.json` в этом каталоге,
# единственный источник истины) и доставляются в Grafana через
# POST /api/dashboards/db — без ConfigMap и sidecar-провижининга. Импорт
# идемпотентный: повторный запуск перезаписывает дашборды (overwrite: true).
#
# Использование (из корня репозитория):
#   k8s/monitoring/import-dashboard.sh                          # все *-dashboard.json каталога
#   k8s/monitoring/import-dashboard.sh bgp-dashboard.json       # только указанные (имя в каталоге или путь)
#   k8s/monitoring/import-dashboard.sh --url https://grafana.homelab.lan
#
# Требуется admin-пароль Grafana (break-glass; в кластере Grafana за Keycloak
# OIDC, локальный admin — резервный вход). Пароль берётся из секрета
# monitoring/grafana-admin.
set -euo pipefail

dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

url=""
files=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --url)
      url="${2:-}"
      shift 2
      ;;
    -h|--help)
      sed -n '2,15p' "${BASH_SOURCE[0]}"
      exit 0
      ;;
    *)
      if [[ -f "$1" ]]; then
        files+=("$1")
      elif [[ -f "${dir}/$1" ]]; then
        files+=("${dir}/$1")
      else
        echo "ERROR: файл дашборда не найден: $1" >&2
        exit 1
      fi
      shift
      ;;
  esac
done

if [[ ${#files[@]} -eq 0 ]]; then
  shopt -s nullglob
  files=("${dir}"/*-dashboard.json)
  shopt -u nullglob
fi

if [[ ${#files[@]} -eq 0 ]]; then
  echo "ERROR: в ${dir} нет *-dashboard.json" >&2
  exit 1
fi

# Валидация JSON до подъёма port-forward.
for f in "${files[@]}"; do
  python3 -c "import json,sys; json.load(open(sys.argv[1]))" "${f}" || {
    echo "ERROR: ${f} — невалидный JSON" >&2
    exit 1
  }
done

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
  kubectl -n monitoring port-forward svc/grafana 13000:80 >/tmp/grafana-pf-import.log 2>&1 &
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

rc=0
for f in "${files[@]}"; do
  # Обёртка для API: {"dashboard": {...}, "overwrite": true, "message": ...}.
  payload="$(python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
print(json.dumps({'dashboard': d, 'overwrite': True, 'message': 'import via import-dashboard.sh'}))
" "${f}")"

  resp="$(curl -s -u "admin:${pass}" -X POST "${url}/api/dashboards/db" \
    -H 'Content-Type: application/json' \
    --data "${payload}")"

  echo "${resp}" | python3 -c "
import json, sys
name = sys.argv[1]
try:
    d = json.load(sys.stdin)
except Exception as e:
    print(f'ERROR: {name}: некорректный ответ Grafana: {e}', file=sys.stderr)
    sys.exit(1)
if d.get('status') == 'success':
    print(f'OK: дашборд импортирован — uid: {d.get(\"uid\")} , version: {d.get(\"version\")} ({name})')
else:
    print(f'ERROR: {name}: {d.get(\"message\")}', file=sys.stderr)
    sys.exit(1)
" "${f}" || rc=1
done

exit "${rc}"

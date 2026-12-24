#!/usr/bin/env bash
# Генерация ConfigMap hw-monitoring-dashboard из hw-dashboard.json.
#
# Зачем: Grafana-дашборд хранится как чистый JSON (единственный источник
# истины), а в кластер он доставляется через ConfigMap с меткой
# grafana_dashboard=1, который sidecar grafana-sc-dashboard watch'ит и
# провижинит. Чтобы не дублировать ~600 строк JSON вручную в YAML, ConfigMap
# собирается этим скриптом из JSON.
#
# Использование (из корня репозитория):
#   k8s/hw-monitoring/build-dashboard.sh            # создать hw-dashboard.yaml
#   k8s/hw-monitoring/build-dashboard.sh --check    # проверить, что yaml актуален
#
# Скрипт идемпотентен: повторный запуск пересоздаёт тот же файл.
set -euo pipefail

dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
json="${dir}/hw-dashboard.json"
out="${dir}/hw-dashboard.yaml"

if [[ ! -f "${json}" ]]; then
  echo "ERROR: ${json} не найден" >&2
  exit 1
fi

# Валидация JSON перед генерацией.
python3 -c "import json,sys; json.load(open('${json}'))" || {
  echo "ERROR: ${json} — невалидный JSON" >&2
  exit 1
}

render() {
  python3 - "$json" <<'PY'
import json, sys

path = sys.argv[1]
with open(path) as f:
    dash = json.load(f)

# Compact-JSON (без пробелов) — меньше строк в ConfigMap, sidecar его не парсит.
compact = json.dumps(dash, separators=(",", ":"), ensure_ascii=False)

# Ключ ConfigMap = имя файла дашборда (sidecar кладёт его в /tmp/dashboards/<key>).
key = "hw-dashboard.json"

header = f"""# Grafana-дашборд «Hardware Health (NUC8)» — S.M.A.R.T. и температуры нод NUC8.
#
# ВНИМАНИЕ: файл сгенерирован из hw-dashboard.json скриптом build-dashboard.sh.
# Править нужно JSON, затем пересобрать: k8s/hw-monitoring/build-dashboard.sh
#
# Как попадает в Grafana: ConfigMap с меткой `grafana_dashboard: "1"` в
# namespace `monitoring` подхватывается sidecar'ом `grafana-sc-dashboard`
# (kiwigrid/k8s-sidecar) из пода Grafana и провижинится в /tmp/dashboards
# (provider.yaml, path /tmp/dashboards). Тот же механизм, что у штатных
# дашбордов kube-prometheus-stack и Hubble-дашбордов (k8s/cilium).
#
# Дашборд использует datasource-переменную ${{DS_PROMETHEUS}} (тип prometheus,
# uid prometheus → vmselect-metrics), поэтому привязан к VictoriaMetrics.
#
# Применение (идемпотентно):
#   kubectl apply -f k8s/hw-monitoring/hw-dashboard.yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: hw-monitoring-dashboard
  namespace: monitoring
  labels:
    grafana_dashboard: "1"
    app.kubernetes.io/name: smartctl-exporter
    app.kubernetes.io/part-of: homelab
  annotations:
    homelab.io/source: k8s/hw-monitoring/hw-dashboard.json
data:
  {key}: |-
"""

# Отступ 4 пробела для block scalar; compact-JSON — одна строка.
body = "\n".join("    " + line for line in compact.split("\n"))

sys.stdout.write(header + body + "\n")
PY
}

if [[ "${1:-}" == "--check" ]]; then
  if [[ ! -f "${out}" ]]; then
    echo "ERROR: ${out} не существует (запусти build-dashboard.sh)" >&2
    exit 1
  fi
  tmp="$(mktemp)"
  render > "${tmp}"
  if diff -q "${tmp}" "${out}" >/dev/null; then
    echo "OK: ${out} актуален"
    rm -f "${tmp}"
    exit 0
  fi
  echo "ERROR: ${out} устарел — пересобери: k8s/hw-monitoring/build-dashboard.sh" >&2
  rm -f "${tmp}"
  exit 1
fi

render > "${out}"
echo "OK: сгенерирован ${out}"
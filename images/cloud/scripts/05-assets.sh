#!/bin/bash
# 05-assets.sh — helm и Helm-чарты внутрь образа (/opt/offline).
#
# Зачем: Фазы 3 и 7 (Cilium, TopoLVM) ставятся Helm-ом. В закрытом контуре
# `helm repo add/update` невозможен, поэтому чарты лежат в образе tar.gz-файлами,
# а helm установлен локально. Команды установки не меняются, меняется источник:
#   helm upgrade --install cilium /opt/offline/charts/cilium-1.20.5.tgz ...
#
# Откуда файлы: их скачал сборщик (images/cloud/build.sh) и раздаёт по HTTP; размер
# небольшой (~400 КБ чарты + 17 МБ helm), поэтому кладём их в образ.
#
# Читает HTTP_BASE (передаётся из debian-k8s-node.pkr.hcl): базовый URL HTTP-раздачи
# артефактов на сборщике (гость видит его как 10.0.2.2).

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

HTTP_BASE="${HTTP_BASE:-http://10.0.2.2:8321}"
DEST="/opt/offline"
HELM_TGZ="helm-v3.22.1-linux-amd64.tar.gz"
CHARTS="cilium-1.20.5.tgz topolvm-17.4.0.tgz kube-prometheus-stack-96.8.1.tgz opentelemetry-operator-0.132.0.tgz loki-7.7.0.tgz tempo-3.2.2.tgz victoria-metrics-operator-0.69.0.tgz argo-cd-10.20.12.tgz valkey-operator-0.7.0.tgz grafana-operator-5.26.0.tgz plugin-barman-cloud-0.9.0.tgz"

echo "==> [05] helm из локального HTTP-сервера сборщика"
tmpdir="$(mktemp -d)"
trap 'rm -rf "${tmpdir}"' EXIT
curl -fsS "${HTTP_BASE}/${HELM_TGZ}" -o "${tmpdir}/${HELM_TGZ}"
tar -xzf "${tmpdir}/${HELM_TGZ}" -C "${tmpdir}"
install -m 0755 "${tmpdir}/linux-amd64/helm" /usr/local/bin/helm
helm version --short

echo "==> [05] Чарты в ${DEST}/charts"
install -d -m 0755 "${DEST}/charts"
for chart in ${CHARTS}; do
  curl -fsS "${HTTP_BASE}/charts/${chart}" -o "${DEST}/charts/${chart}"
done
ls -la "${DEST}/charts"

echo "==> [05] Пояснение для работы в закрытом контуре"
cat > "${DEST}/README.md" <<'EOF'
# /opt/offline — офлайн-артефакты golden-образа

Содержимое (запекается при сборке, см. images/cloud/README.md):

| Путь | Что это |
|---|---|
| `charts/cilium-1.20.5.tgz` | чарт Cilium 1.20.5 (Фаза 3) |
| `charts/topolvm-17.4.0.tgz` | чарт TopoLVM 17.4.0 / app 0.43.0 (Фаза 7) |
| `charts/kube-prometheus-stack-96.8.1.tgz` | чарт kube-prometheus-stack 96.8.1 / app v0.96.0 (observability) |
| `charts/opentelemetry-operator-0.132.0.tgz` | чарт OpenTelemetry Operator 0.132.0 / app 0.165.0 (observability) |
| `charts/loki-7.7.0.tgz` | чарт Loki 7.7.0 / app 3.6.20 (observability) |
| `charts/tempo-3.2.2.tgz` | чарт Tempo 3.2.2 / app 3.1.2 (observability) |
| `charts/victoria-metrics-operator-0.69.0.tgz` | чарт VictoriaMetrics Operator 0.69.0 / app v0.76.0 (observability, alerting-fault-tolerance) |
| `charts/argo-cd-10.20.12.tgz` | чарт Argo CD 10.20.12 / app v3.6.6, образ 3.6.7 (gitops-argocd) |
| `charts/valkey-operator-0.7.0.tgz` | чарт valkey-operator 0.7.0 / app v0.7.0 (valkey-cache-operator, valkey-ha-standalone-replicas) |
| `charts/grafana-operator-5.26.0.tgz` | чарт Grafana Operator 5.26.0 / app v5.26.0 (grafana-operator) |
| `charts/plugin-barman-cloud-0.9.0.tgz` | чарт CNPG-I плагина Barman Cloud 0.9.0 / app v0.16.0 (keycloak-db-backup-plugin) |
| `README.md` | эта памятка |

Helm-бинарник — `/usr/local/bin/helm` (v3.22.1).
Образы этих чартов уже в containerd (`sudo crictl images`) — сеть не нужна.

## Как ставить чарты без интернета

Репозитория homelab на ноде нет: `values.yaml` и BGP-манифесты скопируйте по
SSH (с рабочей машины из корня репозитория) в `~/k8s/` — см. раздел
«Init k8s → Cilium → TopoLVM» в `images/onprem/README.md`.

```bash
# 1) CRD Gateway API — ДО чарта Cilium (в values включён gatewayAPI.enabled)
kubectl apply --server-side -f /opt/offline/gateway-api/standard-install.yaml

# 2) Cilium (values — из репозитория homelab: k8s/cilium/values.yaml)
helm upgrade --install cilium /opt/offline/charts/cilium-1.20.5.tgz \
  --namespace kube-system -f ~/k8s/cilium/values.yaml

# 3) LB IPAM + BGP + L2-анонсы (манифесты из репозитория: k8s/cilium/*.yaml)
#    L2-анонсы нужны клиентам из той же L2-сети: BGP виден только MikroTik.
kubectl apply -f ~/k8s/cilium/lb-ipam-pool.yaml
kubectl apply -f ~/k8s/cilium/bgp-cluster-config.yaml
kubectl apply -f ~/k8s/cilium/bgp-peer-config.yaml
kubectl apply -f ~/k8s/cilium/bgp-advertisement.yaml
kubectl apply -f ~/k8s/cilium/l2-announcement-policy.yaml

# 4) TopoLVM (thin-pool nuc-vg/topolvm_thinpool уже создан nuc-firstboot)
helm upgrade --install topolvm /opt/offline/charts/topolvm-17.4.0.tgz \
  --namespace topolvm-system --create-namespace \
  -f ~/k8s/storage/topolvm/values.yaml
```

`helm repo add` в закрытом контуре не работает — источник чарта локальный `.tgz`.

Новые образы в закрытый контур попадают через private registry
(см. `k8s/registry/README.md`).
EOF

echo "==> [05] Готово"

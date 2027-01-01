#!/bin/bash
# build.sh — сборка загрузочного ISO для офлайн-установки ноды Kubernetes:
# Debian 13.8 DVD-1 + preseed (автоустановка) + перепаковка xorriso (BIOS+UEFI).
# Packer здесь НЕ используется: это второй, независимый путь установки — образ
# ставится штатным установщиком Debian (ср. images/cloud: golden-образ из
# официального cloud-образа).
#
# Что делает:
#   1) кэширует официальный DVD-1 (пин URL + SHA-256) в ../../cache/iso;
#   2) готовит offline-extras в assets/offline: .deb (containerd/k8s/cri-tools),
#      образы из images/common/images.list (crane pull amd64), helm, чарты
#      Cilium/TopoLVM, CRD Gateway API (standard-install.yaml), шаблон kube-vip
#      (k8s/kube-vip/kube-vip.yaml), манифесты PriorityClass
#      (k8s/priority-classes/*.yaml), values + LB IPAM/BGP-манифесты Cilium
#      (k8s/cilium/) и values TopoLVM (k8s/storage/topolvm/);
#   3) распаковывает ISO, добавляет preseed.cfg/late-command.sh/скрипты,
#      прописывает preseed/file= в isolinux (BIOS) и GRUB (UEFI);
#   4) перепаковывает isohybrid ISO (BIOS + UEFI) через xorriso.
#
# Интернет нужен ТОЛЬКО на этом шаге. Сам носитель ставится в закрытом контуре.
#
# Использование:
#   ./build.sh                       # полная сборка
#   NO_EXTRAS=1 ./build.sh           # только ISO без offline-extras (smoke-тест)
#   SRC_ISO=/path/to.iso ./build.sh  # другой исходный ISO (например, netinst)
#   ROOT_SIZE_MB=20480 ./build.sh         # размер / (20 GiB)
#   CONTAINERD_SIZE_MB=40960 ./build.sh   # размер /var/lib/containerd (40 GiB)
#   LOG_SIZE_MB=10240 ./build.sh          # размер /var/log (10 GiB)
#   MIN_FREE_MB=10240 ./build.sh          # запас VG под thin-pool (влияет на порог диска)
#   MIN_DISK_SIZE_MB=81920 ./build.sh     # порог partman: не-USB диск не меньше (MiB)
#   GATEWAY_API_VERSION=1.6.3 ./build.sh  # версия CRD Gateway API (Cilium 1.20)
# Остаток VG (после этих трёх LV и ~3% резерва) уходит под thin-pool TopoLVM.
#
# Требования: xorriso, crane, helm (для проверки чартов не нужен), curl,
# shasum, python3. Запись на флешку — write-flash.sh (macOS).

set -euo pipefail
cd "$(dirname "$0")"
HERE="$(pwd)"
# Общий кэш репозитория (создаётся при первом запуске): cloud-образ (cloud/),
# офлайн-артефакты и DVD-1 (http/, iso/) — см. images/README.md.
CACHE="${HERE}/../../cache"
mkdir -p "${CACHE}/cloud" "${CACHE}/http"
CACHE="$(cd "${CACHE}" && pwd)"

# --- Исходный образ (Debian 13.8.0 DVD-1) --------------------------------
# Версия файла закреплена (DVD_FILE); SHA-256 берётся из официального
# SHA256SUMS рядом с ISO (не хардкодим — при обновлении зеркала хеш меняется).
# DVD_SHA256 можно задать вручную (offline-пересборка / своё зеркало).
DVD_FILE="debian-13.8.0-amd64-DVD-1.iso"
DVD_DIR_URL="https://mirror.yandex.ru/debian-cd/current/amd64/iso-dvd"
DVD_URL="${DVD_DIR_URL}/${DVD_FILE}"
SHA256SUMS_URL="${DVD_DIR_URL}/SHA256SUMS"
DVD_SHA256="${DVD_SHA256:-}"
SRC_ISO="${SRC_ISO:-${CACHE}/iso/${DVD_FILE}}"

# --- Значения, подставляемые в preseed.cfg/late-command.sh ----------------
# Размеры LV разметки (в «MB» партиционера; фактически ~GiB — см. README).
ROOT_SIZE_MB="${ROOT_SIZE_MB:-20480}"                 # /
CONTAINERD_SIZE_MB="${CONTAINERD_SIZE_MB:-40960}"     # /var/lib/containerd
LOG_SIZE_MB="${LOG_SIZE_MB:-10240}"                   # /var/log
# guided_size для partman-auto-lvm — сумма размеров ВСЕХ LV рецепта, а не только
# корня. Меньше суммы = ошибка small_guided_size; больше/равно свободному месту
# VG = последний LV заберёт всё (use_all). Остаток VG остаётся свободным.
GUIDED_SIZE_MB="$((ROOT_SIZE_MB + CONTAINERD_SIZE_MB + LOG_SIZE_MB))"
# Порог partman/early_command: минимальный размер НЕ-USB диска для установки.
# По умолчанию = сумма всех LV (GUIDED_SIZE_MB) + запас VG под thin-pool TopoLVM
# (MIN_FREE_MB). 71680 + 10240 = 81920 MiB (80 GiB), как в README. Явное
# значение MIN_DISK_SIZE_MB имеет приоритет.
MIN_FREE_MB="${MIN_FREE_MB:-10240}"
MIN_DISK_SIZE_MB="${MIN_DISK_SIZE_MB:-$((GUIDED_SIZE_MB + MIN_FREE_MB))}"
USER_PASSWORD="${USER_PASSWORD:-packer}"
TIMEZONE="${TIMEZONE:-Europe/Moscow}"
NTP_SERVER="${NTP_SERVER:-192.168.88.1}"
K8S_VERSION="${K8S_VERSION:-v1.36.8}"
REGISTRY_HOST="${REGISTRY_HOST:-192.168.88.210:5000}"

# --- Пины сторонних пакетов (совпадают с docs/bootstrap-nodes.md) ---------
CONTAINERD_DEB_URL="https://download.docker.com/linux/debian/dists/trixie/pool/stable/amd64/containerd.io_2.4.2-4~debian.13~trixie_amd64.deb"
K8S_BASE="https://pkgs.k8s.io/core:/stable:/v1.36/deb"
K8S_DEBS=(
  "amd64/kubelet_1.36.8-1.1_amd64.deb"
  "amd64/kubeadm_1.36.8-1.1_amd64.deb"
  "amd64/kubectl_1.36.8-1.1_amd64.deb"
  "amd64/cri-tools_1.36.0-1.1_amd64.deb"
  "amd64/kubernetes-cni_1.9.1-1.1_amd64.deb"
)

# Стандартные пакеты Debian, которых нет на DVD-1: conntrack нужен kubeadm
# preflight (FileExisting-conntrack), libmnl0/libnfnetlink0/
# libnetfilter-conntrack3 — его зависимости. rfkill не бандлим (опционален).
DEBIAN_DEB_BASE="https://deb.debian.org/debian"
DEBIAN_DEBS=(
  "pool/main/c/conntrack-tools/conntrack_1.4.8-2_amd64.deb"
  "pool/main/libn/libnetfilter-conntrack/libnetfilter-conntrack3_1.1.0-1_amd64.deb"
  "pool/main/libn/libnfnetlink/libnfnetlink0_1.0.2-3_amd64.deb"
  "pool/main/libm/libmnl/libmnl0_1.0.5-3_amd64.deb"
)

HELM_TGZ="helm-v3.22.1-linux-amd64.tar.gz"
CHART_CILIUM="https://helm.cilium.io/cilium-1.20.5.tgz"
CHART_TOPOLVM="https://github.com/topolvm/topolvm/releases/download/topolvm-chart-v17.4.0/topolvm-17.4.0.tgz"
# Фича OIDC-доступа (openspec/changes/oidc-dev-namespaces): оператор БД CNPG и
# IdP Keycloak. Версии — из docs/versions.md (чарт + app), не latest.
CHART_CNPG="https://github.com/cloudnative-pg/charts/releases/download/cloudnative-pg-v0.30.0/cloudnative-pg-0.30.0.tgz"
CHART_KEYCLOAKX="https://github.com/codecentric/helm-charts/releases/download/keycloakx-7.4.0/keycloakx-7.4.0.tgz"
# TLS Let's Encrypt (DNS-01 через Cloudflare) для публичного входа
# (openspec/changes/public-gateway-keycloak). Версия — из docs/versions.md.
CHART_CERT_MANAGER="https://charts.jetstack.io/charts/cert-manager-v1.21.3.tgz"
# Фича централизованной наблюдаемости (openspec/changes/centralized-observability):
# метрики/алерты/Grafana, OTel Operator, логи Loki и трейсы Tempo. Версии — из
# docs/versions.md (чарт + app), не latest.
CHART_KUBE_PROMETHEUS_STACK="https://github.com/prometheus-community/helm-charts/releases/download/kube-prometheus-stack-96.8.1/kube-prometheus-stack-96.8.1.tgz"
CHART_OTEL_OPERATOR="https://github.com/open-telemetry/opentelemetry-helm-charts/releases/download/opentelemetry-operator-0.132.0/opentelemetry-operator-0.132.0.tgz"
CHART_LOKI="https://github.com/grafana/helm-charts/releases/download/helm-loki-7.7.0/loki-7.7.0.tgz"
CHART_TEMPO="https://github.com/grafana-community/helm-charts/releases/download/tempo-3.2.2/tempo-3.2.2.tgz"
# Замена Prometheus на VictoriaMetrics (openspec/changes/alerting-fault-tolerance):
# оператор VictoriaMetrics (CRD VMCluster/VMAgent/VMAlert). Версия — из docs/versions.md.
CHART_VICTORIA_METRICS_OPERATOR="https://github.com/VictoriaMetrics/helm-charts/releases/download/victoria-metrics-operator-0.69.0/victoria-metrics-operator-0.69.0.tgz"
# GitOps-контур (openspec/changes/gitops-argocd): Argo CD — чарт argo-cd
# 10.20.12 / app v3.6.6 (образ argocd в values — v3.6.7, security-патч).
# Версия — из docs/versions.md, не latest.
CHART_ARGOCD="https://github.com/argoproj/argo-helm/releases/download/argo-cd-10.20.12/argo-cd-10.20.12.tgz"
# Самообслуживание Valkey (openspec/changes/valkey-cache-operator,
# valkey-ha-standalone-replicas): оператор hyperspike/valkey-operator — чарт
# 0.7.0 / app v0.7.0 (standalone replicas + operator failover, без Sentinel).
# Версия — из docs/versions.md, не latest.
CHART_VALKEY_OPERATOR="https://github.com/hyperspike/valkey-operator/releases/download/v0.7.0/valkey-operator-0.7.0.tgz"
# Grafana Operator (openspec/changes/grafana-operator): Grafana, datasource'ы и
# дашборды через CRD Grafana/GrafanaDatasource/GrafanaDashboard. Чарт 5.26.0 /
# app v5.26.0 (совместим с Grafana 13+). Версия — из docs/versions.md.
CHART_GRAFANA_OPERATOR="https://github.com/grafana/helm-charts/releases/download/grafana-operator-5.26.0/grafana-operator-5.26.0.tgz"
# CNPG-I плагин Barman Cloud (openspec/changes/keycloak-db-backup-plugin):
# бэкапы keycloak-db через плагин вместо deprecated spec.backup.barmanObjectStore.
# Чарт 0.9.0 / app v0.16.0. Версия — из docs/versions.md, не latest.
CHART_PLUGIN_BARMAN_CLOUD="https://github.com/cloudnative-pg/charts/releases/download/plugin-barman-cloud-v0.9.0/plugin-barman-cloud-0.9.0.tgz"

# Gateway API CRD для Cilium Gateway API (k8s/gateway-api, k8s/cilium).
# Cilium 1.20.5 поддерживает Gateway API v1.6.3 — версию не поднимать без
# проверки support matrix (docs.cilium.io/en/v1.20/network/servicemesh/gateway-api).
# Берём standard-install.yaml: один файл со всеми CRD стандартного канала,
# применяется на ноде без сети: kubectl apply --server-side -f ...
GATEWAY_API_VERSION="${GATEWAY_API_VERSION:-1.6.3}"
GWAPI_FILE="standard-install.yaml"

# --- Пути ------------------------------------------------------------------
BUILD="${HERE}/build"
ISO_DIR="${BUILD}/iso"
OUT="${HERE}/output/debian-13.8.0-amd64-DVD-1-preseed.iso"
ASSETS="${HERE}/assets/offline"
NO_EXTRAS="${NO_EXTRAS:-0}"
# extras всегда встраиваются в ISO (/offline): GPT Debian isohybrid нестандартный
# (партиция с LBA 0), sgdisk его не правит, поэтому второй раздел на флешке не
# создаётся — достаточно одного `dd` ISO.
USE_CACHE="${USE_CACHE:-1}"   # брать образы/чарты из ../../cache/http, если есть

say()  { printf '==> %s\n' "$*"; }
die()  { printf 'ОШИБКА: %s\n' "$*" >&2; exit 1; }
require() { command -v "$1" >/dev/null 2>&1 || die "нужен инструмент '$1'"; }
sanitize() { printf '%s' "$1" | sed -E 's|[/:@]|_|g'; }

# Подстановка @TOKEN@ во входном файле: substitute_tokens <src> <dst>
substitute_tokens() {
  python3 - "$1" "$2" <<'PY'
import os, sys
src, dst = sys.argv[1], sys.argv[2]
tokens = {
    "@ROOT_SIZE_MB@": os.environ["ROOT_SIZE_MB"],
    "@CONTAINERD_SIZE_MB@": os.environ["CONTAINERD_SIZE_MB"],
    "@LOG_SIZE_MB@": os.environ["LOG_SIZE_MB"],
    "@GUIDED_SIZE_MB@": os.environ["GUIDED_SIZE_MB"],
    "@MIN_DISK_SIZE_MB@": os.environ["MIN_DISK_SIZE_MB"],
    "@USER_PASSWORD@": os.environ["USER_PASSWORD"],
    "@TIMEZONE@": os.environ["TIMEZONE"],
    "@NTP_SERVER@": os.environ["NTP_SERVER"],
    "@K8S_VERSION@": os.environ["K8S_VERSION"],
    "@REGISTRY_HOST@": os.environ["REGISTRY_HOST"],
}
data = open(src, encoding="utf-8").read()
for k, v in tokens.items():
    data = data.replace(k, v)
open(dst, "w", encoding="utf-8").write(data)
PY
}
export ROOT_SIZE_MB CONTAINERD_SIZE_MB LOG_SIZE_MB GUIDED_SIZE_MB \
       MIN_DISK_SIZE_MB USER_PASSWORD TIMEZONE NTP_SERVER K8S_VERSION \
       REGISTRY_HOST

for t in xorriso python3 curl shasum; do require "$t"; done

# --- 1. Исходный ISO (с докачкой при обрыве) ------------------------------
DEFAULT_ISO="${CACHE}/iso/${DVD_FILE}"

# SHA-256 берём из официального SHA256SUMS (или из DVD_SHA256, если задан).
get_dvd_sha() {
  if [ -n "${DVD_SHA256}" ]; then printf '%s' "${DVD_SHA256}"; return 0; fi
  local sums sha
  sums="$(curl -fsSL --retry 5 --retry-delay 5 --retry-all-errors "${SHA256SUMS_URL}")" || return 1
  sha="$(printf '%s\n' "${sums}" | awk -v f="${DVD_FILE}" '$2==f{print $1; exit}')"
  [ -n "${sha}" ] || return 1
  printf '%s' "${sha}"
}

verify_dvd() {  # verify_dvd <sha> <file>
  echo "$1  $2" | shasum -a 256 -c - >/dev/null 2>&1
}

download_dvd() {  # -C - продолжает с места обрыва; --retry переживает сетевые сбои
  curl -fL -C - --retry 8 --retry-delay 5 --retry-all-errors \
       -o "${SRC_ISO}" "${DVD_URL}"
}

if [ "${SRC_ISO}" != "${DEFAULT_ISO}" ]; then
  [ -f "${SRC_ISO}" ] || die "нет SRC_ISO: ${SRC_ISO}"
  say "ПРЕДУПРЕЖДЕНИЕ: SRC_ISO задан вручную (${SRC_ISO}) — SHA-256 не проверяется"
else
  mkdir -p "$(dirname "${SRC_ISO}")"
  SUM="$(get_dvd_sha)" || die "не удалось получить SHA-256 из ${SHA256SUMS_URL} (задайте DVD_SHA256=...)"
  say "SHA-256 ${DVD_FILE} из SHA256SUMS: ${SUM}"
  if [ ! -f "${SRC_ISO}" ]; then
    say "скачиваю ${DVD_FILE} (~3.7 GiB); при обрыве повторный запуск докачает"
    download_dvd || die "загрузка не удалась (повторный запуск продолжит с места обрыва)"
  fi
  if ! verify_dvd "${SUM}" "${SRC_ISO}"; then
    say "файл неполный/повреждён — продолжаю загрузку (-C -)"
    download_dvd || true
    if ! verify_dvd "${SUM}" "${SRC_ISO}"; then
      say "докачка не помогла — качаю заново с нуля"
      rm -f "${SRC_ISO}"
      download_dvd || die "повторная загрузка не удалась"
      verify_dvd "${SUM}" "${SRC_ISO}" \
        || die "SHA-256 не совпал: образ битый или 'current' указывает на другой файл (задайте DVD_SHA256=... или обновите DVD_FILE)"
    fi
  fi
  say "SHA-256 исходного DVD-1 совпал"
fi

# --- 2. Offline-extras ----------------------------------------------------
if [ "${NO_EXTRAS}" = "1" ]; then
  say "NO_EXTRAS=1: extras не готовятся (smoke-тест ISO)"
else
  require crane
  mkdir -p "${ASSETS}/debs" "${ASSETS}/images" "${ASSETS}/helm" \
           "${ASSETS}/charts" "${ASSETS}/gateway-api" "${ASSETS}/kube-vip" \
           "${ASSETS}/priority-classes" "${ASSETS}/cilium" "${ASSETS}/topolvm"

  say "пакеты .deb (containerd.io, Kubernetes ${K8S_VERSION}, conntrack) — кэш/скачивание"
  fetch_deb() {  # fetch_deb <url> <dest_dir>; полный файл -> кэш, иначе докачка
    local url="$1" dir="$2" out="$2/$(basename "$1")"
    if [ -s "${out}" ]; then
      echo "    (кэш) $(basename "${out}")"
      return 0
    fi
    echo "    скачиваю $(basename "${out}")"
    # Атомарно: качаем в .part и переименовываем, чтобы недокачанный файл не
    # считался кэшем при следующем запуске.
    curl -fL -C - --retry 8 --retry-delay 5 --retry-all-errors \
         -o "${out}.part" "${url}" || { rm -f "${out}.part"; die "не скачался ${url}"; }
    mv -f "${out}.part" "${out}"
    [ -s "${out}" ] || die "пустой файл после загрузки: ${url}"
  }
  fetch_deb "${CONTAINERD_DEB_URL}" "${ASSETS}/debs"
  for f in "${K8S_DEBS[@]}"; do
    fetch_deb "${K8S_BASE}/${f}" "${ASSETS}/debs"
  done
  for f in "${DEBIAN_DEBS[@]}"; do
    fetch_deb "${DEBIAN_DEB_BASE}/${f}" "${ASSETS}/debs"
  done

  say "helm ${HELM_TGZ}"
  [ -f "${ASSETS}/helm/${HELM_TGZ}" ] || \
    curl -fL -o "${ASSETS}/helm/${HELM_TGZ}" "https://get.helm.sh/${HELM_TGZ}"

  say "чарты Cilium/TopoLVM/CNPG/Keycloak/cert-manager/observability/argo-cd/valkey-operator/grafana-operator/plugin-barman-cloud"
  [ -f "${ASSETS}/charts/cilium-1.20.5.tgz" ] || \
    curl -fL -o "${ASSETS}/charts/cilium-1.20.5.tgz" "${CHART_CILIUM}"
  [ -f "${ASSETS}/charts/topolvm-17.4.0.tgz" ] || \
    curl -fL -o "${ASSETS}/charts/topolvm-17.4.0.tgz" "${CHART_TOPOLVM}"
  [ -f "${ASSETS}/charts/cloudnative-pg-0.30.0.tgz" ] || \
    curl -fL -o "${ASSETS}/charts/cloudnative-pg-0.30.0.tgz" "${CHART_CNPG}"
  [ -f "${ASSETS}/charts/keycloakx-7.4.0.tgz" ] || \
    curl -fL -o "${ASSETS}/charts/keycloakx-7.4.0.tgz" "${CHART_KEYCLOAKX}"
  [ -f "${ASSETS}/charts/cert-manager-v1.21.3.tgz" ] || \
    curl -fL -o "${ASSETS}/charts/cert-manager-v1.21.3.tgz" "${CHART_CERT_MANAGER}"
  [ -f "${ASSETS}/charts/kube-prometheus-stack-96.8.1.tgz" ] || \
    curl -fL -o "${ASSETS}/charts/kube-prometheus-stack-96.8.1.tgz" "${CHART_KUBE_PROMETHEUS_STACK}"
  [ -f "${ASSETS}/charts/opentelemetry-operator-0.132.0.tgz" ] || \
    curl -fL -o "${ASSETS}/charts/opentelemetry-operator-0.132.0.tgz" "${CHART_OTEL_OPERATOR}"
  [ -f "${ASSETS}/charts/loki-7.7.0.tgz" ] || \
    curl -fL -o "${ASSETS}/charts/loki-7.7.0.tgz" "${CHART_LOKI}"
  [ -f "${ASSETS}/charts/tempo-3.2.2.tgz" ] || \
    curl -fL -o "${ASSETS}/charts/tempo-3.2.2.tgz" "${CHART_TEMPO}"
  [ -f "${ASSETS}/charts/victoria-metrics-operator-0.69.0.tgz" ] || \
    curl -fL -o "${ASSETS}/charts/victoria-metrics-operator-0.69.0.tgz" "${CHART_VICTORIA_METRICS_OPERATOR}"
  [ -f "${ASSETS}/charts/argo-cd-10.20.12.tgz" ] || \
    curl -fL -o "${ASSETS}/charts/argo-cd-10.20.12.tgz" "${CHART_ARGOCD}"
  [ -f "${ASSETS}/charts/valkey-operator-0.7.0.tgz" ] || \
    curl -fL -o "${ASSETS}/charts/valkey-operator-0.7.0.tgz" "${CHART_VALKEY_OPERATOR}"
  [ -f "${ASSETS}/charts/grafana-operator-5.26.0.tgz" ] || \
    curl -fL -o "${ASSETS}/charts/grafana-operator-5.26.0.tgz" "${CHART_GRAFANA_OPERATOR}"
  [ -f "${ASSETS}/charts/plugin-barman-cloud-0.9.0.tgz" ] || \
    curl -fL -o "${ASSETS}/charts/plugin-barman-cloud-0.9.0.tgz" "${CHART_PLUGIN_BARMAN_CLOUD}"

  say "Gateway API CRD v${GATEWAY_API_VERSION} (${GWAPI_FILE})"
  [ -f "${ASSETS}/gateway-api/${GWAPI_FILE}" ] || \
    curl -fL -o "${ASSETS}/gateway-api/${GWAPI_FILE}" \
      "https://github.com/kubernetes-sigs/gateway-api/releases/download/v${GATEWAY_API_VERSION}/${GWAPI_FILE}"

  # Шаблон kube-vip: интерфейс vip_interface подставляет nuc-kube-vip уже на
  # ноде (по default route), поэтому в extras кладём файл без изменений.
  say "манифест kube-vip (k8s/kube-vip/kube-vip.yaml)"
  cp -f "${HERE}/../../k8s/kube-vip/kube-vip.yaml" "${ASSETS}/kube-vip/kube-vip.yaml"

  # Манифесты PriorityClass + ограничений high-priority (k8s/priority-classes).
  # На ноде их применяет nuc-priority-classes после kubeadm init (late-command.sh).
  say "манифесты priority-classes (k8s/priority-classes/*.yaml)"
  cp -f "${HERE}/../../k8s/priority-classes/"*.yaml "${ASSETS}/priority-classes/"

  # Helm values и LB IPAM/BGP-манифесты Cilium. На ноде nuc-stack ставит
  # CRD Gateway API -> Cilium из локального чарта -> LB IPAM/BGP -> L2-анонсы
  # (late-command.sh).
  say "values и LB IPAM/BGP/L2-манифесты cilium (k8s/cilium)"
  cp -f "${HERE}/../../k8s/cilium/values.yaml" "${ASSETS}/cilium/"
  for f in lb-ipam-pool.yaml bgp-cluster-config.yaml bgp-peer-config.yaml \
           bgp-advertisement.yaml l2-announcement-policy.yaml; do
    cp -f "${HERE}/../../k8s/cilium/${f}" "${ASSETS}/cilium/"
  done

  # Helm values TopoLVM: чарт ставится nuc-stack после Cilium.
  say "values topolvm (k8s/storage/topolvm/values.yaml)"
  cp -f "${HERE}/../../k8s/storage/topolvm/values.yaml" "${ASSETS}/topolvm/"

  say "образы из images.list (crane pull --platform linux/amd64)"
  while IFS= read -r line; do
    ref="$(printf '%s' "${line%%#*}" | tr -d '[:space:]')"
    [ -n "${ref}" ] || continue
    tar="${ASSETS}/images/$(sanitize "${ref}").tar"
    if [ -f "${tar}" ]; then
      echo "    (кэш) ${ref}"
      continue
    fi
    if [ "${USE_CACHE}" = "1" ] && [ -f "${CACHE}/http/images/$(sanitize "${ref}").tar" ]; then
      echo "    (cache/http) ${ref}"
      cp -f "${CACHE}/http/images/$(sanitize "${ref}").tar" "${tar}"
      continue
    fi
    pull_ref="${ref}"
    case "${ref}" in
      *@sha256:*)
        pull_ref="${ref%@*}"
        pinned="${ref#*@}"
        actual="$(crane digest "${pull_ref}")"
        [ "${actual}" = "${pinned}" ] || die "${pull_ref} -> ${actual}, в images.list пин ${pinned}"
        ;;
    esac
    echo "    crane pull ${pull_ref}"
    crane pull --platform linux/amd64 "${pull_ref}" "${tar}"
  done < "${HERE}/../common/images.list"
  cp -f "${HERE}/../common/images.list" "${ASSETS}/images.list"
  say "extras: $(du -sh "${ASSETS}" | awk '{print $1}') в ${ASSETS}"
fi

# --- 3. Распаковка ISO ----------------------------------------------------
rm -rf "${BUILD}"
mkdir -p "${ISO_DIR}" "${HERE}/output"
say "распаковываю $(basename "${SRC_ISO}")"
xorriso -osirrox on -indev "${SRC_ISO}" -extract / "${ISO_DIR}" >/dev/null
chmod -R u+w "${ISO_DIR}"

# --- 3b. Встраивание offline-extras в ISO ---------------------------------
# Extras всегда внутри ISO (/offline): второй раздел флешки не нужен, достаточно
# одного `dd` (GPT Debian isohybrid с партицией от LBA 0 sgdisk не правит).
if [ "${NO_EXTRAS}" != "1" ]; then
  [ -d "${ASSETS}" ] || die "нет ${ASSETS} (соберите без NO_EXTRAS=1)"
  say "встраиваю extras в ISO: /offline ($(du -sh "${ASSETS}" | awk '{print $1}'))"
  rm -rf "${ISO_DIR}/offline"
  mkdir -p "${ISO_DIR}/offline"
  cp -a "${ASSETS}/." "${ISO_DIR}/offline/"
fi

# --- 4. Preseed и скрипты в дерево ISO ------------------------------------
say "добавляю preseed.cfg, late-command.sh и скрипты"
mkdir -p "${ISO_DIR}/preseed/scripts"
substitute_tokens "${HERE}/preseed.cfg"          "${ISO_DIR}/preseed/preseed.cfg"
substitute_tokens "${HERE}/late-command.sh"      "${ISO_DIR}/preseed/late-command.sh"
substitute_tokens "${HERE}/firstboot-import.sh"  "${ISO_DIR}/preseed/scripts/firstboot-import.sh"
# nuc-setup.sh — общий скрипт обеих сборок (создаёт /usr/local/sbin/nuc-setup:
# hostname/IP при первом SSH-входе).
cp -f "${HERE}/../common/nuc-setup.sh" "${ISO_DIR}/preseed/scripts/nuc-setup.sh"
# firstboot-storage.sh — первый старт preseed-варианта: thin-pool в VG nuc-vg
# (VG и три LV уже созданы установщиком через LVM).
cp -f "${HERE}/firstboot-storage.sh" "${ISO_DIR}/preseed/scripts/firstboot-storage.sh"
cp -f "${HERE}/kube-vip-setup.sh" "${ISO_DIR}/preseed/scripts/kube-vip-setup.sh"
cp -f "${HERE}/priority-classes-setup.sh" "${ISO_DIR}/preseed/scripts/priority-classes-setup.sh"
cp -f "${HERE}/node-bootstrap.sh" "${ISO_DIR}/preseed/scripts/node-bootstrap.sh"
cp -f "${HERE}/stack-setup.sh" "${ISO_DIR}/preseed/scripts/stack-setup.sh"
cp -f "${HERE}/wifi-setup.sh" "${ISO_DIR}/preseed/scripts/wifi-setup.sh"
cp -f "${HERE}/private-net-setup.sh" "${ISO_DIR}/preseed/scripts/private-net-setup.sh"
chmod 0755 "${ISO_DIR}/preseed/late-command.sh" "${ISO_DIR}/preseed/scripts/"*.sh

# --- 5. Правка загрузочных конфигов (BIOS isolinux + UEFI GRUB) -----------
say "прописываю preseed/file= в isolinux и GRUB"
python3 - "${ISO_DIR}" <<'PY'
import os, re, sys
root = sys.argv[1]
P = "preseed/file=/cdrom/preseed/preseed.cfg"

# BIOS: isolinux — preseed во ВСЕ обычные install/automated пункты
# (gtk/txt/dark/ad*), кроме expert/rescue/speech. Так неважно, какой пункт
# выбран по умолчанию — установка всё равно идёт с preseed.
import glob
for path in glob.glob(os.path.join(root, "isolinux", "*.cfg")):
    out = []
    for line in open(path, encoding="utf-8"):
        m = re.match(r'^(\s*)append\s+(.*)$', line)
        if m:
            rest = m.group(2)
            skip = ("preseed/file" in rest or "priority=low" in rest or
                    "rescue" in rest or "speakup.synth" in rest)
            if "initrd=/install.amd/" in rest and not skip:
                args = P if "auto=true" in rest else "auto=true priority=critical " + P
                line = f"{m.group(1)}append {args} {rest}".rstrip() + "\n"
        out.append(line)
    open(path, "w", encoding="utf-8").write("".join(out))

# Speech-пункты: в netinst DVD есть `timeout 300` + `ontimeout ... speakup.synth=soft`
# — через 30 с меню САМО запускало speech-установку (и висло на «No sound card»).
# Отключаем таймаут/ontimeout, чтобы не перехватывать обычный авто-старт.
for name in ("spk.cfg", "spkgtk.cfg"):
    path = os.path.join(root, "isolinux", name)
    if not os.path.exists(path):
        continue
    out = []
    for line in open(path, encoding="utf-8"):
        if re.match(r'^\s*(timeout\s+300|ontimeout\s+)', line):
            line = "# " + line
        out.append(line)
    open(path, "w", encoding="utf-8").write("".join(out))

# BIOS: включаем авто-старт меню (timeout 0 = ждать вечно)
ic = os.path.join(root, "isolinux/isolinux.cfg")
s = open(ic, encoding="utf-8").read()
s = re.sub(r'(?m)^timeout\s+0\s*$', 'timeout 100', s, count=1)
open(ic, "w", encoding="utf-8").write(s)

# UEFI: GRUB boot/grub/grub.cfg
gc = os.path.join(root, "boot/grub/grub.cfg")
s = open(gc, encoding="utf-8").read()
if "set timeout=" not in s:
    s = "set timeout=10\nset default=0\n\n" + s
pat = re.compile(
    r'(^[ \t]*linux[ \t]+/install\.amd/vmlinuz)([^\n]*)'
    r'(\n[ \t]*initrd[ \t]+/install\.amd/(?:gtk/)?initrd\.gz)', re.M)
def repl(m):
    mid = m.group(2)
    if "preseed/file" in mid or "priority=low" in mid or "rescue" in mid:
        return m.group(0)
    args = P if "auto=true" in mid else "auto=true priority=critical " + P
    return m.group(1) + " " + args + mid + m.group(3)
s, n = pat.subn(repl, s)
open(gc, "w", encoding="utf-8").write(s)
print(f"GRUB: прописано preseed в {n} меню-записях")
PY

# --- 6. MBR-шаблон и перепаковка isohybrid ISO ---------------------------
# isohdpfx.bin — ТОЛЬКО 432 байта boot-кода (без MBR-таблицы исходного ISO,
# иначе xorriso перенесёт чужую таблицу разделов и получится пересечение MBR/GPT).
dd if="${SRC_ISO}" of="${BUILD}/isohdpfx.bin" bs=432 count=1 2>/dev/null
VOLID="$(xorriso -indev "${SRC_ISO}" -pvd_info 2>/dev/null | awk -F': *' '/Volume Id/{print $2; exit}')"
[ -n "${VOLID}" ] || VOLID="Debian 13.8.0 amd64 1"
say "volume id: ${VOLID}"
say "перепаковываю ISO (BIOS + UEFI)"
xorriso -as mkisofs -r -J -joliet-long -cache-inodes -V "${VOLID}" \
  -o "${OUT}" \
  -isohybrid-mbr "${BUILD}/isohdpfx.bin" \
  -c isolinux/boot.cat \
  -b isolinux/isolinux.bin \
  -no-emul-boot -boot-load-size 4 -boot-info-table \
  -eltorito-alt-boot \
  -e boot/grub/efi.img \
  -no-emul-boot \
  -isohybrid-gpt-basdat \
  "${ISO_DIR}" >/dev/null

# --- 7. Проверка и отчёт --------------------------------------------------
say "El Torito (BIOS + UEFI):"
xorriso -indev "${OUT}" -report_el_torito as_mkisofs 2>/dev/null | sed 's/^/    /'
say "preseed в образе:"
xorriso -indev "${OUT}" -find /preseed -exec lsdl 2>/dev/null | sed 's/^/    /'
echo
ls -lh "${OUT}"
echo "SHA-256:"; shasum -a 256 "${OUT}"
say "готово. Запись на флешку: DISK=/dev/diskN ./write-flash.sh"



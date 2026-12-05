#!/bin/bash
# build.sh — подготовка офлайн-артефактов и запуск `packer build`.
#
# Почему обёртка, а не только шаблон:
#   1) в Packer HCL нет env()/path.home, поэтому путь к cloud-образу передаётся
#      через PKR_VAR_image_url (стандартный механизм переменных окружения);
#   2) образ кэшируется в packer_cache/: QEMU берёт файловую блокировку, а файлы
#      в ~/Downloads на macOS держит FileProvider (падает с «Failed to lock byte
#      100»);
#   3) образы контейнеров, helm и чарты скачиваются ЗДЕСЬ, на хосте, и раздаются
#      гостю локальным HTTP-сервером (10.0.2.2:<http_port>). Внутри гостя DNS
#      QEMU user-mode сети (slirp, 10.0.2.3) нестабилен при долгой сборке, а
#      pull внутри TCG ещё и медленный; при диске 6 GiB нельзя и складывать все
#      тарболы в ВМ.
#
# Требования: packer, qemu (OVMF не нужен: сборка в BIOS), crane, xorriso
# (для cd_files — seed cloud-init), curl, shasum, python3 (HTTP-сервер).
#
# Использование:
#   packer/build.sh                          # закреплённый cloud-образ
#   PKR_VAR_image_url=/path/image.qcow2 packer/build.sh
#   packer/build.sh -var accelerator=kvm -var disk_size=8192M
#
# Артефакты кэшируются в packer_cache/ (в .gitignore) и переиспользуются.

set -euo pipefail
cd "$(dirname "$0")"

# Закреплённый билд cloud-образа Debian 13 (genericcloud, amd64).
# «latest» не используем: URL плавающий, а образ должен быть воспроизводим.
IMAGE_URL="https://cloud.debian.org/images/cloud/trixie/20261130-2678/debian-13-genericcloud-amd64-20261130-2678.qcow2"
IMAGE_SHA256="9f9426098bc304df13ad8e5009529264f99f2ea5a3c9f0fda9759f74d25ee5a0"
IMAGE_FILE="debian-13-genericcloud-amd64.qcow2"

HELM_TGZ="helm-v3.22.1-linux-amd64.tar.gz"
HELM_SHA256="896cf63684a42a723d61c980369d6e588330927deb13676ca0d85006dd6da0ea"
HTTP_PORT="${HTTP_PORT:-8321}"

OFFLINE="packer_cache/http"
IMG_DIR="${OFFLINE}/images"
CHART_DIR="${OFFLINE}/charts"

require() { command -v "$1" >/dev/null 2>&1 || { echo "ОШИБКА: нужен $1 ($2)" >&2; exit 1; }; }
require packer "brew install packer"
require crane "brew install crane"
require xorriso "brew install xorriso (нужен Packer-у для cd_files)"

mkdir -p "${IMG_DIR}" "${CHART_DIR}" packer_cache

# --- 1. Cloud-образ ------------------------------------------------------
if [ -z "${PKR_VAR_image_url:-}" ]; then
  if [ ! -f "packer_cache/${IMAGE_FILE}" ]; then
    echo "==> скачиваю cloud-образ ${IMAGE_FILE}"
    curl -fsSL -o "packer_cache/${IMAGE_FILE}" "${IMAGE_URL}"
  fi
  echo "${IMAGE_SHA256}  packer_cache/${IMAGE_FILE}" | shasum -a 256 -c -
  PKR_VAR_image_url="file://$(cd packer_cache && pwd)/${IMAGE_FILE}"
fi
export PKR_VAR_image_url

# --- 2. helm для ноды (linux-amd64) -------------------------------------
if [ ! -f "${OFFLINE}/${HELM_TGZ}" ]; then
  echo "==> скачиваю ${HELM_TGZ}"
  curl -fsSL -o "${OFFLINE}/${HELM_TGZ}" "https://get.helm.sh/${HELM_TGZ}"
fi
echo "${HELM_SHA256}  ${OFFLINE}/${HELM_TGZ}" | shasum -a 256 -c -

# --- 3. Helm-чарты -------------------------------------------------------
fetch_chart() {
  local url="$1" out="${CHART_DIR}/$(basename "$1")"
  if [ ! -f "${out}" ]; then
    echo "==> скачиваю чарт $(basename "${out}")"
    curl -fsSL -o "${out}" "${url}"
  fi
}
fetch_chart "https://helm.cilium.io/cilium-1.20.5.tgz"
fetch_chart "https://github.com/topolvm/topolvm/releases/download/topolvm-chart-v17.4.0/topolvm-17.4.0.tgz"

# --- 4. Образы контейнеров (amd64) --------------------------------------
# Имя тарбола — санитизированная ссылка; scripts/04-images.sh считает его так же.
sanitize() { printf '%s' "$1" | sed -E 's|[/:@]|_|g'; }

echo "==> образы из images.list"
while IFS= read -r line; do
  ref="$(printf '%s' "${line%%#*}" | tr -d '[:space:]')"
  [ -n "${ref}" ] || continue
  tar="${IMG_DIR}/$(sanitize "${ref}").tar"
  # containerd при импорте docker-archive присваивает имя только «tagged»-ссылкам
  # (repo:tag); ссылку с digest docker-правило нормализует и тег теряется, из-за
  # чего образ остаётся безымянным. Поэтому тянем по тегу, но СНАЧАЛА сверяем
  # digest с пином — тег не должен «уехать». Алиасы с полными digest-ссылками
  # создаёт scripts/04-images.sh уже в госте.
  pull_ref="${ref}"
  case "${ref}" in
    *@sha256:*)
      pull_ref="${ref%@*}"
      pinned="${ref#*@}"
      actual="$(crane digest "${pull_ref}")"
      if [ "${actual}" != "${pinned}" ]; then
        echo "ОШИБКА: ${pull_ref} указывает на ${actual}, а в images.list пин ${pinned}" >&2
        exit 1
      fi
      ;;
  esac
  if [ -f "${tar}" ]; then
    echo "    (кэш) ${ref}"
    continue
  fi
  echo "    crane pull ${pull_ref}"
  crane pull --platform linux/amd64 "${pull_ref}" "${tar}"
done < images.list

cp -f images.list "${OFFLINE}/images.list"

# --- 5. /etc/hosts для apt ----------------------------------------------
# apt остаётся единственным шагом, которому нужен DNS в гостя. Чтобы slirp не
# подводил, резолвим имена репозиториев на хосте и отдаём гостю готовые строки
# (99-cleanup.sh их удаляет — в образе они не остаются).
: > "${OFFLINE}/hosts.extra"
for host in deb.debian.org security.debian.org download.docker.com pkgs.k8s.io; do
  ip="$(dscacheutil -q host -a name "${host}" 2>/dev/null | awk '/ip_address/ {print $2; exit}')"
  if [ -n "${ip}" ]; then
    printf '%s\t%s\n' "${ip}" "${host}" >> "${OFFLINE}/hosts.extra"
  fi
done
echo "==> hosts.extra:"; sed 's/^/    /' "${OFFLINE}/hosts.extra"

# --- 6. Локальный HTTP-сервер с артефактами -----------------------------
echo "==> офлайн-артефакты: $(du -sh "${OFFLINE}" | awk '{print $1}')"
echo "==> HTTP-сервер для гостя: 0.0.0.0:${HTTP_PORT} (гость: 10.0.2.2:${HTTP_PORT})"
python3 -m http.server "${HTTP_PORT}" --bind 0.0.0.0 --directory "${OFFLINE}" >/tmp/packer-http.log 2>&1 &
HTTP_PID=$!
trap 'kill "${HTTP_PID}" 2>/dev/null || true' EXIT
sleep 1
curl -fsS "http://127.0.0.1:${HTTP_PORT}/images.list" >/dev/null || { echo "ОШИБКА: HTTP-сервер не отвечает" >&2; exit 1; }

echo "==> image_url: ${PKR_VAR_image_url}"
packer build -var "http_port=${HTTP_PORT}" "$@" .

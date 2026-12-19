#!/bin/bash
# images/cloud/build.sh — подготовка офлайн-артефактов и запуск `packer build`.
#
# Почему обёртка, а не только шаблон:
#   1) в Packer HCL нет env()/path.home, поэтому путь к cloud-образу передаётся
#      через PKR_VAR_image_url (стандартный механизм переменных окружения);
#   2) образ кэшируется в общем кэше репозитория (../../cache/cloud): QEMU берёт
#      файловую блокировку, а файлы в ~/Downloads на macOS держит FileProvider
#      (падает с «Failed to lock byte 100»);
#   3) образы контейнеров, helm и чарты скачиваются ЗДЕСЬ, на хосте, и раздаются
#      гостю локальным HTTP-сервером (10.0.2.2:<http_port>) из ../../cache/http —
#      тот же кэш использует images/onprem. Внутри гостя DNS QEMU user-mode сети
#      (slirp, 10.0.2.3) нестабилен при долгой сборке, а pull внутри TCG ещё и
#      медленный; при диске 6 GiB нельзя и складывать все тарболы в ВМ.
#
# Требования: packer, qemu (OVMF не нужен: сборка в BIOS), crane, xorriso
# (для cd_files — seed cloud-init), curl, shasum, python3 (HTTP-сервер и правка GPT).
# Для уменьшения raw-образа (по умолчанию): e2fsprogs (keg-only!) —
#   brew install e2fsprogs
#
# Использование (из любого каталога):
#   images/cloud/build.sh                    # закреплённый cloud-образ + сжатие
#   SSH_AUTHORIZED_KEYS_FILE=~/.ssh/id_ed25519.pub images/cloud/build.sh
#   PKR_VAR_image_url=/path/image.qcow2 images/cloud/build.sh
#   images/cloud/build.sh -var accelerator=kvm -var disk_size=8192M
#   PACKER_SHRINK=0 images/cloud/build.sh    # не уменьшать образ
#   PACKER_SKIP_BUILD=1 images/cloud/build.sh  # только уменьшить готовый output/*.raw
#
# SSH-ключи: сборщик запекает публичные ключи из SSH_AUTHORIZED_KEYS_FILE
# (по умолчанию ~/.ssh/id_ed25519.pub) в seed cloud-init — образ остаётся
# доступным по ключу там, где нет метаданных (локальная VM, тест образа). В
# OpenStack ключ приходит и штатным путём через keypair (--key-name).
# Приватный ключ никуда не копируется: в .staging/ попадает только .pub.
#
# Кэш — общий для обеих сборок: ../../cache/{cloud,http} (в .gitignore).

set -euo pipefail
cd "$(dirname "$0")"
HERE="$(pwd)"
# Общий кэш репозитория (создаётся при первом запуске): qcow2 (cloud/),
# офлайн-артефакты и DVD-1 (http/, iso/) — см. images/README.md.
CACHE="${HERE}/../../cache"
mkdir -p "${CACHE}/cloud" "${CACHE}/http"
CACHE="$(cd "${CACHE}" && pwd)"

# Закреплённый билд cloud-образа Debian 13 (genericcloud, amd64).
# «latest» не используем: URL плавающий, а образ должен быть воспроизводим.
IMAGE_URL="https://cloud.debian.org/images/cloud/trixie/20261130-2678/debian-13-genericcloud-amd64-20261130-2678.qcow2"
IMAGE_SHA256="9f9426098bc304df13ad8e5009529264f99f2ea5a3c9f0fda9759f74d25ee5a0"
IMAGE_FILE="debian-13-genericcloud-amd64.qcow2"

HELM_TGZ="helm-v3.22.1-linux-amd64.tar.gz"
HELM_SHA256="896cf63684a42a723d61c980369d6e588330927deb13676ca0d85006dd6da0ea"
HTTP_PORT="${HTTP_PORT:-8321}"

OFFLINE="${CACHE}/http"
IMG_DIR="${OFFLINE}/images"
CHART_DIR="${OFFLINE}/charts"
# Каталог Packer-кэша — общий `cache/cloud`, чтобы Packer не создавал свой
# кэш рядом с шаблоном.
export PACKER_CACHE_DIR="${CACHE}/cloud"

# --- Уменьшение raw-образа (по умолчанию включено) -----------------------
# qemu-билдер создаёт raw-диск виртуальным размером disk_size (6 GiB), хотя
# внутри root-партиции занято ~4 GiB. При загрузке в Glance/гипервизор образ
# передаётся ВЕСЬ виртуальный размер, поэтому образ сжимаем: ext4 →
# resize2fs -M (+запас), файл обрезаем, backup-GPT переносим в новый конец
# (sgdisk -e). При первом старте nuc-firstboot всё равно растянет корень под
# реальный диск (scripts/06-firstboot.sh), поэтому компактный образ полностью
# рабочий.
#
# Управление:
#   PACKER_SHRINK=0        отключить уменьшение (оставить полный размер);
#   SHRINK_HEADROOM_MB     запас свободного места в корне (по умолчанию 256);
#   PACKER_SKIP_BUILD=1    не собирать, только уменьшить готовый артефакт;
#   PACKER_RAW=<path>      путь к raw-образу (если vm_name менялся через -var).
SHRINK="${PACKER_SHRINK:-1}"
SHRINK_HEADROOM_MB="${SHRINK_HEADROOM_MB:-256}"
RAW_PATH="${PACKER_RAW:-output/debian-13.8-k8s-node.raw}"

# Инструмент: сначала $PATH, затем keg-only каталоги (macOS e2fsprogs в .../sbin).
find_tool() {
  local name="$1"; shift
  local p
  if p="$(command -v "${name}" 2>/dev/null)"; then printf '%s' "${p}"; return 0; fi
  for p in "$@"; do
    if [ -x "${p}/${name}" ]; then printf '%s' "${p}/${name}"; return 0; fi
  done
  return 1
}

# Округление вверх до кратного unit.
align_up() { echo $(( (( $1 + $2 - 1) / $2) * $2 )); }

shrink_raw_image() {
  local raw="$1"
  if [ ! -f "${raw}" ]; then echo "ОШИБКА: нет файла образа ${raw}" >&2; return 1; fi

  local e2prefix e2sbin=""
  e2prefix="$(brew --prefix e2fsprogs 2>/dev/null || true)"
  if [ -n "${e2prefix}" ]; then e2sbin="${e2prefix}/sbin"; fi
  local E2FSCK RESIZE2FS DUMPE2FS
  E2FSCK="$(find_tool e2fsck "${e2sbin}" || true)"
  RESIZE2FS="$(find_tool resize2fs "${e2sbin}" || true)"
  DUMPE2FS="$(find_tool dumpe2fs "${e2sbin}" || true)"
  if [ -z "${E2FSCK}" ] || [ -z "${RESIZE2FS}" ] || [ -z "${DUMPE2FS}" ]; then
    echo "ПРЕДУПРЕЖДЕНИЕ: не найдены e2fsprogs — образ НЕ уменьшен." >&2
    echo "  Установите: brew install e2fsprogs   (keg-only, бинарники в .../sbin)" >&2
    echo "  Образ остаётся полного размера и рабочим." >&2
    return 0
  fi

  echo "==> уменьшение образа: ${raw}"
  local before_size
  before_size="$(stat -f%z "${raw}" 2>/dev/null || stat -c%s "${raw}")"

  # Геометрия GPT + ext4. root-партиция (Linux root x86-64) обязана быть последней,
  # иначе обрезка файла задела бы партиции после неё.
  local geometry
  geometry="$(python3 - "${raw}" <<'PY'
import struct, sys, uuid
path = sys.argv[1]
ROOT_TYPE = uuid.UUID('4f68bce3-e8cd-4db1-96e7-fbcaf984b709')
with open(path, 'rb') as f:
    f.seek(512)
    hdr = f.read(92)
    if hdr[:8] != b'EFI PART':
        sys.exit('not GPT')
    entries_lba = struct.unpack_from('<Q', hdr, 72)[0]
    num = struct.unpack_from('<I', hdr, 80)[0]
    esz = struct.unpack_from('<I', hdr, 84)[0]
    f.seek(entries_lba * 512)
    data = f.read(num * esz)
parts = []
for i in range(num):
    e = data[i*esz:(i+1)*esz]
    if e[:16] == b'\x00' * 16:
        continue
    t = uuid.UUID(bytes_le=e[:16])
    first, last = struct.unpack_from('<QQ', e, 32)
    pu = uuid.UUID(bytes_le=e[16:32])
    parts.append((i + 1, t, first, last, pu))
root = None
for p in parts:
    if p[1] == ROOT_TYPE:
        root = p; break
if root is None:
    root = max(parts, key=lambda p: p[3] - p[2])
idx, t, first, last, pu = root
if last != max(p[3] for p in parts):
    sys.exit('root-партиция не последняя — обрезка невозможна')
with open(path, 'rb') as f:
    f.seek(first * 512 + 1024)
    sb = f.read(1024)
    if struct.unpack_from('<H', sb, 56)[0] != 0xEF53:
        sys.exit('root-партиция не ext4')
    log_block = struct.unpack_from('<I', sb, 24)[0]
    blocks = struct.unpack_from('<I', sb, 4)[0] | (struct.unpack_from('<I', sb, 0x150)[0] << 32)
    free = struct.unpack_from('<I', sb, 12)[0] | (struct.unpack_from('<I', sb, 0x158)[0] << 32)
print(f'ROOT_IDX={idx}')
print(f'ROOT_START={first}')
print(f'ROOT_END={last}')
print(f'ROOT_TYPE={t}')
print(f'ROOT_PARTUUID={pu}')
print(f'FS_BLOCK_SIZE={1024 << log_block}')
print(f'FS_BLOCKS={blocks}')
print(f'FS_FREE={free}')
PY
)" || { echo "ОШИБКА: не удалось разобрать GPT/ext4 в ${raw}" >&2; return 1; }
  eval "${geometry}"

  local headroom_blocks=$(( SHRINK_HEADROOM_MB * 1024 * 1024 / FS_BLOCK_SIZE ))
  local est_blocks=$(( FS_BLOCKS - FS_FREE + headroom_blocks ))
  local est_bytes=$(( est_blocks * FS_BLOCK_SIZE ))
  if [ "${est_bytes}" -ge "${before_size}" ]; then
    echo "==> образ уже компактный (≈$(( est_bytes / 1048576 )) MiB) — пропускаю"
    return 0
  fi
  # Извлекаем root-партицию в отдельный файл: на macOS нет loop-устройств,
  # resize2fs работает с файлом-образом ФС.
  local tmp
  tmp="$(mktemp "${raw}.shrink.XXXXXX")"
  local part_off=$(( ROOT_START * 512 ))
  if [ $(( part_off % 1048576 )) -eq 0 ]; then
    dd if="${raw}" of="${tmp}" bs=1048576 skip=$(( part_off / 1048576 )) 2>/dev/null
  else
    dd if="${raw}" of="${tmp}" bs=512 skip="${ROOT_START}" 2>/dev/null
  fi

  # Сжимаем ФС до минимума, затем растягиваем до «минимум + запас».
  local rc=0
  "${E2FSCK}" -f -y "${tmp}" >/dev/null 2>&1 || rc=$?
  if [ "${rc}" -gt 1 ]; then echo "ОШИБКА: e2fsck rc=${rc}" >&2; rm -f "${tmp}"; return 1; fi
  if ! "${RESIZE2FS}" -M "${tmp}" >/dev/null 2>&1; then
    echo "ОШИБКА: resize2fs -M не удался" >&2; rm -f "${tmp}"; return 1
  fi
  local min_blocks
  min_blocks="$("${DUMPE2FS}" -h "${tmp}" | awk '/Block count:/ {print $3}')"
  local target_blocks=$(( min_blocks + headroom_blocks ))
  if [ "${target_blocks}" -gt "${FS_BLOCKS}" ]; then target_blocks="${FS_BLOCKS}"; fi
  if ! "${RESIZE2FS}" "${tmp}" "${target_blocks}" >/dev/null 2>&1; then
    echo "ОШИБКА: resize2fs до ${target_blocks} блоков не удался" >&2; rm -f "${tmp}"; return 1
  fi
  "${E2FSCK}" -f -y "${tmp}" >/dev/null 2>&1 || true

  local new_blocks fs_bytes
  new_blocks="$("${DUMPE2FS}" -h "${tmp}" | awk '/Block count:/ {print $3}')"
  fs_bytes=$(( new_blocks * FS_BLOCK_SIZE ))

  # Новая геометрия: размер ФС округляем вверх до 1 MiB (выравнивание партиции),
  # плюс 33 сектора backup-GPT в конце файла.
  local fs_sectors aligned_sectors new_end new_total new_bytes
  fs_sectors=$(( (fs_bytes + 511) / 512 ))
  aligned_sectors="$(align_up "${fs_sectors}" 2048)"
  new_end=$(( ROOT_START + aligned_sectors - 1 ))
  new_total=$(( new_end + 34 ))
  new_bytes=$(( new_total * 512 ))
  if [ "${new_bytes}" -ge "${before_size}" ]; then
    echo "==> ужать не удалось (resize2fs не двигает данные): $(( before_size / 1048576 )) MiB → $(( new_bytes / 1048576 )) MiB. Пропускаю."
    rm -f "${tmp}"; return 0
  fi
  truncate -s "${fs_bytes}" "${tmp}"

  # Пишем ужатую ФС обратно в образ на место root-партиции.
  if [ $(( part_off % 1048576 )) -eq 0 ]; then
    dd if="${tmp}" of="${raw}" bs=1048576 seek=$(( part_off / 1048576 )) conv=notrunc 2>/dev/null
  else
    dd if="${tmp}" of="${raw}" bs=512 seek="${ROOT_START}" conv=notrunc 2>/dev/null
  fi
  rm -f "${tmp}"

  # Обрезаем файл и переписываем GPT. sgdisk/gdisk не умеют уменьшать диск (main
  # header помнит старый размер), поэтому правим GPT сами на Python: обновляем
  # last_lba root, пересчитываем CRC, пишем primary+backup и protective MBR.
  truncate -s "${new_bytes}" "${raw}"
  python3 - "${raw}" "${ROOT_IDX}" "${new_end}" <<'PY'
import struct, sys, zlib
path, root_idx, new_end = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
with open(path, 'r+b') as f:
    total = f.seek(0, 2) // 512
    f.seek(0); mbr = bytearray(f.read(512))
    f.seek(512); hdr = bytearray(f.read(92))
    if hdr[:8] != b'EFI PART':
        sys.exit('not GPT')
    first_usable = struct.unpack_from('<Q', hdr, 40)[0]
    disk_guid = bytes(hdr[56:72])
    ent_lba = struct.unpack_from('<Q', hdr, 72)[0]
    num = struct.unpack_from('<I', hdr, 80)[0]
    esz = struct.unpack_from('<I', hdr, 84)[0]
    f.seek(ent_lba * 512); entries = bytearray(f.read(num * esz))
    struct.pack_into('<Q', entries, (root_idx - 1) * esz + 40, new_end)
    entries_crc = zlib.crc32(bytes(entries)) & 0xffffffff
    last_usable = total - 34
    def make_header(my_lba, alt_lba, pe_lba):
        h = bytearray(92)
        h[0:8] = b'EFI PART'
        struct.pack_into('<I', h, 8, 0x00010000)
        struct.pack_into('<I', h, 12, 92)
        struct.pack_into('<Q', h, 24, my_lba)
        struct.pack_into('<Q', h, 32, alt_lba)
        struct.pack_into('<Q', h, 40, first_usable)
        struct.pack_into('<Q', h, 48, last_usable)
        h[56:72] = disk_guid
        struct.pack_into('<Q', h, 72, pe_lba)
        struct.pack_into('<I', h, 80, num)
        struct.pack_into('<I', h, 84, esz)
        struct.pack_into('<I', h, 88, entries_crc)
        struct.pack_into('<I', h, 16, zlib.crc32(bytes(h)) & 0xffffffff)
        return h
    # protective MBR: сохраняем загрузочный код (0..445), чиним размер 0xEE-записи
    for i in range(4):
        mbr[446 + i*16:446 + (i+1)*16] = b'\x00' * 16
    mbr[450] = 0xEE
    struct.pack_into('<I', mbr, 454, 1)
    struct.pack_into('<I', mbr, 458, min(0xffffffff, total - 1))
    struct.pack_into('<H', mbr, 510, 0xaa55)
    f.seek(0); f.write(mbr)
    f.seek(2 * 512); f.write(entries)
    f.seek(512); f.write(make_header(1, total - 1, 2))
    f.seek((total - 33) * 512); f.write(entries)
    f.seek((total - 1) * 512); f.write(make_header(total - 1, 1, total - 33))
print('GPT rewritten: total=%d sectors, root end=%d' % (total, new_end))
PY

  echo "==> проверка GPT:"
  local vrc=0
  python3 - "${raw}" <<'PY' || vrc=$?
import struct, sys, zlib, uuid
path = sys.argv[1]
with open(path, 'rb') as f:
    f.seek(0); mbr = f.read(512)
    f.seek(512); h = f.read(92)
    total = f.seek(0, 2) // 512
    pe = struct.unpack_from('<Q', h, 72)[0]
    num = struct.unpack_from('<I', h, 80)[0]
    esz = struct.unpack_from('<I', h, 84)[0]
    f.seek(pe * 512); ent = f.read(num * esz)
    f.seek((total - 1) * 512); bh = f.read(92)
ok = True
if h[:8] != b'EFI PART': print('primary header BAD'); ok = False
hcopy = bytearray(h); struct.pack_into('<I', hcopy, 16, 0)
if (zlib.crc32(bytes(hcopy)) & 0xffffffff) != struct.unpack_from('<I', h, 16)[0]:
    print('primary CRC BAD'); ok = False
if bh[:8] != b'EFI PART': print('backup header BAD'); ok = False
print('sectors=%d  MBR 0xEE size=%d  first_usable=%d  last_usable=%d' % (
    total, struct.unpack_from('<I', mbr, 458)[0],
    struct.unpack_from('<Q', h, 40)[0], struct.unpack_from('<Q', h, 48)[0]))
for i in range(num):
    e = ent[i*esz:(i+1)*esz]
    if e[:16] == b'\x00' * 16:
        continue
    t = uuid.UUID(bytes_le=e[:16])
    first, last = struct.unpack_from('<QQ', e, 32)
    print('  p%d type=%s start=%d end=%d' % (i + 1, t, first, last))
    if last > struct.unpack_from('<Q', h, 48)[0]:
        print('  ОШИБКА: p%d выходит за last_usable' % (i + 1)); ok = False
print('GPT OK' if ok else 'GPT BROKEN')
sys.exit(0 if ok else 1)
PY
  if [ "${vrc}" -ne 0 ]; then echo "ОШИБКА: GPT после уменьшения некорректна" >&2; return 1; fi

  local after_size
  after_size="$(stat -f%z "${raw}" 2>/dev/null || stat -c%s "${raw}")"
  echo "==> размер образа: $(( before_size / 1048576 )) MiB → $(( after_size / 1048576 )) MiB"
  qemu-img info "${raw}" || true
  echo "==> SHA-256:"
  shasum -a 256 "${raw}" || true
}

# --- Только уменьшить готовый образ, без пересборки ----------------------
if [ "${PACKER_SKIP_BUILD:-0}" = "1" ]; then
  echo "==> PACKER_SKIP_BUILD=1: только уменьшение ${RAW_PATH}"
  if [ "${SHRINK}" = "1" ]; then shrink_raw_image "${RAW_PATH}"; exit $?; fi
  echo "==> уменьшение отключено (PACKER_SHRINK=0) — нечего делать"; exit 0
fi

require() { command -v "$1" >/dev/null 2>&1 || { echo "ОШИБКА: нужен $1 ($2)" >&2; exit 1; }; }
require packer "brew install packer"
require crane "brew install crane"
require xorriso "brew install xorriso (нужен Packer-у для cd_files)"

mkdir -p "${IMG_DIR}" "${CHART_DIR}" "${CACHE}/cloud"

# --- 1. Cloud-образ ------------------------------------------------------
if [ -z "${PKR_VAR_image_url:-}" ]; then
  if [ ! -f "${CACHE}/cloud/${IMAGE_FILE}" ]; then
    echo "==> скачиваю cloud-образ ${IMAGE_FILE}"
    curl -fsSL -o "${CACHE}/cloud/${IMAGE_FILE}" "${IMAGE_URL}"
  fi
  echo "${IMAGE_SHA256}  ${CACHE}/cloud/${IMAGE_FILE}" | shasum -a 256 -c -
  PKR_VAR_image_url="file://${CACHE}/cloud/${IMAGE_FILE}"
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
# Фича OIDC-доступа (openspec/changes/oidc-dev-namespaces): оператор БД CNPG и
# IdP Keycloak (чарт + app — docs/versions.md, не latest).
fetch_chart "https://github.com/cloudnative-pg/charts/releases/download/cloudnative-pg-v0.30.0/cloudnative-pg-0.30.0.tgz"
fetch_chart "https://github.com/codecentric/helm-charts/releases/download/keycloakx-7.4.0/keycloakx-7.4.0.tgz"
# Фича централизованной наблюдаемости (openspec/changes/centralized-observability):
# kube-prometheus-stack, OTel Operator, Loki и Tempo (чарт + app — docs/versions.md).
fetch_chart "https://github.com/prometheus-community/helm-charts/releases/download/kube-prometheus-stack-96.8.1/kube-prometheus-stack-96.8.1.tgz"
fetch_chart "https://github.com/open-telemetry/opentelemetry-helm-charts/releases/download/opentelemetry-operator-0.132.0/opentelemetry-operator-0.132.0.tgz"
fetch_chart "https://github.com/grafana/helm-charts/releases/download/helm-loki-7.7.0/loki-7.7.0.tgz"
fetch_chart "https://github.com/grafana-community/helm-charts/releases/download/tempo-3.2.2/tempo-3.2.2.tgz"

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
done < "${HERE}/../common/images.list"

cp -f "${HERE}/../common/images.list" "${OFFLINE}/images.list"

# --- 5. /etc/hosts для apt ----------------------------------------------
# apt остаётся единственным шагом, которому нужен DNS в гостя. Чтобы slirp не
# подводил, резолвим имена репозиториев на хосте и отдаём гостю готовые строки
# (99-cleanup.sh их удаляет — в образе они не остаются). mirror.yandex.ru —
# зеркало из /etc/apt/sources.list (scripts/01-base.sh).
: > "${OFFLINE}/hosts.extra"
for host in mirror.yandex.ru download.docker.com pkgs.k8s.io; do
  ip="$(dscacheutil -q host -a name "${host}" 2>/dev/null | awk '/ip_address/ {print $2; exit}')"
  if [ -n "${ip}" ]; then
    printf '%s\t%s\n' "${ip}" "${host}" >> "${OFFLINE}/hosts.extra"
  fi
done
echo "==> hosts.extra:"; sed 's/^/    /' "${OFFLINE}/hosts.extra"

# --- 6. Seed cloud-init с личными SSH-ключами ----------------------------
# В user-data (шаблон http-cloud-init/user-data) между маркерами
# __SSH_KEYS_BEGIN__/__SSH_KEYS_END__ подставляются публичные ключи из
# SSH_AUTHORIZED_KEYS_FILE (по умолчанию ~/.ssh/id_ed25519.pub). Если ключей нет,
# маркеры и блок вырезаются: образ собирается с placeholder-паролем, как раньше.
# Рендер — в .staging/cloud-init (в .gitignore), чтобы личные ключи не попадали
# в git; Packer получает каталог через -var cloud_init_dir.
STAGING="${HERE}/.staging/cloud-init"
KEYS_FILE="${SSH_AUTHORIZED_KEYS_FILE:-${HOME}/.ssh/id_ed25519.pub}"

echo "==> seed cloud-init: ${STAGING}"
mkdir -p "${STAGING}"
cp -f "${HERE}/http-cloud-init/meta-data" "${STAGING}/meta-data"

if [ ! -f "${KEYS_FILE}" ]; then
  echo "ПРЕДУПРЕЖДЕНИЕ: нет файла ключей ${KEYS_FILE} — образ собирается без личных SSH-ключей" >&2
  echo "  вход останется по placeholder-паролю; свой ключ можно передать в OpenStack через --key-name" >&2
fi

python3 - "${HERE}/http-cloud-init/user-data" "${STAGING}/user-data" "${KEYS_FILE}" <<'PY'
import re, sys

src, dst, keys_path = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(src, encoding='utf-8').read()

keys = []
try:
    for line in open(keys_path, encoding='utf-8'):
        line = line.strip()
        if line.startswith(('ssh-', 'ecdsa-', 'sk-')):
            keys.append(line)
except FileNotFoundError:
    pass

block = ''
if keys:
    block = '    ssh_authorized_keys:\n' + '\n'.join('      - "%s"' % k for k in keys) + '\n'

pattern = re.compile(r'^[ \t]*# __SSH_KEYS_BEGIN__\n.*?^[ \t]*# __SSH_KEYS_END__\n', re.S | re.M)
if not pattern.search(text):
    sys.exit('ОШИБКА: в user-data нет маркеров __SSH_KEYS_BEGIN__/__SSH_KEYS_END__')
text = pattern.sub(block, text)
open(dst, 'w', encoding='utf-8').write(text)

print('    ключей в user-data: %d' % len(keys))
try:
    import yaml
except ImportError:
    yaml = None
if yaml is not None:
    doc = yaml.safe_load(text)
    got = (doc.get('users') or [{}])[0].get('ssh_authorized_keys') or []
    if len(got) != len(keys):
        sys.exit('ОШИБКА: YAML содержит %d ключ(ей), ожидалось %d' % (len(got), len(keys)))
    print('    YAML OK, ssh_authorized_keys: %d' % len(got))
PY

# --- 7. Локальный HTTP-сервер с артефактами -----------------------------
echo "==> офлайн-артефакты: $(du -sh "${OFFLINE}" | awk '{print $1}')"
echo "==> HTTP-сервер для гостя: 0.0.0.0:${HTTP_PORT} (гость: 10.0.2.2:${HTTP_PORT})"
python3 -m http.server "${HTTP_PORT}" --bind 0.0.0.0 --directory "${OFFLINE}" >/tmp/packer-http.log 2>&1 &
HTTP_PID=$!
trap 'kill "${HTTP_PID}" 2>/dev/null || true' EXIT
sleep 1
curl -fsS "http://127.0.0.1:${HTTP_PORT}/images.list" >/dev/null || { echo "ОШИБКА: HTTP-сервер не отвечает" >&2; exit 1; }

echo "==> image_url: ${PKR_VAR_image_url}"
# cloud_init_dir по умолчанию указывает на отрендеренный seed; если пользователь
# передал свой в "$@", второй -var не добавляем (Packer не принимает повторное
# объявление одной переменной).
SEED_ARG="-var cloud_init_dir=.staging/cloud-init"
if printf '%s\n' "$@" | grep -q 'cloud_init_dir'; then SEED_ARG=""; fi
# shellcheck disable=SC2086  # намеренное разбиение на аргументы
packer build -var "http_port=${HTTP_PORT}" ${SEED_ARG} "$@" .

# --- 8. Уменьшение raw-образа (перед загрузкой образа в облако) ----------
# Даже пустой виртуальный хвост передаётся целиком, поэтому ужимаем образ.
if [ "${SHRINK}" = "1" ]; then
  shrink_raw_image "${RAW_PATH}"
else
  echo "==> уменьшение отключено (PACKER_SHRINK=0): ${RAW_PATH} остаётся полного размера"
fi

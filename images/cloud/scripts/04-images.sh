#!/bin/bash
# 04-images.sh — импорт запечённых образов в containerd (офлайн-старт кластера).
#
# Откуда образы: они скачаны НА СБОРЩИКЕ (images/cloud/build.sh → crane pull
# --platform linux/amd64) и раздаются локальным HTTP-сервером сборщика
# (гость видит его как 10.0.2.2:<порт>). Каждый тарбол скачивается потоком
# прямо в `ctr images import` и на диск не сохраняется: при сборке диск всего
# 6 GiB, и хранить 2.7 ГБ тарболов рядом с распакованными образами нельзя.
#
# Почему не `crictl pull` в гостя: DNS QEMU user-mode сети (slirp, 10.0.2.3) не
# переживает долгую сборку (lookup ... i/o timeout), а pull внутри TCG ещё и
# медленный.
#
# Имена тарболов — санитизированные ссылки (как в build.sh: / : @ → _).
# В конце — проверка: все образы из images.list и все образы, которые kubeadm
# ожидает для control-plane, должны быть в containerd, иначе kubeadm init в
# закрытом контуре упадёт на ImagePullBackOff.
#
# Читает HTTP_BASE (передаётся из debian-k8s-node.pkr.hcl): базовый URL HTTP-раздачи
# артефактов на сборщике (гость видит его как 10.0.2.2).

set -euo pipefail

HTTP_BASE="${HTTP_BASE:-http://10.0.2.2:8321}"
LIST="/tmp/images.list"

echo "==> [04] Проверки"
systemctl is-active --quiet containerd || { echo "ОШИБКА: containerd не запущен" >&2; exit 1; }
curl -fsS "${HTTP_BASE}/images.list" -o "${LIST}" || { echo "ОШИБКА: нет ${HTTP_BASE}/images.list" >&2; exit 1; }
df -h / | sed -n '1,2p'

sanitize() { printf '%s' "$1" | sed -E 's|[/:@]|_|g'; }

echo "==> [04] Импорт образов в containerd (namespace k8s.io)"
while IFS= read -r line; do
  ref="$(printf '%s' "${line%%#*}" | tr -d '[:space:]')"
  [ -n "${ref}" ] || continue
  tarname="$(sanitize "${ref}").tar"
  echo "--> ${ref}"
  curl -fsS "${HTTP_BASE}/images/${tarname}" | ctr -n k8s.io images import -
done < "${LIST}"

echo "==> [04] Алиасы digest-ссылок"
# containerd при импорте docker-archive присваивает имя только «tagged»-ссылкам
# (repo:tag): если в RepoTags есть digest, docker-правило отбрасывает тег и образ
# остаётся безымянным. Поэтому сборщик тянет по тегу (сверив digest с пином),
# а здесь создаём имена, по которым образ реально ищется:
#   * канонический `repo@sha256:...` — именно его вычисляет containerd CRI
#     (LocalResolve → docker.ParseDockerRef отбрасывает тег при наличии digest);
#   * точный `repo:tag@sha256:...` — для инструментов, которые ищут по строке
#     из манифеста как есть.
create_alias() {
  local ref="$1" tag_ref digest canonical dst
  case "${ref}" in
    *@sha256:*) ;;
    *) return 0 ;;
  esac
  tag_ref="${ref%@*}"                  # repo:tag — имя, под которым импортирован
  digest="${ref#*@}"                   # sha256:...
  canonical="${tag_ref%:*}@${digest}"  # repo@sha256:...
  for dst in "${canonical}" "${ref}"; do
    if ctr -n k8s.io images ls -q | grep -Fxq "${dst}"; then
      continue
    fi
    echo "    alias ${tag_ref} -> ${dst}"
    ctr -n k8s.io images tag "${tag_ref}" "${dst}" \
      || { echo "    ОШИБКА: не удалось создать алиас ${dst}" >&2; return 1; }
  done
}

alias_failed=0
while IFS= read -r line; do
  ref="$(printf '%s' "${line%%#*}" | tr -d '[:space:]')"
  [ -n "${ref}" ] || continue
  create_alias "${ref}" || alias_failed=1
done < "${LIST}"
[ "${alias_failed}" -eq 0 ] || { echo "ОШИБКА: алиасы digest-ссылок не созданы" >&2; exit 1; }

echo "==> [04] Проверка: образы из images.list"
missing=0
while IFS= read -r line; do
  ref="$(printf '%s' "${line%%#*}" | tr -d '[:space:]')"
  [ -n "${ref}" ] || continue
  if ! crictl inspecti "${ref}" >/dev/null 2>&1; then
    echo "  ОТСУТСТВУЕТ: ${ref}" >&2
    missing=1
  fi
done < "${LIST}"

echo "==> [04] Проверка: образы, которые ожидает kubeadm (control-plane)"
if [ -f /tmp/kubeadm-images.list ]; then
  while IFS= read -r ref; do
    [ -n "${ref}" ] || continue
    if ! crictl inspecti "${ref}" >/dev/null 2>&1; then
      echo "  ОТСУТСТВУЕТ: ${ref}" >&2
      missing=1
    fi
  done < /tmp/kubeadm-images.list
else
  echo "  ПРЕДУПРЕЖДЕНИЕ: нет /tmp/kubeadm-images.list (03-kubernetes.sh не отработал)" >&2
fi

if [ "${missing}" -ne 0 ]; then
  echo "ОШИБКА: часть образов не импортирована — kubeadm init без сети не пройдёт" >&2
  echo "--- имена в containerd (namespace k8s.io) ---" >&2
  ctr -n k8s.io images ls -q | sort >&2
  echo "--- crictl images ---" >&2
  crictl images >&2
  exit 1
fi

echo "==> [04] Образы в containerd:"
crictl images
echo "==> [04] Свободное место после импорта:"; df -h / | tail -1
echo "==> [04] Готово"

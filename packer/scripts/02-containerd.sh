#!/bin/bash
# 02-containerd.sh — containerd.io из репозитория Docker (docs/bootstrap-nodes.md, раздел 3).
#
# Почему из репозитория Docker: в trixie лежит containerd 1.7.24 (ветка EOL),
# а containerd.io 2.4.x — рекомендуемый kubeadm рантайм. Версия пинится
# `apt-mark hold`, чтобы apt upgrade не утащил ноду на другой минор.
#
# SystemdCgroup = true обязателен: kubelet и containerd должны использовать
# один cgroup-драйвер (systemd), иначе на cgroup v2 нарушается правило
# «single writer» и поды не стартуют.

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

CONTAINERD_VERSION="2.4.2-4~debian.13~trixie"

echo "==> [02] Ключ и репозиторий Docker (deb822)"
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc

cat > /etc/apt/sources.list.d/docker.sources <<'EOF'
Types: deb
URIs: https://download.docker.com/linux/debian
Suites: trixie
Components: stable
Architectures: amd64
Signed-By: /etc/apt/keyrings/docker.asc
EOF

apt-get update

echo "==> [02] containerd.io=${CONTAINERD_VERSION}"
if ! apt-get install -y "containerd.io=${CONTAINERD_VERSION}"; then
  echo "Пин containerd.io=${CONTAINERD_VERSION} недоступен в репозитории. Доступные версии:" >&2
  apt-cache madison containerd.io >&2 || true
  exit 1
fi
apt-mark hold containerd.io

echo "==> [02] Конфиг: дефолты самого containerd + SystemdCgroup"
mkdir -p /etc/containerd
containerd config default > /etc/containerd/config.toml
sed -i -E 's|^([[:space:]]*)SystemdCgroup[[:space:]]*=[[:space:]]*false[[:space:]]*$|\1SystemdCgroup = true|' /etc/containerd/config.toml
grep -q 'SystemdCgroup = true' /etc/containerd/config.toml || {
  echo "ОШИБКА: SystemdCgroup не включён в /etc/containerd/config.toml" >&2
  exit 1
}

# Реестр закрытого контура — private registry без TLS (packer/registry/).
# containerd 2.x берёт per-host настройки из /etc/containerd/certs.d; включаем
# эту директорию и описываем HTTP-хост.
sed -i -E "s|^([[:space:]]*)config_path[[:space:]]*=[[:space:]]*''[[:space:]]*\$|\1config_path = \"/etc/containerd/certs.d\"|" /etc/containerd/config.toml
if ! grep -q 'config_path = "/etc/containerd/certs.d"' /etc/containerd/config.toml; then
  echo "ПРЕДУПРЕЖДЕНИЕ: не удалось включить config_path для certs.d — проверьте" >&2
  echo "               секцию registry в /etc/containerd/config.toml вручную" >&2
fi

REGISTRY_HOST="192.168.88.210:5000"
install -d -m 0755 "/etc/containerd/certs.d/${REGISTRY_HOST}"
cat > "/etc/containerd/certs.d/${REGISTRY_HOST}/hosts.toml" <<EOF
# Private registry закрытого контура (Service LoadBalancer, LB-IP из пула
# 192.168.88.200–240). TLS не используется: сеть — доверенный LAN.
server = "http://${REGISTRY_HOST}"

[host."http://${REGISTRY_HOST}"]
  capabilities = ["pull", "resolve", "push"]
EOF

systemctl enable containerd
systemctl restart containerd
systemctl is-active --quiet containerd

echo "==> [02] Готово: $(containerd --version)"

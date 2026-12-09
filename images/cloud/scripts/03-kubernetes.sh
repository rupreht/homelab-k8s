#!/bin/bash
# 03-kubernetes.sh — kubeadm/kubelet/kubectl/cri-tools (docs/bootstrap-nodes.md, раздел 4).
#
# Почему 1.36: Cilium 1.20.x официально тестируется с Kubernetes 1.33–1.36, а
# stable.txt указывает на более новый минор — поэтому минор фиксируется здесь
# (и в docs/bootstrap-nodes.md) и в URL репозитория, и в версии пакетов.
#
# В конце — kubeadm config images pull: control-plane-образы (apiserver,
# controller-manager, scheduler, etcd, coredns, pause) попадают в containerd
# прямо в образ. Это то, что позволяет выполнить kubeadm init на ноде без
# интернета.

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

K8S_MINOR="v1.36"
K8S_VERSION="1.36.7-1.1"
CRI_TOOLS_VERSION="1.36.0-1.1"

echo "==> [03] Ключ и репозиторий pkgs.k8s.io (${K8S_MINOR})"
mkdir -p -m 755 /etc/apt/keyrings
curl -fsSL "https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/Release.key" \
  | gpg --batch --yes --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg

echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/ /" \
  > /etc/apt/sources.list.d/kubernetes.list

apt-get update

echo "==> [03] Пакеты kubelet/kubeadm/kubectl/cri-tools"
if ! apt-get install --no-install-recommends -y \
  "kubelet=${K8S_VERSION}" "kubeadm=${K8S_VERSION}" "kubectl=${K8S_VERSION}" \
  "cri-tools=${CRI_TOOLS_VERSION}"; then
  echo "Пины недоступны в репозитории. Доступные версии:" >&2
  apt-cache madison kubeadm kubelet kubectl cri-tools >&2 || true
  exit 1
fi
apt-mark hold kubelet kubeadm kubectl cri-tools

echo "==> [03] crictl: явный endpoint (иначе ругается на неоднозначность)"
cat > /etc/crictl.yaml <<'EOF'
runtime-endpoint: unix:///run/containerd/containerd.sock
image-endpoint: unix:///run/containerd/containerd.sock
timeout: 10
debug: false
EOF

echo "==> [03] kubelet в автозапуск (стартовать его будет kubeadm init)"
systemctl enable kubelet

echo "==> [03] Ожидаемые control-plane-образы (для 04-images.sh)"
# Только вывод списка: сами образы уже скачаны на сборщике и импортируются в
# 04-images.sh. kubeadm здесь ничего не тянет из сети.
kubeadm config images list --kubernetes-version v1.36.7 | tee /tmp/kubeadm-images.list

echo "==> [03] Готово: $(kubeadm version -o short)"

# Кэш apt больше не нужен, а диск при сборке — 6 GiB: освобождаем место перед
# импортом образов контейнеров.
apt-get -y clean
rm -rf /var/cache/apt/archives/*.deb

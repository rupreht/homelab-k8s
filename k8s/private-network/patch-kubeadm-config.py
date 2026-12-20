#!/usr/bin/env python3
# patch-kubeadm-config.py — добавить приватную сеть 10.10.200.0/24 в
# kube-system/kubeadm-config (ClusterConfiguration):
#   * apiServer.certSANs += 192.168.88.11–13, 10.10.200.11–13;
#   * etcd.local.peerCertSANs/serverCertSANs = те же 6 IP.
# Идемпотентен: повторный запуск ничего не меняет.
#
# Запуск (с рабочей машины, где настроен kubectl на кластер):
#   python3 k8s/private-network/patch-kubeadm-config.py
#
# Бэкап исходного ConfigMap печатается и сохраняется в /tmp.
import datetime
import json
import pathlib
import subprocess
import sys

SAN_IPS = [
    "192.168.88.11",
    "192.168.88.12",
    "192.168.88.13",
    "10.10.200.11",
    "10.10.200.12",
    "10.10.200.13",
]


def kubectl(*args: str) -> str:
    res = subprocess.run(["kubectl", *args], capture_output=True, text=True)
    if res.returncode != 0:
        sys.exit(f"kubectl {' '.join(args)}: {res.stderr.strip()}")
    return res.stdout


def indent_of(line: str) -> int:
    return len(line) - len(line.lstrip(" "))


def section_end(lines, start):
    """Индекс следующей строки верхнего уровня (indent 0) после start."""
    for i in range(start + 1, len(lines)):
        if lines[i].strip() and indent_of(lines[i]) == 0:
            return i
    return len(lines)


def block_end(lines, start, key_indent):
    """Конец блока ключа с отступом key_indent (до следующей строки <= отступа)."""
    for i in range(start + 1, len(lines)):
        if not lines[i].strip():
            continue
        if indent_of(lines[i]) <= key_indent:
            return i
    return len(lines)


def list_block_end(lines, key_idx, key_indent):
    """Конец YAML-списка (элементы с отступом = key_indent и префиксом '- ')."""
    pad = " " * key_indent
    item_prefix = pad + "- "
    end = key_idx + 1
    for i in range(key_idx + 1, len(lines)):
        line = lines[i]
        if not line.strip():
            end = i + 1
            continue
        if indent_of(line) > key_indent or line.startswith(item_prefix):
            end = i + 1
            continue
        break
    return end


def ensure_list(lines, lo, hi, key_indent, key_name, values):
    """Добавить строки values в YAML-список key_name (indent key_indent) в [lo,hi)."""
    pad = " " * key_indent
    prefix = pad + key_name + ":"
    key_idx = None
    for i in range(lo, hi):
        if lines[i].strip() == f"{key_name}:" and indent_of(lines[i]) == key_indent:
            key_idx = i
            break
    if key_idx is None:
        # ключа нет — вставляем блок перед концом секции (hi)
        block = [prefix] + [f"{pad}- {v}" for v in values]
        lines[hi:hi] = block
        return True
    end = list_block_end(lines, key_idx, key_indent)
    item_prefix = pad + "- "
    existing = set()
    last_item = key_idx
    for i in range(key_idx + 1, end):
        s = lines[i].strip()
        if lines[i].startswith(item_prefix):
            existing.add(s[2:].strip())
            last_item = i
    missing = [v for v in values if v not in existing]
    if not missing:
        return False
    insert_at = last_item + 1
    lines[insert_at:insert_at] = [f"{pad}- {v}" for v in missing]
    return True


def main():
    cm = json.loads(kubectl("-n", "kube-system", "get", "cm", "kubeadm-config", "-o", "json"))
    old = cm["data"]["ClusterConfiguration"]
    lines = old.splitlines()

    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    backup = pathlib.Path(f"/tmp/kubeadm-config-{stamp}.yaml")
    backup.write_text(old)
    print(f"backup: {backup}")

    changed = False

    # --- apiServer.certSANs ---
    api_start = next(i for i, l in enumerate(lines) if l.strip() == "apiServer:" and indent_of(l) == 0)
    api_end = section_end(lines, api_start)
    changed |= ensure_list(lines, api_start, api_end, 2, "certSANs", SAN_IPS)

    # --- etcd.local.peerCertSANs / serverCertSANs ---
    # Индексы ищем заново: вставка в apiServer сдвинула строки.
    etcd_start = next(i for i, l in enumerate(lines) if l.strip() == "etcd:" and indent_of(l) == 0)
    etcd_end = section_end(lines, etcd_start)
    local_idx = next(
        i for i in range(etcd_start, etcd_end)
        if lines[i].strip() == "local:" and indent_of(lines[i]) == 2
    )
    local_end = block_end(lines, local_idx, 2)
    changed |= ensure_list(lines, local_idx, local_end, 4, "peerCertSANs", SAN_IPS)
    # local_end мог сдвинуться после вставки — пересчитываем
    local_end = block_end(lines, local_idx, 2)
    changed |= ensure_list(lines, local_idx, local_end, 4, "serverCertSANs", SAN_IPS)

    new = "\n".join(lines) + "\n"
    if not changed and new == old:
        print("kubeadm-config: уже обновлён (без изменений)")
        return

    patch = json.dumps({"data": {"ClusterConfiguration": new}})
    kubectl("-n", "kube-system", "patch", "configmap", "kubeadm-config",
            "--type", "merge", "-p", patch)
    print("kubeadm-config: ClusterConfiguration обновлён (SAN приватной сети добавлены)")


if __name__ == "__main__":
    main()

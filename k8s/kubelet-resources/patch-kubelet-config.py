#!/usr/bin/env python3
# patch-kubelet-config.py — закрепить резервы и пороги вытеснения kubelet в
# kube-system/kubelet-config (data.kubelet) для всех нод кластера.
#
# Зачем (openspec/changes/nuc3-memory-rebalance-and-alerts, design D1): на nuc3
# (4 CPU / ~3.9 GiB) control-plane static-поды занимают ~2.4–2.8 GiB, поэтому
# прежние резервы 512Mi+512Mi и evictionHard 300Mi уменьшали allocatable до
# ~2.53 GiB и вызывали постоянный MemoryPressure/eviction loop (вытеснялись
# node-exporter, otel-agent, topolvm-controller). Значения пересчитаны под
# реальное потребление: 256Mi+256Mi и пороги 200Mi/350Mi. ConfigMap — источник
# KubeletConfiguration для kubeadm join/upgrade, поэтому правка здесь переживает
# kubeadm upgrade (локальный /var/lib/kubelet/config.yaml на нодах обновляет
# apply-node-config.sh).
#
# Значения (design D1):
#   systemReserved: cpu 250m, memory 256Mi, ephemeral-storage 1Gi
#   kubeReserved:   cpu 500m, memory 256Mi, ephemeral-storage 1Gi
#   evictionHard:   memory.available 200Mi, nodefs.available 10%, imagefs.available 15%
#   evictionSoft:   memory.available 350Mi, grace 1m
#   evictionPressureTransitionPeriod: 30s
#
# Запуск (с рабочей машины, где настроен kubectl на кластер):
#   python3 k8s/kubelet-resources/patch-kubelet-config.py
# Откат (вернуть data.kubelet из бэкапа /tmp/kubelet-config-<timestamp>.yaml):
#   python3 k8s/kubelet-resources/patch-kubelet-config.py --rollback /tmp/kubelet-config-<timestamp>.yaml
#
# Идемпотентен: повторный запуск ничего не меняет (ConfigMap не патчится).
# Бэкап исходного ConfigMap сохраняется в /tmp/kubelet-config-<timestamp>.yaml.
import datetime
import json
import pathlib
import subprocess
import sys

# Целевые значения KubeletConfiguration (порядок ключей — как в design D1).
MAPPING_BLOCKS = [
    ("systemReserved", [("cpu", "250m"), ("memory", "256Mi"), ("ephemeral-storage", "1Gi")]),
    ("kubeReserved", [("cpu", "500m"), ("memory", "256Mi"), ("ephemeral-storage", "1Gi")]),
    (
        "evictionHard",
        [
            ("memory.available", "200Mi"),
            ("nodefs.available", "10%"),
            ("imagefs.available", "15%"),
        ],
    ),
    ("evictionSoft", [("memory.available", "350Mi")]),
    ("evictionSoftGracePeriod", [("memory.available", "1m")]),
]
TOP_SCALARS = {"evictionPressureTransitionPeriod": "30s"}

USAGE = """Использование:
  patch-kubelet-config.py                    пропатчить kube-system/kubelet-config
  patch-kubelet-config.py --rollback FILE    вернуть data.kubelet из бэкапа
  patch-kubelet-config.py --help             эта справка

Бэкап ConfigMap перед изменением: /tmp/kubelet-config-<timestamp>.yaml
"""


def kubectl(*args: str) -> str:
    res = subprocess.run(["kubectl", *args], capture_output=True, text=True)
    if res.returncode != 0:
        sys.exit(f"kubectl {' '.join(args)}: {res.stderr.strip()}")
    return res.stdout


def indent_of(line: str) -> int:
    return len(line) - len(line.lstrip(" "))


def find_top_key(lines, key):
    for i, line in enumerate(lines):
        if indent_of(line) == 0 and (
            line.strip() == f"{key}:" or line.strip().startswith(f"{key}: ")
        ):
            return i
    return None


def block_end(lines, start):
    """Индекс конца блока top-level ключа (до следующего ключа с отступом 0)."""
    end = len(lines)
    for i in range(start + 1, len(lines)):
        if lines[i].strip() and indent_of(lines[i]) == 0:
            end = i
            break
    while end > start + 1 and not lines[end - 1].strip():
        end -= 1
    return end


def set_top_scalar(lines, key, value):
    idx = find_top_key(lines, key)
    if idx is None:
        lines.append(f"{key}: {value}\n")
        return True
    if lines[idx].strip() == f"{key}: {value}":
        return False
    lines[idx] = f"{key}: {value}\n"
    return True


def mapping_block_lines(key, items):
    out = [f"{key}:\n"]
    for k, v in items:
        out.append(f"  {k}: {v}\n")
    return out


def set_mapping_block(lines, key, items):
    desired = mapping_block_lines(key, items)
    idx = find_top_key(lines, key)
    if idx is not None:
        end = block_end(lines, idx)
        current = [ln if ln.endswith("\n") else ln + "\n" for ln in lines[idx:end]]
        if current == desired:
            return False
        lines[idx:end] = desired
        return True
    if lines and not lines[-1].endswith("\n"):
        lines[-1] += "\n"
    lines.extend(desired)
    return True


def patch_kubelet(text: str) -> str:
    lines = text.splitlines(keepends=True)
    for key, value in TOP_SCALARS.items():
        set_top_scalar(lines, key, value)
    for key, items in MAPPING_BLOCKS:
        set_mapping_block(lines, key, items)
    return "".join(lines)


def extract_kubelet_from_backup(text: str) -> str:
    """Достать data.kubelet из бэкапа ConfigMap (JSON или YAML block scalar)."""
    try:
        obj = json.loads(text)
        return obj["data"]["kubelet"]
    except (json.JSONDecodeError, KeyError, TypeError):
        pass
    lines = text.splitlines(keepends=True)
    start = None
    for i, line in enumerate(lines):
        if line.rstrip("\n") == "  kubelet: |" or line.strip() == "kubelet: |":
            start = i + 1
            break
    if start is None:
        sys.exit("бэкап: не найдено поле data.kubelet (ожидается ConfigMap в YAML или JSON)")
    body = []
    for line in lines[start:]:
        if line.strip() == "":
            body.append("\n")
            continue
        if indent_of(line) < 4:
            break
        body.append(line[4:] if line.startswith("    ") else line.lstrip(" "))
    while body and not body[-1].strip():
        body.pop()
    out = "".join(body)
    if out and not out.endswith("\n"):
        out += "\n"
    return out


def patch_configmap(new_kubelet: str) -> None:
    patch = json.dumps({"data": {"kubelet": new_kubelet}})
    kubectl(
        "-n",
        "kube-system",
        "patch",
        "configmap",
        "kubelet-config",
        "--type",
        "merge",
        "-p",
        patch,
    )


def main(argv) -> None:
    args = argv[1:]
    if args and args[0] in ("-h", "--help"):
        print(USAGE, end="")
        return
    if args and args[0] == "--rollback":
        if len(args) != 2:
            sys.exit("--rollback требует путь к файлу бэкапа\n" + USAGE)
        backup = pathlib.Path(args[1])
        if not backup.is_file():
            sys.exit(f"бэкап не найден: {backup}")
        restored = extract_kubelet_from_backup(backup.read_text())
        current = json.loads(
            kubectl("-n", "kube-system", "get", "cm", "kubelet-config", "-o", "json")
        )["data"]["kubelet"]
        if restored == current:
            print("kubelet-config: уже совпадает с бэкапом (без изменений)")
            return
        patch_configmap(restored)
        print(f"kubelet-config: data.kubelet восстановлен из {backup}")
        print("далее: применить конфиг на нодах (apply-node-config.sh) по одной ноде")
        return
    if args:
        sys.exit(f"неизвестный аргумент: {args[0]}\n" + USAGE)

    cm = json.loads(kubectl("-n", "kube-system", "get", "cm", "kubelet-config", "-o", "json"))
    old = cm["data"]["kubelet"]
    new = patch_kubelet(old)
    if new == old:
        print("kubelet-config: уже обновлён (без изменений)")
        return

    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    backup = pathlib.Path(f"/tmp/kubelet-config-{stamp}.yaml")
    backup.write_text(kubectl("-n", "kube-system", "get", "cm", "kubelet-config", "-o", "yaml"))
    print(f"backup: {backup}")

    patch_configmap(new)
    print("kubelet-config: data.kubelet обновлён (резервы и пороги вытеснения kubelet)")
    print("далее: apply-node-config.sh на нодах по одной (nuc1 → nuc2 → nuc3)")


if __name__ == "__main__":
    main(sys.argv)

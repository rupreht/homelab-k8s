#!/usr/bin/env python3
# patch-kubeadm-config-metrics.py — закрепить адреса метрик control-plane в
# kube-system/kubeadm-config (ClusterConfiguration, kubeadm v1beta4):
#   * scheduler.extraArgs: bind-address=0.0.0.0;
#   * controllerManager.extraArgs: bind-address=0.0.0.0;
#   * etcd.local.extraArgs: listen-metrics-urls=http://0.0.0.0:2381.
# Зачем: ServiceMonitor'ы kube-prometheus-stack скрейпят InternalIP нод
# (10.10.200.11–13), а kubeadm по умолчанию слушает метрики на 127.0.0.1.
# Правка в kubeadm-config сохраняет параметры при kubeadm upgrade (иначе
# достаточно было бы патча static-манифестов на нодах).
#
# Запуск (с рабочей машины, где настроен kubectl на кластер):
#   python3 k8s/monitoring/patch-kubeadm-config-metrics.py
#
# Идемпотентен: повторный запуск ничего не меняет. Бэкап исходного ConfigMap
# печатается и сохраняется в /tmp/kubeadm-config-<timestamp>.yaml.
import datetime
import json
import pathlib
import subprocess
import sys


def kubectl(*args: str) -> str:
    res = subprocess.run(["kubectl", *args], capture_output=True, text=True)
    if res.returncode != 0:
        sys.exit(f"kubectl {' '.join(args)}: {res.stderr.strip()}")
    return res.stdout


def indent_of(line: str) -> int:
    return len(line) - len(line.lstrip(" "))


def block_end(lines, start):
    """Индекс конца блока секции с отступом 0 (исключая пустые хвосты)."""
    end = len(lines)
    for i in range(start + 1, len(lines)):
        if lines[i].strip() and indent_of(lines[i]) == 0:
            end = i
            break
    while end > start + 1 and not lines[end - 1].strip():
        end -= 1
    return end


def find_top_key(lines, key):
    for i, line in enumerate(lines):
        if indent_of(line) == 0 and (line.strip() == f"{key}:" or line.strip().startswith(f"{key}: ")):
            return i
    raise SystemExit(f"kubeadm-config: не найдена секция {key}:")


def find_child_key(lines, lo, hi, key_indent, key):
    for i in range(lo, hi):
        if indent_of(lines[i]) == key_indent and (
            lines[i].strip() == f"{key}:" or lines[i].strip().startswith(f"{key}: ")
        ):
            return i
    return None


def ensure_extra_arg(lines, lo, hi, key_indent, arg_name, arg_value, section_label):
    """Добавить/обновить extraArgs[arg_name=arg_value] в блоке [lo, hi)."""
    pad = " " * key_indent
    item_pad = " " * key_indent  # элементы списка YAML на уровне ключа
    name_prefix = f"{item_pad}- name: "
    extra_idx = find_child_key(lines, lo, hi, key_indent, "extraArgs")

    if extra_idx is None:
        lines[hi:hi] = [
            f"{pad}extraArgs:\n",
            f"{name_prefix}{arg_name}\n",
            f"{' ' * (key_indent + 2)}value: {arg_value}\n",
        ]
        return True

    inline = lines[extra_idx].split(":", 1)[1].strip()
    if inline == "{}":
        lines[extra_idx : extra_idx + 1] = [
            f"{pad}extraArgs:\n",
            f"{name_prefix}{arg_name}\n",
            f"{' ' * (key_indent + 2)}value: {arg_value}\n",
        ]
        return True

    # Границы списка extraArgs: до строки с отступом <= key_indent, не входящей
    # в список (элементы списка имеют тот же отступ, но начинаются с "- ").
    list_end = hi
    for i in range(extra_idx + 1, hi):
        line = lines[i]
        if not line.strip():
            continue
        if indent_of(line) < key_indent or (
            indent_of(line) == key_indent and not line.lstrip().startswith("- ")
        ):
            list_end = i
            break
    while list_end > extra_idx + 1 and not lines[list_end - 1].strip():
        list_end -= 1

    name_idx = None
    for i in range(extra_idx + 1, list_end):
        if lines[i].strip() == f"- name: {arg_name}":
            name_idx = i
            break
    if name_idx is not None:
        val_idx = None
        for i in range(name_idx + 1, list_end):
            if lines[i].lstrip().startswith("- name: "):
                break
            if lines[i].strip().startswith("value:"):
                val_idx = i
                break
        if val_idx is None:
            lines.insert(name_idx + 1, f"{' ' * (key_indent + 2)}value: {arg_value}\n")
        elif lines[val_idx].strip() == f"value: {arg_value}":
            return False
        else:
            lines[val_idx] = f"{' ' * (key_indent + 2)}value: {arg_value}\n"
        return True

    lines[list_end:list_end] = [
        f"{name_prefix}{arg_name}\n",
        f"{' ' * (key_indent + 2)}value: {arg_value}\n",
    ]
    return True


def ensure_component_arg(lines, component, arg_name, arg_value):
    idx = find_top_key(lines, component)
    inline = lines[idx].split(":", 1)[1].strip()
    if inline == "{}":
        lines[idx : idx + 1] = [
            f"{component}:\n",
            "  extraArgs:\n",
            f"  - name: {arg_name}\n",
            f"    value: {arg_value}\n",
        ]
        return True
    if inline:
        raise SystemExit(f"kubeadm-config: неожиданный inline-формат {component}: {inline}")
    end = block_end(lines, idx)
    return ensure_extra_arg(lines, idx + 1, end, 2, arg_name, arg_value, component)


def ensure_etcd_arg(lines, arg_name, arg_value):
    etcd_idx = find_top_key(lines, "etcd")
    etcd_end = block_end(lines, etcd_idx)
    local_idx = find_child_key(lines, etcd_idx + 1, etcd_end, 2, "local")
    if local_idx is None:
        raise SystemExit("kubeadm-config: не найдена секция etcd.local:")
    inline = lines[local_idx].split(":", 1)[1].strip()
    if inline == "{}":
        lines[local_idx : local_idx + 1] = [f"  local:\n"]
        local_end = block_end(lines, local_idx)
    elif inline:
        raise SystemExit(f"kubeadm-config: неожиданный inline-формат etcd.local: {inline}")
    else:
        local_end = etcd_end
        for i in range(local_idx + 1, etcd_end):
            if lines[i].strip() and indent_of(lines[i]) <= 2:
                local_end = i
                break
        while local_end > local_idx + 1 and not lines[local_end - 1].strip():
            local_end -= 1
    return ensure_extra_arg(lines, local_idx + 1, local_end, 4, arg_name, arg_value, "etcd.local")


def main() -> None:
    cm = json.loads(kubectl("-n", "kube-system", "get", "cm", "kubeadm-config", "-o", "json"))
    old = cm["data"]["ClusterConfiguration"]

    lines = old.splitlines(keepends=True)
    changed = False
    changed |= ensure_etcd_arg(lines, "listen-metrics-urls", "http://0.0.0.0:2381")
    changed |= ensure_component_arg(lines, "scheduler", "bind-address", "0.0.0.0")
    changed |= ensure_component_arg(lines, "controllerManager", "bind-address", "0.0.0.0")

    new = "".join(lines)
    if not changed and new == old:
        print("kubeadm-config: уже обновлён (без изменений)")
        return
    if new == old:
        print("kubeadm-config: уже обновлён (без изменений)")
        return

    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    backup = pathlib.Path(f"/tmp/kubeadm-config-{stamp}.yaml")
    backup.write_text(old)
    print(f"backup: {backup}")

    patch = json.dumps({"data": {"ClusterConfiguration": new}})
    kubectl("-n", "kube-system", "patch", "configmap", "kubeadm-config", "--type", "merge", "-p", patch)
    print("kubeadm-config: ClusterConfiguration обновлён (метрики control-plane на 0.0.0.0)")


if __name__ == "__main__":
    main()

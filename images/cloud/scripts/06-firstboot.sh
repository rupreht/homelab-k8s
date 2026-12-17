#!/bin/bash
# 06-firstboot.sh — установка firstboot-логики в образ (сама логика запустится
# на ноде при первом старте, а не при сборке).
#
# База — cloud-образ, в котором НЕТ LVM: GPT + одна ext4-партиция с корнем.
# При первом старте на ноде нужно:
#   1. растянуть корневую партицию (ROOT_GROW_PERCENT% свободного места);
#   2. из остатка создать отдельную партицию и на ней VG `nuc-vg` + thin-pool
#      `topolvm_thinpool` — именно их ищет lvmd TopoLVM (k8s/storage/topolvm/
#      values.yaml) и падает с «Thin pool not found», если их нет;
#   3. пересоздать SSH host keys (в образе они удалены, иначе все ноды имели бы
#      одинаковые ключи).
#
# Если свободного места нет (например, диск такого же размера, как сборочный
# 6 GiB) — шаги 1–2 пропускаются с предупреждением, загрузка не ломается.
# Скрипт идемпотентен: после успеха ставится флаг /var/lib/nuc-firstboot.done,
# и systemd больше его не запускает.

set -euo pipefail

echo "==> [06] /usr/local/sbin/nuc-firstboot"
cat > /usr/local/sbin/nuc-firstboot <<'RUNTIME'
#!/bin/bash
# Первый старт ноды: рост корня, партиция под VG nuc-vg, SSH host keys.
# Запускается один раз (systemd unit nuc-firstboot.service).

VG="nuc-vg"
THINPOOL="topolvm_thinpool"
FLAG="/var/lib/nuc-firstboot.done"

# Значения по умолчанию; переопределяются в /etc/default/nuc-firstboot
ROOT_GROW_PERCENT="30"
MIN_FREE_GB="4"
[ -f /etc/default/nuc-firstboot ] && . /etc/default/nuc-firstboot

log() { echo "[nuc-firstboot] $*"; }

log "старт: $(date -u +%FT%TZ)"

rootdev="$(findmnt --noheadings -o SOURCE / | head -n1)"
disk="/dev/$(lsblk --noheadings -o pkname "${rootdev}" | head -n1 | tr -d '[:space:]')"
partnum="${rootdev##*[!0-9]}"
log "корень ${rootdev} (диск ${disk}, раздел ${partnum})"

total_sectors="$(blockdev --getsz "${disk}")"
# Разбираем `sfdisk -d`: строки вида
#   /dev/vda1 : start=      262144, size=    24903647, type=4F68BCE3-...
# Нужны start/size корня и ближайший start среди остальных партиций: в
# cloud-образе BIOS boot (p14) и ESP (p15) лежат в начале, а корень — последним,
# но полагаться на порядок нельзя.
sfdisk_dump="$(sfdisk -d "${disk}" 2>/dev/null || true)"
read -r p_start p_size next_start <<<"$(printf '%s\n' "${sfdisk_dump}" | awk -v root="${rootdev}" '
  function val(line, key,   m) {
    if (match(line, key "[ \t]*=[ \t]*[0-9]+")) {
      m = substr(line, RSTART, RLENGTH)
      gsub(/[^0-9]/, "", m)
      return m
    }
    return ""
  }
  /^\/dev\// {
    n++
    dev[n] = $1; start[n] = val($0, "start"); size[n] = val($0, "size")
    if ($1 == root) { rs = start[n]; rz = size[n] }
  }
  END {
    rend = rs + rz
    ns = ""
    for (i = 1; i <= n; i++) {
      if (dev[i] == root || start[i] == "") continue
      # ближайшая партиция ПОСЛЕ корня (её начало — предел роста)
      if (start[i] + 0 >= rend && (ns == "" || start[i] + 0 < ns + 0)) ns = start[i]
    }
    print rs, rz, ns
  }')"

if [ -z "${p_start:-}" ] || [ -z "${p_size:-}" ]; then
  log "ОШИБКА: не удалось разобрать таблицу разделов ${disk} — изменение диска пропущено"
else
  usable_end=$(( total_sectors - 34 ))     # 34 сектора — резерв backup-GPT
  limit=${usable_end}
  if [ -n "${next_start:-}" ] && [ "${next_start}" -lt "${usable_end}" ]; then
    limit=${next_start}                    # не залезаем в BIOS boot / ESP
  fi
  free_sectors=$(( limit - p_start - p_size ))
  free_gb=$(( free_sectors * 512 / 1024 / 1024 / 1024 ))
  log "после корня свободно ${free_gb} GiB"

  if [ "${free_gb}" -lt "${MIN_FREE_GB}" ]; then
    log "ВНИМАНИЕ: свободного места меньше ${MIN_FREE_GB} GiB — рост корня и создание ${VG} пропущены."
    log "ВНИМАНИЕ: TopoLVM не запустится, пока в VG нет места (см. images/cloud/README.md)."
  else
    # --- 1. корень: ROOT_GROW_PERCENT% свободного места ---
    add=$(( free_sectors * ROOT_GROW_PERCENT / 100 ))
    if [ "${add}" -gt 0 ]; then
      newsize=$(( p_size + add ))
      log "растягиваю ${rootdev} на $(( add * 512 / 1024 / 1024 / 1024 )) GiB (${ROOT_GROW_PERCENT}% свободного места)"
      printf 'size=%s\n' "${newsize}" | sfdisk --force --no-reread -N "${partnum}" "${disk}" >/dev/null
      partx -u "${disk}" || blockdev --rereadpt "${disk}" || true
      resize2fs "${rootdev}"
    fi

    # --- 2. остаток — партиция под VG nuc-vg ---
    newpart=$(( partnum + 1 ))
    case "${disk}" in
      *[0-9]) vgdev="${disk}p${newpart}" ;;   # /dev/nvme0n1 -> nvme0n1p2
      *)      vgdev="${disk}${newpart}" ;;    # /dev/sda -> sda2
    esac

    if vgs "${VG}" >/dev/null 2>&1; then
      log "VG ${VG} уже существует — создание партиции пропущено"
    else
      log "создаю раздел ${vgdev} под VG ${VG}"
      printf 'type=linux\n' | sfdisk --force --no-reread --append "${disk}" >/dev/null
      partx -u "${disk}" || blockdev --rereadpt "${disk}" || true
      udevadm settle || true

      if [ -b "${vgdev}" ]; then
        pvcreate -ff -y "${vgdev}"
        vgcreate "${VG}" "${vgdev}"
      else
        log "ВНИМАНИЕ: раздел ${vgdev} не появился — VG ${VG} не создана"
      fi
    fi

    if vgs "${VG}" >/dev/null 2>&1 && ! lvs "${VG}/${THINPOOL}" >/dev/null 2>&1; then
      log "создаю thin-pool ${VG}/${THINPOOL}"
      # Именно --extents (100%FREE), а не --size: lvcreate -L не понимает проценты.
      lvcreate --type thin-pool --name "${THINPOOL}" --extents 100%FREE "${VG}" || \
        log "ВНИМАНИЕ: не удалось создать thin-pool"
    fi
  fi
fi

# --- 3. SSH host keys (в образе удалены) ---
if [ ! -s /etc/ssh/ssh_host_ed25519_key ]; then
  log "генерирую SSH host keys"
  ssh-keygen -A
fi

# --- 4. Отчёт и флаг ---
log "итог:"
df -h / | tail -n1 || true
vgs 2>/dev/null || true
lvs 2>/dev/null || true

install -d -m 0755 "$(dirname "${FLAG}")"
date -u +%FT%TZ >"${FLAG}"
log "готово"
RUNTIME
chmod 0755 /usr/local/sbin/nuc-firstboot

echo "==> [06] /etc/default/nuc-firstboot"
cat > /etc/default/nuc-firstboot <<'EOF'
# Параметры первого старта ноды (читает /usr/local/sbin/nuc-firstboot).
#
# ROOT_GROW_PERCENT — сколько процентов свободного места (появившегося после
# переноса образа на диск ноды) отдать корневому разделу. Остальное уходит под
# отдельную партицию с VG nuc-vg (thin-pool TopoLVM).
# 30% — корень заметно растёт (образы/логи), а большая часть диска достаётся
# хранилищу. Увеличьте, если приложениям нужен большой корень.
ROOT_GROW_PERCENT="30"

# Минимальный объём свободного места (GiB), при котором вообще имеет смысл
# переразбивать диск. Если меньше — шаг пропускается с предупреждением.
MIN_FREE_GB="4"
EOF

echo "==> [06] systemd unit nuc-firstboot.service"
cat > /etc/systemd/system/nuc-firstboot.service <<'EOF'
# Одноразовый первый старт инстанса: до старта containerd/kubelet, после local-fs.
# Флаг /var/lib/nuc-firstboot.done делает unit неактивным при следующих загрузках.
[Unit]
Description=Node first boot: grow root partition, create nuc-vg thin pool, ssh host keys
Documentation=file:///opt/offline/README.md
After=local-fs.target
Before=ssh.service containerd.service kubelet.service
ConditionPathExists=!/var/lib/nuc-firstboot.done

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nuc-firstboot
RemainAfterExit=yes
StandardOutput=journal+console
StandardError=journal+console
TimeoutStartSec=10min

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable nuc-firstboot.service

# Автоактивация VG nuc-vg при загрузке: в lvm2 2.03.31-2 (Debian 13) нет
# lvm2-activation-generator, поэтому thin-pool TopoLVM и его LV не
# активируются автоматически (fstab поднимает только root/containerd/logs).
echo "==> [06] systemd unit topolvm-vg-activate.service"
cat > /etc/systemd/system/topolvm-vg-activate.service <<'EOF'
[Unit]
Description=Activate nuc-vg (TopoLVM thin pool) at boot
DefaultDependencies=no
After=dm-event.socket lvm2-monitor.service
Before=kubelet.service local-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/sbin/vgchange -ay nuc-vg

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable topolvm-vg-activate.service

echo "==> [06] Готово (unit запустится на ноде при первом старте)"

# Железо нод кластера

Инвентаризация физического железа трёх нод лаборатории (снята 24.12.2026 через
`lscpu`, `/proc/meminfo`, `dmidecode`, `lsblk`, `lspci`, `vgs`).

> Внимание: общие runbook'и ([`bootstrap-nodes.md`](bootstrap-nodes.md),
> [`usb-install-debian.md`](usb-install-debian.md)) написаны для NUC8i5BEK2 —
> это тип `nuc1`, но не остальных нод. Фактическая конфигурация ниже.

## Сводная таблица

| Нода | LAN / приватная сеть | Модель NUC (board) | CPU | Ядра / потоки | L3, макс. частота | RAM (планки) | Диск | VG `nuc-vg` (свободно) | BIOS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `nuc1` | `192.168.88.11` / `10.10.200.11` | NUC8i5BEK (NUC8BEB, J72742-307) | Intel Core i5-8259U @ 2.30GHz | 4c / 8t | 6 MiB, 3.8 GHz | 12 GiB: 8 GB DDR4-2400 + 4 GB DDR4-2400 | KINGSTON SM2280S3G2120G, 128 GB (SATA SSD, `sda`) | 111.5 GiB (1.3 GiB) | BECFL357.86A.0089.2021.0621.1343 (21.06.2021) |
| `nuc2` | `192.168.88.12` / `10.10.200.12` | NUC8i5BEH (NUC8BEB, J72747-305) | Intel Core i5-8259U @ 2.30GHz | 4c / 8t | 6 MiB, 3.8 GHz | 16 GiB: 8 GB DDR4-2667 + 8 GB DDR4-2667 (на 2400) | WALRAM 128GB (SATA SSD, `sda`), 128 GB | 119.0 GiB (1.6 GiB) | BECFL357.86A.0072.2019.0524.1801 (24.05.2019) |
| `nuc3` | `192.168.88.13` / `10.10.200.13` | NUC8i3CYS (NUC8CYB, J69953-405) | Intel Core i3-8121U @ 2.20GHz | 2c / 4t | 4 MiB, 3.2 GHz | 4 GiB: 2 GB LPDDR4-3733 + 2 GB LPDDR4-3733 (на 2400) | KINGSTON SNVS500G, 500 GB (NVMe, `nvme0n1`) | 465.5 GiB (12.0 GiB) | CYCNLi35.86A.0038.2018.1024.1115 (24.10.2018) |

Итого по кластеру: **14 ядер / 20 потоков**, **32 GiB RAM**, **~720 GiB**
дискового пространства под `nuc-vg` (thin-pool TopoLVM).

## CPU и память в Kubernetes

| Нода | CPU capacity / allocatable | RAM capacity / allocatable | RAM requests / limits (на 24.12.2026) |
| --- | --- | --- | --- |
| `nuc1` | 8 / 7250m | 11.6 GiB / 10.9 GiB | 3236Mi (29%) / 4394Mi (39%) |
| `nuc2` | 8 / 7250m | 15.5 GiB / 14.8 GiB | 4476Mi (29%) / 7338Mi (48%) |
| `nuc3` | 4 / 3250m | 3.8 GiB / 3.1 GiB | 676Mi (21%) / 512Mi (16%) |

Резервы `kubelet` и защита памяти на `nuc3` настроены change'ем
`nuc3-node-memory-resilience` (архивирован,
см. [`../openspec/specs/observability/`](../openspec/specs/observability/)).

## Сеть

На всех нодах одинаковый набор контроллеров:

- проводной Ethernet: Intel `Ethernet Connection (6) I219-V` → интерфейс `eno1`
  (приватная сеть кластера `10.10.200.0/24`, без шлюза/DNS);
- Wi-Fi: Intel `Cannon Point-LP CNVi [Wireless-AC]` → интерфейс `wlp0s20f3`
  (`nuc1`, `nuc2`) / `wlo1` (`nuc3`) — единственный uplink и LAN/VIP/BGP.

## Особенности и замечания

- **`nuc3` — самая слабая нода**: 2c/4t (i3-8121U), всего 4 GiB RAM
  (allocatable 3.1 GiB), но единственная с NVMe-диском на 500 GB (у `nuc1`/`nuc2`
  SATA SSD 128 GB). Это объясняет разную CPU capacity (4 vs 8) и повышенное
  потребление памяти в процентах (61% при 1.9 GiB).
- **`nuc1` — асимметричный dual-channel**: планки 8 GB + 4 GB в каналах A/B,
  суммарно 12 GiB. Двухканальность формально есть, но часть адресов
  обслуживается в single-channel. Апгрейд 4 GB → 8 GB даст 16 GiB и полный
  dual-channel.
- **`nuc2`**: планки DDR4-2667 работают на 2400 MT/s (штатное ограничение
  контроллера/BIOS NUC8).
- **`nuc3`**: планки LPDDR4-3733 (распаяны, `ChannelA-DIMM0`/`ChannelB-DIMM0`)
  работают на 2400 MT/s; апгрейд RAM невозможен.
- **BIOS**: самый старый на `nuc3` (2018), на `nuc1` — 2021. Обновление не
  требуется, но при переустановке ОС стоит учитывать.
- **Диски**: `nuc1` и `nuc2` — SATA SSD 128 GB (заполнены почти полностью:
  свободно 1.3 и 1.6 GiB в `nuc-vg`); `nuc3` — NVMe 500 GB (свободно 12 GiB).
  Все три — `nuc-vg` под thin-pool `topolvm_thinpool`. Ёмкость дисков —
  главный ограничитель после RAM `nuc3`.
- **Видео/прочее**: iGPU не используется (кластер headless, без GPU).
- **Серийные номера** нод в документ не вынесены — при необходимости снимаются
  `sudo dmidecode -s system-serial-number` на ноде.

## Как перепроверить

```bash
for n in 192.168.88.11 192.168.88.12 192.168.88.13; do
  echo "== $n"
  ssh "$n" 'lscpu | grep -E "Model name|^CPU\(s\)|Thread|Core\(s\)|Socket|L3|MHz";
            grep MemTotal /proc/meminfo;
            sudo dmidecode -t memory | grep -E "Size:|Speed:|Type:|Locator:";
            cat /sys/class/dmi/id/product_name /sys/class/dmi/id/product_version;
            cat /sys/class/dmi/id/bios_version;
            lsblk -d -o NAME,SIZE,MODEL,TRAN;
            sudo vgs -o vg_name,vg_size,vg_free;
            lspci | grep -Ei "ethernet|network"'
done

kubectl get nodes -o custom-columns=\
'NAME:.metadata.name,CPU:.status.capacity.cpu,CPU_ALLOC:.status.allocatable.cpu,MEM:.status.capacity.memory,MEM_ALLOC:.status.allocatable.memory'
```

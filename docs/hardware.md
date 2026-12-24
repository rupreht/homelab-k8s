# Железо нод кластера

Инвентаризация физического железа трёх нод лаборатории (снята 24.12.2026 через
`lscpu`, `/proc/meminfo`, `dmidecode`, `lsblk`, `lspci`, `vgs`/`lvs`, `df`,
`kubectl get csistoragecapacities`).

> Внимание: общие runbook'и ([`bootstrap-nodes.md`](bootstrap-nodes.md),
> [`usb-install-debian.md`](usb-install-debian.md)) написаны для NUC8i5BEK2 —
> это тип `nuc1`, но не остальных нод. Фактическая конфигурация ниже.

## Сводная таблица

| Нода | LAN / приватная сеть | Модель NUC (board) | CPU | Ядра / потоки | L3, макс. частота | RAM (планки) | Диск | thin-pool `topolvm_thinpool` (доступно под PVC) | BIOS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `nuc1` | `192.168.88.11` / `10.10.200.11` | NUC8i5BEK (NUC8BEB, J72742-307) | Intel Core i5-8259U @ 2.30GHz | 4c / 8t | 6 MiB, 3.8 GHz | 12 GiB: 8 GB DDR4-2400 + 4 GB DDR4-2400 | KINGSTON SM2280S3G2120G, 128 GB (SATA SSD, `sda`) | 43.3 GiB (свободно 11.3 GiB) | BECFL357.86A.0089.2021.0621.1343 (21.06.2021) |
| `nuc2` | `192.168.88.12` / `10.10.200.12` | NUC8i5BEH (NUC8BEB, J72747-305) | Intel Core i5-8259U @ 2.30GHz | 4c / 8t | 6 MiB, 3.8 GHz | 16 GiB: 8 GB DDR4-2667 + 8 GB DDR4-2667 (на 2400) | WALRAM 128GB (SATA SSD, `sda`), 128 GB | 50.5 GiB (свободно 16.5 GiB) | BECFL357.86A.0072.2019.0524.1801 (24.05.2019) |
| `nuc3` | `192.168.88.13` / `10.10.200.13` | NUC8i3CYS (NUC8CYB, J69953-405) | Intel Core i3-8121U @ 2.20GHz | 2c / 4t | 4 MiB, 3.2 GHz | 4 GiB: 2 GB LPDDR4-3733 + 2 GB LPDDR4-3733 (на 2400) | KINGSTON SNVS500G, 500 GB (NVMe, `nvme0n1`) | 386.6 GiB (свободно 386.6 GiB) | CYCNLi35.86A.0038.2018.1024.1115 (24.10.2018) |

Итого по кластеру: **14 ядер / 20 потоков**, **32 GiB RAM**, **~480 GiB**
в thin-pool'ах TopoLVM под PVC (**~414 GiB** доступно планировщику).

## CPU и память в Kubernetes

| Нода | CPU capacity / allocatable | RAM capacity / allocatable | RAM requests / limits (на 24.12.2026) |
| --- | --- | --- | --- |
| `nuc1` | 8 / 7250m | 11.6 GiB / 10.9 GiB | 3236Mi (29%) / 4394Mi (39%) |
| `nuc2` | 8 / 7250m | 15.5 GiB / 14.8 GiB | 4476Mi (29%) / 7338Mi (48%) |
| `nuc3` | 4 / 3250m | 3.8 GiB / 3.1 GiB | 676Mi (21%) / 512Mi (16%) |

Резервы `kubelet` и защита памяти на `nuc3` настроены change'ем
`nuc3-node-memory-resilience` (архивирован,
см. [`../openspec/specs/observability/`](../openspec/specs/observability/)).

## Диски и хранилище

Диск на каждой ноде разбит на LVM-тома в `nuc-vg`; ёмкость под поды — это
размер **thin-pool `topolvm_thinpool`** (а не свободные extents VG: остаток VG —
это просто неразмеченное место, которое можно отдать пулу через `lvextend`).
TopoLVM публикует в `CSIStorageCapacity` остаток пула:
`pool_size × overprovision_ratio (1.0) − сумма размеров существующих thin-LV`.

| Нода | Диск | LV `root` (/ , 19.1 GiB) | LV `logs` (/var/log, 9.5 GiB) | LV `containerd` (38.1 GiB) | thin-pool (пул целиком) | thin-LV под PVC (provisioned) | Занято в пуле (data%) | Свободно под новые PVC (CSI capacity) | Остаток VG (не размечен) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `nuc1` | 111.5 GiB | 19.07 GiB | 9.54 GiB | 38.14 GiB | 43.33 GiB | 32 GiB (4 шт.) | 22.1% (~9.6 GiB) | 11.3 GiB (`11600Mi`) | 1.34 GiB |
| `nuc2` | 119.0 GiB | 19.07 GiB | 9.54 GiB | 38.14 GiB | 50.54 GiB | 34 GiB (7 шт.) | 5.4% (~2.7 GiB) | 16.5 GiB (`16936Mi`) | 1.57 GiB |
| `nuc3` | 465.5 GiB | 19.07 GiB | 9.54 GiB | 38.14 GiB | 386.57 GiB | 0 GiB (0 шт.) | 0.0% | 386.6 GiB (`395844Mi`) | 11.96 GiB |

Использование файловых систем (24.12.2026): `/` — 14–18%,
`/var/log` — 14–15%, `/var/lib/containerd` — 19–37% (8.8 GiB на `nuc1`,
13 GiB на `nuc2`, 6.6 GiB на `nuc3`). В thin-pool'ах фактически занято
9.6 GiB (`nuc1`) и 2.7 GiB (`nuc2`) — thin-LV выделяют блоки по мере записи,
поэтому «provisioned» (32/34 GiB) больше реально занятого.

- Планировщик ограничивает PVC по **свободному остатку пула** (11.3 / 16.5 /
  386.6 GiB), а не по размеру диска: на `nuc1`/`nuc2` он почти исчерпан —
  новые PVC туда не влезут без расширения пула (или удаления томов).
- Свободные extents VG (1.3 / 1.6 / 12.0 GiB) — резерв на расширение
  thin-pool: `sudo lvextend -l +100%FREE nuc-vg/topolvm_thinpool`.
- `nuc3` — основной запас хранилища: 386.6 GiB пула при 0 томов.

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
- **Диски**: `nuc1` и `nuc2` — SATA SSD 128 GB (в `nuc-vg` тонкий пул 43.3 и
  50.5 GiB, из них под новые PVC осталось 11.3 и 16.5 GiB — provisioned
  thin-LV уже 32 и 34 GiB); `nuc3` — NVMe 500 GB (пул 386.6 GiB, томов нет).
  Все три используют один и тот же `nuc-vg/topolvm_thinpool`. Главный
  ограничитель по объёму — не физический диск, а остаток thin-pool'а на
  `nuc1`/`nuc2` (см. «Диски и хранилище»).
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
            sudo lvs -a -o lv_name,lv_size,lv_attr,pool_lv,data_percent --units g;
            df -h / /var/log /var/lib/containerd;
            lspci | grep -Ei "ethernet|network"'
done

kubectl get nodes -o custom-columns=\
'NAME:.metadata.name,CPU:.status.capacity.cpu,CPU_ALLOC:.status.allocatable.cpu,MEM:.status.capacity.memory,MEM_ALLOC:.status.allocatable.memory'
kubectl get csistoragecapacities -A -o custom-columns=\
'SC:.storageClassName,CAP:.capacity'
kubectl get pv -o custom-columns=\
'NAME:.metadata.name,CAP:.spec.capacity.storage,SC:.spec.storageClassName,NODE:.spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0]'
```

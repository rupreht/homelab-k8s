# Загрузочный USB с Debian 13.8.0 (netinst)

Как записать `debian-13.8.0-amd64-netinst.iso` на флешку и поставить с неё ОС на
NUC-1/2/3 (см. [`plan.md`](plan.md), Фаза 1). Основной сценарий — macOS (Apple Silicon
или Intel), альтернативы для Linux и Windows — ниже.

| Параметр | Значение |
| --- | --- |
| Образ | `~/Downloads/debian-13.8.0-amd64-netinst.iso` (758 MiB / 794 820 608 байт) |
| SHA-256 образа | `3770c7a54890f7574a68a8b402e553806a81d6bccfb379554caad3a9a857931e` |
| Носитель | USB-флешка ≥ 1 GiB (всё её содержимое будет уничтожено) |
| Утилита | `dd` (встроен в macOS); альтернативы — Etcher, Rufus |
| Целевая система | Intel NUC8i5BEK2 (тип `nuc1`; остальные ноды — [`hardware.md`](hardware.md)), UEFI, Secure Boot **выключен** |

> `dd` пишет образ блок за блоком, без разметки и без подтверждений.
> Ошибка в номере диска (`disk5` вместо `disk5`) уничтожит данные на нём.
> Поэтому номер диска проверяется **дважды** — по размеру и по признаку
> `external, physical` в выводе `diskutil list`.

## 1. Проверить образ

Образ в `~/Downloads`, размер должен быть ровно `794820608` байт:

```bash
ls -l ~/Downloads/debian-13.8.0-amd64-netinst.iso
shasum -a 256 ~/Downloads/debian-13.8.0-amd64-netinst.iso
```

Сверьте вывод с официальным `SHA256SUMS` (рядом с ISO на зеркале):

```bash
cd ~/Downloads
curl -LO https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/SHA256SUMS
sha256sum -c SHA256SUMS
debian-13.8.0-amd64-netinst.iso: OK
```

Хеши обязаны совпасть посимвольно. Если нет — образ битый, скачайте заново,
запись начинать бессмысленно.

## 2. Определить номер диска флешки

Посмотрите список **до** подключения флешки:

```bash
diskutil list
```

Вставьте флешку и повторите. Появится новый диск вида:

```text
/dev/disk5 (external, physical):
   #:                       TYPE NAME                    SIZE       IDENTIFIER
   0:     FDisk_partition_scheme                        *16.0 GB    disk5
   1:                 DOS_FAT_32 KINGSTON                16.0 GB    disk5s1
```

Показать только внешние физические диски (удобно, если воткнуто несколько флешек):

```bash
diskutil list external physical
```

В примере выше целевое устройство — `/dev/disk5` (не `disk5s1`, не `disk0`, не APFS-`disk3`).
Здесь и далее подставляйте свой номер.

## 3. Размонтировать флешку

```bash
diskutil unmountDisk /dev/disk5
```

Именно `unmountDisk` — **не** `eject`: устройство должно остаться доступным для записи.
Если macOS смонтировала раздел заново, повторите команду (или `diskutil unmount force /dev/disk5`).

## 4. Записать образ

```bash
sudo dd if=~/Downloads/debian-13.8.0-amd64-netinst.iso of=/dev/rdisk5 bs=4m
```

- `of=/dev/rdisk5` — «raw»-устройство: на macOS пишет в разы быстрее, чем `/dev/disk5`.
- `bs=4m` — 4 MiB на блок, заметно ускоряет запись.
- Прогресса у `dd` в macOS нет: нажмите **Ctrl+T** в этом же окне терминала — `dd`
  выведет, сколько байт уже записано.
- Запись 758 MiB на USB 3.0 занимает ~10–60 секунд, на USB 2.0 — несколько минут.
  Прерывать нельзя.

## 5. Сбросить кеш и извлечь

```bash
sync
diskutil eject /dev/disk5
```

macOS может показать окно «The disk you inserted was not readable by this computer» —
это ожидаемо (на флешке ISO9660, а не HFS/APFS). Нажмите **Ignore** (или **Eject**),
данные на носителе при этом не затрагиваются.

## 6. Проверить результат

```bash
diskutil list external physical
```

На флешке будет один раздел размером с образ, а не 16 GB файловая система —
значит запись прошла. Надёжная проверка — только загрузка с этой флешки на NUC.

## Альтернативы `dd`

- **macOS GUI** — [balenaEtcher](https://etcher.balena.io/): `Flash from file` → ISO →
  `Select target` → флешка → `Flash!`. Ничего вводить вручную не нужно, Etcher сам
  отфильтрует системные диски. Raspberry Pi Imager тоже умеет: `Use custom` → ISO.
- **Linux**:

  ```bash
  sudo dd if=debian-13.8.0-amd64-netinst.iso of=/dev/sdX bs=4M status=progress oflag=sync
  ```

  `sdX` — имя **диска** (`lsblk` покажет его), не раздела `sdX1`.
- **Windows** — [Rufus](https://rufus.ie/): выбрать флешку, выбрать ISO, при вопросе
  о режиме — **DD Image mode** (режим ISO для гибридных образов Debian иногда даёт
  незагрузочную флешку). Либо Win32DiskImager.

## Установка с флешки на NUC

1. **BIOS** (F2 при старте): `VT-x`/`VT-d` = **Enabled**, `Secure Boot` = **Disabled**,
   `Fast Boot` = **Disabled**, режим загрузки — UEFI.
2. **F10** при старте → boot menu → выбрать флешку с префиксом `UEFI:`.
3. В инсталляторе Debian (текстовый или графический — оба есть в netinst):
   - язык/локаль — по вкусу, клавиатура `Russian` или `English (US)`;
   - сеть: DHCP. Адреса `192.168.88.11`–`.13` уже зарезервированы на MikroTik за MAC
     `nuc1`/`nuc2`/`nuc3` (см. [`../mikrotik/README.md`](../mikrotik/README.md)), поэтому нода
     сразу получит нужный IP. Если нода получила адрес из пула (`.100–199`) — значит,
     резервация ещё не сделана: переведите её по разделу «Смена IP уже установленной ноды»;
   - hostname: `nuc1` / `nuc2` / `nuc3`, domain — `homelab.local` (или пусто);
   - root: пароль задать; отдельного пользователя создать — в лаборатории это
     `user` (он попадёт в `sudo`);
   - разметка диска: `Guided - use entire disk and set up LVM`, имя VG задать
     **`nuc-vg`** (`Advanced options` → `Configure the Logical Volume Manager`).
     Имя по умолчанию инсталлятор строит из hostname (`nuc1-vg`, `nuc2-vg`, ...),
     а `lvmd` TopoLVM ищет VG по имени из `lvmd.deviceClasses`, поэтому VG должна
     называться **одинаково на всех нодах**
     (см. [`../k8s/storage/topolvm/README.md`](../k8s/storage/topolvm/README.md)).
     Если VG уже создана с другим именем — переименовать: `sudo vgrename <текущее> nuc-vg`;
   - software selection: только **SSH server** + **standard system utilities**
     (никаких desktop-окружений);
   - GRUB — установить в `MBR`/`EFI` раздел системного диска NUC.
4. `netinst` докачивает пакеты из сети — на момент установки интернет и шлюз
   `192.168.88.1` должны быть доступны.
5. Non-free firmware (Wi-Fi/Intel NIC) в Debian 12+ уже включён в стандартный
   netinst-образ, отдельный `-firmware-` ISO не нужен. Если инсталлятор не видит
   сетевую карту — проверьте кабель/линк, а не образ.

Пост-установочная настройка нод (swap off, `overlay`/`br_netfilter`, `sysctl`,
`containerd`, `kubeadm/kubelet/kubectl`) — Фаза 1 в [`plan.md`](plan.md),
пошагово: [`bootstrap-nodes.md`](bootstrap-nodes.md).

## Если что-то пошло не так

| Симптом | Причина и решение |
| --- | --- |
| `dd: /dev/rdisk5: Operation not permitted` | Терминалу нет доступа к диску: System Settings → Privacy & Security → **Full Disk Access** → добавить Terminal/iTerm → перезапустить терминал |
| `dd: /dev/rdisk5: Resource busy` | Раздел смонтирован: `diskutil unmountDisk /dev/disk5`, затем `diskutil unmount force /dev/disk5` |
| `dd: /dev/rdisk5: Invalid argument` | Указан раздел (`disk5s1`/`rdisk5s1`) вместо диска — нужен `/dev/rdisk5` |
| Запись «мгновенная», флешка пустая | Номер диска указывает не на флешку — перепроверьте `diskutil list external physical` |
| NUC не видит флешку в boot menu | Secure Boot/Fast Boot включены, флешка в USB 3.x порту (попробуйте USB 2.0), либо образ записан в ISO-режиме — перезаписать в DD |
| `SHA256SUMS` не совпал | Битый образ или флешка — скачать ISO заново, попробовать другой носитель |
| Инсталлятор падает на «Detect network hardware» | Нет линка/кабеля, либо MAC не в резервации — временно оставить DHCP-пул |

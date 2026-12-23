# TopoLVM — локальные LVM-тома (CSI) на thin-pool `nuc-vg/topolvm_thinpool`

**TopoLVM** (CNCF sandbox) — CSI-плагин, который создаёт под каждый PVC
логический том LVM и отдаёт его поду как локальное хранилище ноды. PV получает
`node affinity`: под с томом планируется только на ту ноду, где этот LV создан.

В этой лаборатории TopoLVM не создаёт ни VG, ни thin-pool: он использует уже
существующий **`nuc-vg/topolvm_thinpool`** (см. «Предварительные требования»).
Плюс: одна LVM-заготовка на нодах и один пул для всех томов. Минус: **ёмкость
пула общая** для всех PVC, поэтому `overprovision-ratio` держится на `1.0`, а
`spare-gb` оставляет запас, чтобы пул не закончился внезапно.

Ограничения: том локальный (пиннится к ноде через `nodeAffinity`), репликации
нет — при потере ноды её тома недоступны, пока данные не восстановят. Для
кэшей, временных и локальных данных это нормально; критичные данные требуют
реплицируемого CSI (в лаборатории не развёрнут).

## Файлы

| Файл | Назначение |
| --- | --- |
| `values.yaml` | Helm values: `lvmd` device-class `lvm-thin` (thin-pool `nuc-vg/topolvm_thinpool`), tolerations на control-plane и `dedicated` (`nuc3`), `controller.replicaCount: 2`, StorageClass `topolvm-thin` |
| `topolvm-smoke2.yaml` | Дымовой тест с жёсткой привязкой пода к ноде: `nodeSelector: kubernetes.io/hostname: nuc1` — проверка, что том (и PV-`nodeAffinity`) создаются на выбранной ноде |

Отдельных манифестов нет: CRD `logicalvolumes.topolvm.io`, RBAC, DaemonSet'ы,
Deployment и StorageClass создаёт сам чарт.

## Схема

```
nuc1 / nuc2 / nuc3   (control-plane + worker)          namespace topolvm-system
  ├── topolvm-controller (Deployment, 2 реплики: nuc1/nuc2) ── csi-provisioner + csi-resizer
  ├── topolvm-lvmd-0     (DaemonSet, hostPID, ×3) ── lvm через nsenter в хост
  ├── topolvm-node       (DaemonSet, CSI node, ×3) ── mount/mkfs, регистрация CSI
  └── LVM: VG nuc-vg
        └── thin-pool topolvm_thinpool
              └── LV <uid>  (том TopoLVM)     --> PV с node affinity
```

Цепочка создания тома:
`PVC (storageClassName: topolvm-thin)` → csi-provisioner в `topolvm-controller`
→ CR `LogicalVolume` (имя = UID) → `lvmd` на выбранной ноде → `lvcreate -V`
в `topolvm_thinpool` → PV с `nodeAffinity` → `topolvm-node` форматирует и
монтирует LV в под.

## Предварительные требования

1. **Helm >= 3.8** и `kubectl >= 1.30` на машине, откуда ставим.

2. **VG `nuc-vg` и thin-pool `topolvm_thinpool` на КАЖДОЙ ноде** — создаются до
   установки чарта:

   ```bash
   sudo pvcreate /dev/sdX
   sudo vgcreate nuc-vg /dev/sdX
   sudo lvcreate --name topolvm_thinpool --size <размер> --thin nuc-vg

   # проверка: тип LV — thin pool (twi) / thin volume (Vwi)
   sudo lvs nuc-vg/topolvm_thinpool
   ```

   > `lvmd` при старте **ищет** пул по имени и падает с `Thin pool not found`,
   > если его нет. Все тома TopoLVM попадают в этот пул, поэтому размер пула и
   > есть общая ёмкость всех PVC (см. `spare-gb`).
   >
   > **Если пул уже создан под другим именем**, переименуйте его на каждой ноде
   > и примените чарт заново (иначе `lvmd` уйдёт в `CrashLoopBackOff`):
   >
   > ```bash
   > sudo lvrename nuc-vg <старое_имя> topolvm_thinpool
   > sudo lvs nuc-vg/topolvm_thinpool
   > ```
   >
   > ```bash
   > cd k8s/storage/topolvm
   > helm upgrade --install topolvm topolvm/topolvm --version 17.4.0 \
   >   --namespace topolvm-system -f values.yaml
   > ```

3. **LVM2 на хостах** (`/sbin/lvm` >= 2.02.163): `sudo apt-get install -y lvm2`
   (обычно уже стоит при установке Debian с LVM). `lvmd` вызывает его через
   `nsenter` в хостовый namespace.

4. **`xfsprogs` на хостах** — StorageClass использует `fsType: xfs`, а форматирует
   том сам kubelet командами с хоста:

   ```bash
   sudo apt-get install --no-install-recommends -y xfsprogs   # если используете xfs
   ```

   Альтернатива — `fsType: ext4` в `values.yaml` (e2fsprogs есть в базе Debian).

5. **kubelet использует `/var/lib/kubelet`** (дефолт kubeadm). При другом
   `--root-dir` задайте `node.kubeletWorkDirectory` в `values.yaml`.

6. **Свободное место в пуле**: посмотреть, сколько осталось (учитываются все
   тонкие тома пула):

   ```bash
   sudo lvs -o lv_name,lv_size,data_percent,metadata_percent nuc-vg
   ```

   > Thin-pool общий для всех PVC: если он закончится, I/O-ошибки получат все
   > тома. Держите `spare-gb` (10 GiB в `values.yaml`) и при необходимости
   > расширяйте пул: `sudo lvextend -l +100%FREE nuc-vg/topolvm_thinpool`
   > (при наличии свободного места в VG).

7. Ноды в лаборатории — control-plane. На нодах из preseed при числе нод ≤ 3
   taint `node-role.kubernetes.io/control-plane:NoSchedule` снимается
   автоматически (`nuc-stack`), но толерансы для `lvmd`, `node` и `controller`
   оставлены в `values.yaml` — для кластера > 3 нод и ручных установок.

8. **Taint `dedicated=blocked:NoSchedule` на `nuc3`**: платформенные
   DaemonSet'ы `lvmd` и `node` имеют в `values.yaml` toleration на `dedicated`
   (`operator: Exists`, `NoSchedule`), поэтому остаются штатными подами `nuc3`
   (`desiredNumberScheduled: 3`, `numberMisscheduled: 0`). У `controller`
   toleration на `dedicated` нет — контроллер работает в 2 репликах на
   `nuc1`/`nuc2` (`controller.replicaCount: 2`), т.к. `nuc3` отгорожена taint и
   мала по памяти.

## Установка

Порядок важен: сначала LVM-заготовка (п. 2), потом чарт.

```bash
helm repo add topolvm https://topolvm.github.io/topolvm
helm repo update

cd k8s/storage/topolvm
helm upgrade --install topolvm topolvm/topolvm --version 17.4.0 \
  --namespace topolvm-system --create-namespace \
  -f values.yaml
```

> `helm upgrade --install` идемпотентен. Версия чарта (`17.4.0`, образ
> `topolvm-with-sidecar:0.43.0`) пиннится; K8s 1.36 поддерживается.
> cert-manager **не требуется**: он нужен только для Pod mutating webhook
> (`webhook.podMutatingWebhook.enabled: false`), который включают вместе с
> `topolvm-scheduler`, а здесь используется storage capacity tracking.

Если в кластере включён Pod Security Admission в режиме `restricted`, помечаем
namespace (lvmd работает как `privileged` c `hostPID`):

```bash
kubectl label namespace topolvm-system \
  pod-security.kubernetes.io/enforce=privileged --overwrite
```

## Проверка

```bash
# поды: контроллер 2/2 (nuc1/nuc2), lvmd и node — по одному на каждой ноде
kubectl -n topolvm-system get pods -o wide

# DaemonSet'ы: desired/current/ready = 3, misscheduled = 0
kubectl -n topolvm-system get ds -o custom-columns='NAME:.metadata.name,DESIRED:.status.desiredNumberScheduled,CURRENT:.status.currentNumberScheduled,READY:.status.numberReady,MISSCHED:.status.numberMisscheduled'

# CRD, CSI-драйвер и StorageClass
kubectl get crd logicalvolumes.topolvm.io
kubectl get csidriver topolvm.io
kubectl get storageclass topolvm-thin

# lvmd стартовал и нашёл thin-pool (ошибок "Thin pool not found" быть не должно)
kubectl -n topolvm-system logs -l app.kubernetes.io/component=lvmd --tail=20
```

Ожидаемо: `topolvm-controller-*` — `Running` со всеми готовыми контейнерами
(`READY 4/4`: topolvm-controller + csi-provisioner + csi-resizer + liveness-probe);
`topolvm-lvmd-0-*` и `topolvm-node-*` — `Running` на каждой ноде; в логах lvmd нет
ошибок про volume group / thin pool; `kubectl get csidriver` показывает `topolvm.io`.

## Дымовой тест (PVC + Pod)

```bash
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: topolvm-smoke
spec:
  storageClassName: topolvm-thin
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 1Gi
---
apiVersion: v1
kind: Pod
metadata:
  name: topolvm-smoke
spec:
  containers:
    - name: app
      image: busybox
      command: ["sh", "-c", "echo ok > /data/probe && sleep 3600"]
      volumeMounts:
        - name: data
          mountPath: /data
  volumes:
    - name: data
      persistentVolumeClaim:
        claimName: topolvm-smoke
EOF

kubectl wait pod --for=condition=Ready topolvm-smoke --timeout=120s
kubectl get pvc topolvm-smoke
```

Проверить на ноде, где запустился под (`kubectl get pod topolvm-smoke -o wide`):
LV создан в thin-pool, его имя — UID ресурса `LogicalVolume`:

```bash
kubectl -n topolvm-system get logicalvolumes
sudo lvs -o lv_name,lv_size,pool_lv nuc-vg
sudo lvdisplay nuc-vg/<lv_name_из_вывода>
```

Ожидаемо: `PVC` — `Bound`; в `kubectl get logicalvolumes` ресурс `Ready` с
`nodeName` той ноды, где под; `lvs` показывает thin-LV с `pool_lv =
topolvm_thinpool`; файл `/data/probe` в поде существует.

Удалить тест:

```bash
kubectl delete pod topolvm-smoke --ignore-not-found --wait=true
kubectl delete pvc topolvm-smoke --ignore-not-found
# после удаления PVC LV должен исчезнуть: sudo lvs nuc-vg
```

### Вариант с привязкой к конкретной ноде

Если нужно убедиться, что том создаётся именно на выбранной ноде (например, на
`nuc1`), примените `topolvm-smoke2.yaml`: у пода задан
`nodeSelector: kubernetes.io/hostname: nuc1`, поэтому с `WaitForFirstConsumer`
планировщик сразу ограничен этой нодой, LV создаётся на ней, а PV получает
`nodeAffinity` на `nuc1`:

```bash
kubectl apply -f topolvm-smoke2.yaml
kubectl wait pod --for=condition=Ready topolvm-smoke2 --timeout=120s

# под и том обязаны быть на nuc1
kubectl get pod topolvm-smoke2 -o wide          # колонка NODE -> nuc1
kubectl -n topolvm-system get logicalvolumes -o wide   # nodeName -> nuc1
```

> В обычных приложениях так делать не нужно (см. «Как выдать том приложению»):
> жёсткий `nodeSelector` отключает балансировку по свободной ёмкости нод.
> Здесь это осознанно — только для проверки привязки тома к ноде.

Удаление — теми же командами с именем `topolvm-smoke2`.

## Как выдать том приложению

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: app-cache
spec:
  storageClassName: topolvm-thin
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 10Gi
```

Требования к потребителю:

- `accessModes: ReadWriteOnce` (или `ReadWriteOncePod`) — том локальный, на другую
  ноду его не смонтировать;
- не задавайте поду `nodeName`/жёсткий `nodeSelector`: с `WaitForFirstConsumer`
  том создаётся на ноде, выбранной планировщиком по свободной ёмкости;
- данные не переживут потерю ноды: том локальный, репликации нет. Критичные
  данные стоит хранить в приложении с собственной репликацией или перенести на
  реплицируемый CSI, когда он появится в кластере.

## Полезные параметры

Device-class (`lvmd.deviceClasses` в `values.yaml`):

| Параметр | Значение здесь | Описание |
| --- | --- | --- |
| `name` | `lvm-thin` | имя класса; на него ссылается StorageClass |
| `volume-group` | `nuc-vg` | VG, в которой создаются LV |
| `type` | `thin` | тонкий том в существующем thin-pool |
| `thin-pool.name` | `topolvm_thinpool` | имя LV пула (не создаётся, только используется) |
| `thin-pool.overprovision-ratio` | `1.0` | множитель «виртуального» размера пула; `1.0` — без overcommit |
| `spare-gb` | `10` | вычитается из отображаемого свободного места (физически не резервируется) |
| `default` | `true` | класс по умолчанию для PVC без явных параметров |

StorageClass `topolvm-thin`:

| Параметр | Описание |
| --- | --- |
| `provisioner` | `topolvm.io` (создаётся чартом) |
| `parameters["topolvm.io/device-class"]` | `lvm-thin` — какой device-class использовать |
| `csi.storage.k8s.io/fstype` | `xfs` (нужен `xfsprogs` на нодах); допустимы `ext4`, `btrfs` |
| `volumeBindingMode` | `WaitForFirstConsumer` — обязателен для локальных томов |
| `allowVolumeExpansion` | `true` — PVC можно расширять (thin-LV «растёт» в пуле) |

## Диагностика и частые проблемы

```bash
kubectl -n topolvm-system logs -l app.kubernetes.io/component=lvmd --tail=50
kubectl -n topolvm-system logs -l app.kubernetes.io/component=node --tail=50
kubectl -n topolvm-system logs deploy/topolvm-controller --tail=50
kubectl -n topolvm-system get logicalvolumes -o wide
kubectl get csistoragecapacities -A          # capacity tracking (по нодам)
kubectl describe pvc <name>; kubectl describe pod <name>
```

- **`lvmd` в CrashLoopBackOff, `Thin pool not found: topolvm_thinpool`** — пула
  нет или имя другое (`sudo lvs nuc-vg`). Создайте пул (раздел «Предварительные
  требования», п. 2) или исправьте `lvmd.deviceClasses[].thin-pool.name`.
- **`volume group not found: nuc-vg`** — на ноде VG называется иначе
  (`nuc1-vg` и т.п.): `sudo vgrename nuc1-vg nuc-vg`.
- **PVC в `Pending` с `waiting for first consumer`** — это нормально, пока нет
  пода: том создаётся при планировании. Создайте под.
- **PVC в `Pending`, под — `FailedScheduling: no capacity`** — на нодах нет
  свободного места по `CSIStorageCapacity` (учитывается `spare-gb`, 10 GiB).
  Проверьте `sudo lvs`, при необходимости расширьте пул.
- **Под в `ContainerCreating`, `mkfs.xfs: not found`** — на ноде нет `xfsprogs`;
  поставьте пакет (п. 4) либо перейдите на `fsType: ext4`.
- **Под не запускается (`untolerated taint`)** — потеряны tolerations; они есть в
  `values.yaml`, примените чарт заново.
- **Алерт `KubeDaemonSetMisScheduled` по `topolvm-system`** — DaemonSet не
  tolerates taint, который есть на ноде (например, `dedicated=blocked` на
  `nuc3`): `desiredNumberScheduled` меньше числа нод, а живой под на
  отгороженной ноде считается misscheduled. Добавьте toleration в
  `values.yaml` и примените чарт заново. При rolling update `topolvm-node`
  может кратковременно упасть (`dial unix /run/topolvm/lvmd.sock: no such file`),
  пока перезапускается `lvmd`; после готовности `lvmd` под перезапускается сам.
- **Тонкий пул заполнен** — I/O-ошибки у всех томов пула:
  `sudo lvs -o lv_name,data_percent nuc-vg`; освободите место или расширьте пул
  `sudo lvextend -l +100%FREE nuc-vg/topolvm_thinpool`.
- **Admission-ошибка `no matches for kind "Certificate"`** — включили
  `webhook.podMutatingWebhook.enabled: true` без cert-manager. Webhook нужен
  только для `topolvm-scheduler`; держите его выключенным.

## Удаление

**Сначала** удалите PVC/PV — иначе LV останутся в пуле (чарт удаляет CRD, и
объекты `LogicalVolume` пропадут без чистки LV):

```bash
# все PVC на классе topolvm-thin
kubectl get pvc -A \
  -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,SC:.spec.storageClassName' \
  | awk 'NR==1 || $3=="topolvm-thin"'

# удалить поштучно (reclaimPolicy=Delete удалит LogicalVolume и LV)
kubectl -n <ns> delete pvc <name>

# убедиться, что LV удалились (тонких томов TopoLVM в пуле не осталось):
sudo lvs nuc-vg
```

Затем снять чарт и namespace:

```bash
helm uninstall topolvm --namespace topolvm-system
kubectl delete namespace topolvm-system --ignore-not-found
# CRD логических томов чарт удаляет вместе с релизом (они в templates/crds);
# если остались — удалите вручную:
kubectl delete crd logicalvolumes.topolvm.io --ignore-not-found
```

> VG `nuc-vg` и thin-pool `topolvm_thinpool` чарт НЕ удаляет — они созданы
> вручную и переживают `helm uninstall`. После удаления всех томов их можно снять:
> `sudo lvremove nuc-vg/topolvm_thinpool`, `sudo vgremove nuc-vg`.

# Design

## Context

См. proposal.md — Why. Фактическое состояние (проверено 21.12.2026):

- `nuc3`: 4 CPU / `3946636Ki` (~3.85 GiB) memory capacity; `nuc1` — 12 GiB,
  `nuc2` — 16 GiB; taint'ы control-plane на всех трёх нодах сняты, поэтому
  прикладные поды планируются на `nuc3` наравне с остальными.
- На `nuc3`: `vmstorage-metrics-2` (~0.55 GiB), `tempo-0` (~50 MiB),
  `keycloak-db-3` (~86 MiB), `registry` (~18 MiB), `kube-apiserver-nuc3`
  (~1.1–1.6 GiB), `etcd`, `cilium-agent` и остальные DaemonSet/control-plane.
- `kube-system/kubelet-config` и `/var/lib/kubelet/config.yaml` на нодах:
  `systemReserved`/`kubeReserved` отсутствуют, `evictionPressureTransitionPeriod:
  0s`, `evictionHard` по умолчанию (`memory.available < 100Mi`); при этом
  `kubepods.slice/memory.max` равен `3946636Ki` (вся память ноды),
  `memory.events max = 194349` — cgroup постоянно упирался в лимит.
- Локальные PVC (TopoLVM, `topolvm-thin-retain`) привязаны к ноде:
  `vmstorage-db-vmstorage-metrics-2` (10Gi, nuc3), `storage-tempo-0` (10Gi,
  nuc3), `registry-data` (20Gi, nuc3), `keycloak-db-3` (1Gi, nuc3).
- IdP Keycloak (`Deployment keycloak`, 1 реплика) 21.12.2026 был в
  `CrashLoopBackOff` (12 рестартов): при `limits.cpu: "1"` холодный старт
  `kc.sh start` (Quarkus build ~92 с + старт Keycloak ~44 с + импорт realm
  ~35 с ≈ 184 с) не укладывался в бюджет `startupProbe` `150 + 5×3 = 165` с.
  Итоговый `k8s/keycloak/deployment.yaml` (`limits cpu "4"`, `memory: 2Gi`,
  `startupProbe` 30/15/5/3 → бюджет 75 с, `readinessProbe.timeoutSeconds: 5`)
  уже применён в кластере (`generation 12`): под на `nuc2` `Running` с 0
  рестартов, холодный старт по статусу пода: `startedAt 01:22:39` →
  `Ready 01:23:24` (~45 с). В `k8s/keycloak/values.yaml` до сих пор
  `resources.limits: cpu "1" / memory 1Gi` (дрейф values vs манифест), а
  комментарий в `deployment.yaml` про «15 + 5·120 = 615 с» устарел; явного
  запрета размещения на `nuc3` у пода нет (только `podAntiAffinity`
  required по hostname против таких же подов).
- Argo CD Applications (`keycloak`, `victoriametrics`, `registry`) синхронизируются
  **вручную** (`argocd app sync <app>`), `prune` не используется; Tempo
  устанавливается Helm-релизом `tempo` (`grafana-community/tempo` 3.2.2,
  `k8s/monitoring/tempo-values.yaml`).
- `kubeadm` v1.36.8, `kubelet-config` ConfigMap — источник KubeletConfiguration
  для join/upgrade; `/var/lib/kubelet/config.yaml` на нодах — его локальная
  копия.

## Goals / Non-Goals

**Goals:**

- гарантировать на `nuc3` запас памяти для control-plane и исключить повторный
  page-cache thrash при штатной нагрузке;
- настроить резервы и пороги вытеснения kubelet воспроизводимо (ConfigMap +
  идемпотентный скрипт на ноду, переживает `kubeadm upgrade`);
- перенести stateful/прикладные нагрузки с `nuc3` с сохранением данных
  (Tempo, registry, VMCluster, CNPG) и закрепить их на `nuc1`/`nuc2`;
- починить и закрепить IdP Keycloak: бюджет ресурсов (`limits 4 CPU/2Gi`),
  `startupProbe` 75 с, синхронизировать `values.yaml` и исключить `nuc3`;
- обновить спеки/README/`docs/plan.md`/`docs/versions.md` и оставить понятный
  откат.

**Non-Goals:**

- апгрейд RAM `nuc3` (вариант 2), перенос `CoreDNS`/`cilium-operator`,
  смена kubelet.conf на VIP, taint'ы control-plane, лимиты памяти для
  `kube-apiserver` — см. «Вне области» proposal.md;
- сборка оптимизированного образа Keycloak (`kc.sh build --optimized`);
- изменение retention/PVC размеров и версий компонентов.

## Целевая среда

- 3× Intel NUC (Debian 13.8, kubeadm/kubelet v1.36.8, control-plane + worker,
  etcd 2/3), Cilium 1.20.5, TopoLVM 0.43.0, CNPG 0.30.0, VictoriaMetrics
  v1.158.0, Tempo 3.2.2/app 3.1.2, registry 2.8.3.
- `nuc3`: 4 CPU / 3.85 GiB, единственный NVMe, LVM VG `nuc-vg` c
  `topolvm_thinpool`.
- Доступ к нодам по SSH (`192.168.88.11–13`), `sudo` без пароля; на
  control-plane нодах есть `/etc/kubernetes/admin.conf` и `kubectl`.

## Пины и поставка (закрытый контур)

- Новых версий образов, чартов и пакетов нет: Tempo остаётся
  `grafana-community/tempo` 3.2.2 / app 3.1.2 (`docs/versions.md`), registry —
  `docker.io/library/registry:2.8.3`, CNPG — PostgreSQL
  `18.7-system-trixie@sha256:aa6122...` (без изменений), VictoriaMetrics
  v1.158.0. Пины не меняются.
- Новые скрипты `k8s/kubelet-resources/patch-kubelet-config.py` и
  `k8s/kubelet-resources/apply-node-config.sh` используют только `python3`,
  `kubectl`, `bash`, уже установленные на нодах/машине оператора; интернет не
  требуется. Образы нод `images/onprem` менять не требуется: новые ноды при
  `kubeadm join` получают KubeletConfiguration из `kubelet-config` ConfigMap.
- Данные registry переносятся локально через `kubectl exec` + `tar` (без
  внешних хранилищ); бэкапы Tempo/registry/Keycloak БД — временные архивы на
  нодах/машине оператора, в git не попадают. Секреты не добавляются.

## Сетевые требования

- IP-план, DNS и порты не меняются: registry остаётся LB-IP
  `192.168.88.210:5000` (Cilium LB IPAM/BGP/L2 переанонсирует под на `nuc1`),
  Tempo — `tempo.monitoring.svc:4317/3200` (ClusterIP), Keycloak —
  `192.168.88.211` / `sso.homelab.lan`, CNPG — внутренние Service'ы
  `keycloak-db-rw/-ro`.
- Внутренний трафик control-plane/etcd/overlay — приватная сеть
  `10.10.200.0/24`; при переносах PVC данные копируются между нодами по
  существующей сети (SSH/поды), новых подсетей/правил firewall нет.
- VIP API `192.168.88.2:6443` не затрагивается; рестарт kubelet на
  control-plane ноде выполняется по одной ноде, чтобы сохранять кворум etcd
  2/3.

## Decisions

### D1. Значения резервов и порогов kubelet

Единая KubeletConfiguration для всех трёх нод (кластерный
`kube-system/kubelet-config` — источник для kubeadm):

```yaml
systemReserved:
  cpu: 250m
  memory: 512Mi
  ephemeral-storage: 1Gi
kubeReserved:
  cpu: 500m
  memory: 512Mi
  ephemeral-storage: 1Gi
evictionHard:
  memory.available: 300Mi
  nodefs.available: 10%
  imagefs.available: 15%
evictionSoft:
  memory.available: 500Mi
evictionSoftGracePeriod:
  memory.available: 1m
evictionPressureTransitionPeriod: 30s
```

Почему так:

- `systemReserved` + `kubeReserved` = 1 GiB памяти: защищает system.slice
  (systemd/journald/networkd, ~150–250 MiB) и kube.slice
  (kubelet/containerd/shim, ~250–350 MiB наблюдаемо) от вытеснения подами;
  для `nuc1`/`nuc2` (12/16 GiB) эти же абсолютные значения — малая доля и
  безопасны; одна ConfigMap на кластер проще, чем per-node конфиги.
- На `nuc3` allocatable memory станет
  `3946636Ki − 512Mi − 512Mi − 300Mi = 2590860Ki` (~2.47 GiB), а
  `kubepods.slice/memory.max` — `3946636Ki − 512Mi − 512Mi = 2898060Ki`
  (`2967613440` байт). После переноса нагрузок working set подов на `nuc3`
  составит ~1.9 GiB — остаётся ~0.8 GiB запаса на page cache и всплески
  `kube-apiserver`.
- `evictionHard memory.available: 300Mi` (вместо дефолтных 100Mi) заставляет
  kubelet раньше вытеснять поды по host-давлению; `evictionSoft 500Mi` с
  grace `1m` даёт мягкую реакцию до жёсткого порога.
- Альтернатива «per-node значения» (больше резервов на `nuc1`/`nuc2`)
  отвергнута: усложняет раскатку и переживание `kubeadm upgrade`, выигрыша
  нет — на больших нодах 1 GiB резерва незаметен.
- Применение: `patch-kubelet-config.py` патчит `kube-system/kubelet-config`
  (идемпотентно, бэкап в `/tmp/kubelet-config-<ts>.yaml`), затем
  `apply-node-config.sh` на каждой ноде берёт `data.kubelet` из ConfigMap
  (`/etc/kubernetes/admin.conf`), бэкапит и атомарно заменяет
  `/var/lib/kubelet/config.yaml`, перезапускает kubelet и проверяет
  `Ready`/allocatable/`memory.max`. `kubeadm upgrade` в дальнейшем
  подхватывает значения из ConfigMap.

### D2. Освобождение памяти на nuc3: VMCluster vmstorage 3 → 2

- `k8s/monitoring/victoriametrics.yaml`: `vmstorage.replicaCount: 2`,
  добавляется `nodeAffinity` только на `nuc1`/`nuc2` (как у
  `vminsert`/`vmselect`), `podAntiAffinity` required по hostname сохраняется,
  `replicationFactor: 2` и PVC 10Gi не меняются.
- Освобождает ~550 MiB (самый крупный потребитель на `nuc3`); остаются
  `vmstorage-metrics-0` (`nuc2`) и `vmstorage-metrics-1` (`nuc1`) — оба
  держат полный набор серий при RF2 на двух нодах; потеря любой одной ноды
  оставляет вторую с данными. Trade-off: при отказе одного из двух
  vmstorage запись идёт без второй реплики до его возврата (нет третьего
  узла для кворума репликации). Это осознанная плата за 4 GiB `nuc3`;
  возврат третьего vmstorage — после апгрейда RAM (вне области).
- Старый PVC `vmstorage-db-vmstorage-metrics-2` на `nuc3` остаётся
  `Released`/retain как страховка до проверки, затем удаляется вручную.

### D3. Tempo: перенос `nuc3` → `nuc2` с сохранением трейсов

- `k8s/monitoring/tempo-values.yaml`: `nodeSelector
  kubernetes.io/hostname: nuc2` (у `nuc2` 16 GiB и свободно ~10 GiB);
  chart/values/retention не меняются.
- Перенос данных (PVC `storage-tempo-0`, ~0.75 GiB занято):
  1. до изменений снять tar-архив `/var/tempo/traces` из пода `tempo-0`
     (`kubectl exec ... tar -C /var/tempo/traces -cf - . > /tmp/tempo-traces-<ts>.tar`)
     и зафиксировать существующий `trace_id` для проверки;
  2. обновить `tempo-values.yaml` и выполнить `helm upgrade --install tempo
     ... --version 3.2.2` (после merge PR в main; чарт из `/opt/offline/charts/
     tempo-3.2.2.tgz` в закрытом контуре);
  3. удалить старый PVC `storage-tempo-0` (PV остаётся `Released` на `nuc3`
     как резервная копия), дождаться, пока StatefulSet создаст PVC на `nuc2`
     (WaitForFirstConsumer + nodeSelector `nuc2`);
  4. восстановить архив в новый под `tempo-0` и проверить `/ready`,
     `trace_id` и новые трейсы через OTLP.
- Альтернатива «потерять трейсы» отвергнута: объём мал, архив/restore
  занимает минуты.

### D4. Registry: перенос `nuc3` → `nuc1` с сохранением образов

- `k8s/registry/registry.yaml`: `nodeSelector kubernetes.io/hostname: nuc1`;
  PVC `registry-data` (20Gi, `topolvm-thin-retain`) и Service LB-IP
  `192.168.88.210:5000` без изменений; `strategy: Recreate` сохраняется.
- Перенос данных (~5.4 GiB):
  1. зафиксировать sha256 списка репозиториев
     `curl -s http://192.168.88.210:5000/v2/_catalog | jq -r '.repositories | sort[]' | sha256sum`;
  2. снять tar-архив `/var/lib/registry` из пода registry (файл на машине
     оператора/в `/var/backups` на ноде) и проверить `tar -tf`;
  3. обновить манифест (nodeSelector `nuc1`) и синхронизировать Application
     `registry` (`argocd app sync registry`, без prune); старый под
     останавливается, PVC удаляется (PV `Released` остаётся на `nuc3` как
     бэкап), новый PVC создаётся на `nuc1` (новая LV в thin-pool `nuc1`);
  4. восстановить архив в новый под, проверить sha256 каталога, HTTP
     `http://192.168.88.210:5000/v2/_catalog` и `docker pull`/`crictl pull`
     тестового образа;
  5. удалить старый `Released` PV на `nuc3` только после успешной проверки.
- Во время переезда registry недоступен (единый pod, Recreate); это
  плановое окно, на работу уже запущенных подов не влияет. Альтернатива
  «пересоздать PVC и заново залить образы» отвергнута: дольше и требует
  внешних источников образов.

### D5. CNPG `keycloak-db`: 3 → 2 инстанса на `nuc1`/`nuc2`

- `k8s/keycloak/db-cluster.yaml`: `instances: 2`; `synchronous.number: 1`
  (при 2 инстансах — primary + 1 синхронный standby, `method: any`,
  `dataDurability: preferred` сохраняются); в `affinity` добавляется
  `nodeAffinity` с `kubernetes.io/hostname In [nuc1, nuc2]`, анти-аффинити
  required сохраняется.
- Перед изменением: логический бэкап существующим способом из
  `k8s/keycloak/README.md` (`pg_dump -U keycloak -Fc keycloak`) и проверка,
  что primary не на `nuc3`; если primary на `nuc3` — дождаться/выполнить
  штатный switchover CNPG до уменьшения (данные не теряются, реплики
  синхронные).
- После синхронизации Application `keycloak` (без prune): `keycloak-db-3`
  удаляется CNPG, остаются `keycloak-db-1`/`-2` на `nuc1`/`nuc2`; PVC
  `keycloak-db-3` и его PV сохраняются до проверки, затем удаляются вручную.
  HA сохраняется: потеря любой одной из двух нод не теряет данные (вторая
  реплика подхватывает primary), но без третьего «свидетеля» — осознанный
  trade-off ради памяти `nuc3`.

### D6. Закрепление размещения и защита от возврата на nuc3

- Для всех перенесённых workload'ов прописываются явные ограничения:
  `nodeAffinity`/`nodeSelector` `nuc1`/`nuc2` в манифестах выше.
- `nuc3` не получает taint (вне области): защита от повторного заселения —
  ограничения в манифестах + уменьшенный allocatable (`2590860Ki`) после D1,
  который scheduler учитывает при размещении новых подов.
- Обновляются комментарии в `apps/{keycloak,registry,victoriametrics}/application.yaml`
  и README компонентов, чтобы ручные синхронизации без prune оставались
  очевидными.

### D7. Документация и новый компонент

- `k8s/kubelet-resources/README.md` по шаблону `.clinerules/IaC.md`:
  файлы, предусловия, установка (ConfigMap → ноды по одной), проверка с
  «Ожидаемо», параметры, диагностика, удаление/откат.
- Обновить `k8s/monitoring/README.md`, `k8s/registry/README.md`,
  `k8s/keycloak/README.md`, `docs/plan.md` (текущее состояние/ёмкость,
  размещение vmstorage/Tempo/registry/БД, резервы kubelet),
  `docs/versions.md` (запись в журнал проверок с датой/командами, новых
  пинов нет).

### D8. IdP Keycloak: ресурсы, пробы и закрепление на `nuc1`/`nuc2`

- `k8s/keycloak/deployment.yaml`:
  - `spec.template.spec.affinity.nodeAffinity` с
    `requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms` по
    `kubernetes.io/hostname In [nuc1, nuc2]`; существующий `podAntiAffinity`
    required по hostname сохраняется;
  - `containers[0].resources`: `requests: cpu 250m, memory 512Mi`;
    `limits: cpu "4", memory 2Gi`;
  - `startupProbe`: `initialDelaySeconds: 30`, `periodSeconds: 15`,
    `timeoutSeconds: 5`, `failureThreshold: 3` (бюджет `30 + 15×3 = 75` с);
    `readinessProbe.timeoutSeconds: 5`; `livenessProbe` без изменений
    (10/5/3);
  - обновить комментарий: фактический бюджет пробы 75 с и измеренный холодный
    старт ~45 с вместо устаревшего «15 + 5·120 = 615 с (~10 мин)».
- `k8s/keycloak/values.yaml`: `resources` привести к тем же значениям
  (`requests 250m/512Mi`, `limits cpu "4"/memory 2Gi`) — сейчас там дрейф
  `cpu "1"`/`memory 1Gi`.
- Почему так:
  - холодный старт `start` без `--optimized` пересобирает Quarkus-образ;
    при `limits.cpu: "1"` сборка упиралась в потолок (1003m в `kubectl top`) и
    занимала ~92 с, итого ~184 с против бюджета 165 с — отсюда
    `CrashLoopBackOff`; CPU-лимит `4` (равен размеру ноды) снимает троттлинг,
    старт сокращается до ~45 с (наблюдение 21.12.2026) и укладывается в 75 с;
  - `requests` не меняются (250m/512Mi) — планировщик резервирует столько же,
    сколько раньше; лимит памяти `2Gi` — запас над наблюдённым потреблением
    (~537 MiB после старта) на всплески сборки/импорта;
  - на `nuc3` после D1 allocatable `2590860Ki` (~2.47 GiB), а один лимит пода
    IdP `2Gi` + page cache снова приведут к memory thrash, поэтому
    `nodeAffinity` жёстко закрепляет IdP на `nuc1`/`nuc2`; на `nuc1`/`nuc2`
    запас 6–10 GiB — лимит 2Gi безопасен;
  - альтернатива «оставить `limits.cpu: "1"` и только увеличить бюджет
    `startupProbe`» отвергнута: старт оставался бы ~184 с — долгое окно
    недоступности входа при каждом холодном старте/переезде пода;
  - проверка: `kubectl -n keycloak rollout restart deploy/keycloak` →
    `rollout status` успешен, `restartCount = 0`,
    `curl .../openid-configuration` → `200`.
- Откат: вернуть `deployment.yaml`/`values.yaml` в исходное состояние,
  синхронизировать Argo (`argocd app sync keycloak` без prune) или
  `kubectl apply -f k8s/keycloak/deployment.yaml`.

## Риски / Trade-offs

- [Кворум etcd при рестарте kubelet] → рестарт kubelet по одной
  control-plane ноде (`nuc1` → `nuc2` → `nuc3`), между нодами проверять
  `etcdctl endpoint health`/`member list` (3 `started`) и `kubectl get nodes`
  (все `Ready`); не запускать `apply-node-config.sh` на двух нодах
  одновременно.
- [Применение резервов на `nuc3` до освобождения памяти усугубит thrash] →
  строгий порядок Migration Plan: сначала перенос workload'ов и проверка
  `kubepods.current < 2967613440`/`MemAvailable ≥ 1 GiB`, только потом
  `apply-node-config.sh` на `nuc3`; при невыполнении условия остановиться.
- [TopoLVM без репликации: потеря данных при удалении PVC/PV] → всегда
  сначала tar-бэкап (Tempo/registry) или `pg_dump` (БД), старые PV оставлять
  `Released` до проверки новых подов/данных, удалять PV вручную после
  подтверждения; Argo sync только без `prune`.
- [Registry недоступен во время переезда] → плановое окно, предупредить
  потребителей; образы уже запечены в containerd нод, новые pull/push
  временно невозможны; проверить каталог и pull после восстановления.
- [Tempo недоступен во время переезда] → OTLP-клиенты/otel-gateway буферизуют
  или теряют часть трейсов за окно; проверить `/ready` и новые трейсы после
  восстановления; архив старого PVC хранится до подтверждения.
- [Уменьшение vmstorage 3 → 2 и CNPG 3 → 2 снижает отказоустойчивость
  контура] → зафиксировано в спеках/README; потеря любой одной ноды не теряет
  данные (RF2 на двух vmstorage, синхронная реплика в CNPG), но деградация
  при повторном отказе до восстановления возможна; возврат третьих реплик —
  после апгрейда RAM `nuc3`.
- [Повторение memory thrash при будущих всплесках] → резервы и пороги
  вытеснения + еженедельная/пост-инцидентная проверка счётчика
  `memory.events max` и `MemAvailable` на `nuc3` (сценарий спеки).
- [`kubeadm upgrade` перезапишет локальный `config.yaml`] → источник истины
  обновлён в `kube-system/kubelet-config`; после апгрейда проверять
  `systemReserved`/`allocatable` на нодах.
- [IdP Keycloak на `nuc3` с лимитом `2Gi` повторит memory thrash] → в
  `deployment.yaml` жёсткий `nodeAffinity` `nuc1`/`nuc2` (сценарий спеки
  «IdP Keycloak работает на nuc1 или nuc2»), проверка после каждой
  синхронизации Argo.
- [`startupProbe` 75 с снова станет узким местом при холодном старте] → перед
  приёмкой `rollout restart deploy/keycloak` с проверкой `restartCount = 0`;
  если старт превысит 75 с (например, из-за импорта realm на медленной БД) —
  поднять `failureThreshold`/`periodSeconds`, а не оставлять
  `CrashLoopBackOff`.
- [Дрейф `values.yaml` vs `deployment.yaml`] → в `k8s/keycloak/values.yaml`
  синхронизировать `resources` с raw-манифестом; README/`docs/plan.md`
  обновляются в фазе доводки.

## Порядок применения и откат

Предусловия: PR с изменениями смержен в `main` (правило репозитория — только
через PR); все ноды `Ready`, etcd healthy 3/3; Argo CD приложения
синхронизируются вручную без prune; снят бэкап etcd и логический бэкап
`keycloak-db`; зафиксированы baseline: sha256 каталога registry, `trace_id`
Tempo, `kubectl top node nuc3`, `/proc/meminfo` и `memory.events`.

1. **IdP Keycloak: ресурсы, пробы и `nodeAffinity`**: `argocd app sync
   keycloak` (без prune) после merge PR (или `kubectl apply -f
   k8s/keycloak/deployment.yaml` в окно) → `kubectl -n keycloak rollout status
   deploy/keycloak --timeout=120s` → `successfully rolled out`; проверить
   `kubectl -n keycloak get pod -l app.kubernetes.io/name=keycloakx -o
   custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
   → `Running` на `nuc1`/`nuc2` (не `nuc3`), `restartCount = 0`, `curl
   .../openid-configuration` → `200`.
2. **Tempo → `nuc2`**: tar-бэкап трейсов → `helm upgrade --install tempo`
   с новым `nodeSelector` (или `kubectl apply` манифестов после PR) → удалить
   старый PVC (PV retain) → дождаться PVC на `nuc2` → restore tar → проверить
   `/ready`, `trace_id`, новые трейсы.
3. **Registry → `nuc1`**: tar-бэкап данных + sha256 каталога → `argocd app
   sync registry` (без prune) с новым `nodeSelector` → удалить старый PVC
   (PV retain) → новый PVC на `nuc1` → restore tar → сверить sha256 каталога,
   `http://192.168.88.210:5000/v2/_catalog`, pull тестового образа.
4. **CNPG `keycloak-db` 3 → 2**: бэкап `pg_dump` → проверить primary →
   `argocd app sync keycloak` (без prune) → дождаться 2 инстансов `Running`
   на `nuc1`/`nuc2`, `Cluster in healthy state` → проверить IdP/Admin API.
5. **VMCluster `vmstorage` 3 → 2**: `argocd app sync victoriametrics` (без
   prune) → дождаться 2 подов `Running` на `nuc1`/`nuc2` → проверить
   `vmselect` (`query=up` → `success`), `vminsert`/`remote_write`, отсутствие
   подов vmstorage на `nuc3`.
6. **Проверка освобождения `nuc3`**: `kubectl top node nuc3`,
   `ssh nuc3 cat /sys/fs/cgroup/kubepods.slice/memory.current` (должно быть
   ниже `2967613440` с запасом) и `MemAvailable ≥ 1 GiB`; иначе остановиться
   и разобраться до применения резервов.
7. **Резервы kubelet**:
   `python3 k8s/kubelet-resources/patch-kubelet-config.py`;
   `ssh 192.168.88.11 'sudo bash /tmp/apply-node-config.sh'` → проверить
   `Ready`, etcd 3/3; повторить для `nuc2`; затем для `nuc3`; проверить
   `kubectl get node nuc3 -o jsonpath='{.status.allocatable.memory}'` →
   `2590860Ki`, `memory.max` → `2967613440`, `MemAvailable ≥ 500 MiB`,
   `memory.events max` не растёт.
8. **Доводка**: обновить README/`docs/plan.md`/`docs/versions.md`, закрыть
   tasks.md, выполнить `openspec validate --all --strict`, архивировать
   change после ревью PR.

Откат:

- Резервы kubelet: на каждой ноде восстановить
  `/var/backups/kubelet-resources-<ts>/config.yaml` и перезапустить kubelet
  (по одной ноде); вернуть `kubelet-config` ConfigMap из
  `/tmp/kubelet-config-<ts>.yaml`.
- IdP Keycloak: вернуть `k8s/keycloak/deployment.yaml` и `values.yaml` из git
  (revert), `argocd app sync keycloak` без prune или
  `kubectl apply -f k8s/keycloak/deployment.yaml`.
- Workload'ы: вернуть манифесты/values в исходное состояние, синхронизировать
  Argo (без prune) и Helm; старые PVC/PV на `nuc3` не удалять до финальной
  приёмки — при откате они позволяют вернуть поды на `nuc3` (для Tempo/
  registry — восстановить из tar-бэкапа, если новый PVC уже создан).
- Что остаётся после отката: старые PV на `nuc3` (`Released`), новые PV на
  `nuc1`/`nuc2` (после удаления подов), tar-бэкапы в `/var/backups`/`/tmp`,
  `pg_dump`-дамп БД, бэкапы ConfigMap/kubelet config; удалить их вручную
  после решения.

## Проверка принципов проекта

| Гейт (.clinerules/SDD.md) | Статус |
| --- | --- |
| Идемпотентность | да: `patch-kubelet-config.py` и `apply-node-config.sh` проверяют текущее состояние и не меняют файл при совпадении; `kubectl apply`/`helm upgrade --install`/Argo sync без prune идемпотентны |
| Секреты вне git | да: новых секретов нет; дампы/бэкапы БД и tar-архивы — только на нодах/машине оператора, не в git |
| Пины версий | новых пинов нет: Tempo 3.2.2/3.1.2, registry 2.8.3, VictoriaMetrics v1.158.0, CNPG/PostgreSQL 18.7 — как в `docs/versions.md` |
| Закрытый контур | да: новых образов/чартов/пакетов нет; скрипты используют локальные `python3`/`kubectl`/`bash`, чарт Tempo — из `/opt/offline/charts/tempo-3.2.2.tgz` |
| IP-план | да: IP-план, DNS, LB-IP `192.168.88.210/211`, порты не меняются |
| Ёмкость nuc3 | да: с `nuc3` уходит ~700 MiB, резервируется 1 GiB, allocatable `2590860Ki`; на `nuc1`/`nuc2` добавляется ~700 MiB при запасе 6–10 GiB; IdP Keycloak (`requests 512Mi`/`limits 2Gi`) закрепляется на `nuc1`/`nuc2` через `nodeAffinity` |
| Кворум etcd | да: kubelet перезапускается по одной control-plane ноде, между шагами проверяются `etcdctl` и `kubectl get nodes` |
| TopoLVM | да: локальные тома не реплицируются — перенос через tar/restore с сохранением старых PV `Released` до проверки; sync Argo без prune |
| Откат | да: бэкапы конфигов и PVC/БД, возврат манифестов/values; перечислено, что остаётся после отката |

## Open Questions

- Возврат третьего `vmstorage` и третьего инстанса CNPG после апгрейда RAM
  `nuc3` до 16 GB — отдельный change (вариант 2 из диагностики инцидента).

# Proposal

## Why

21.12.2026 нода `nuc3` (4 CPU / ~3.9 GiB) дважды уходила в `NodeNotReady`:
`kubepods.slice` упирался в `memory.max` (`memory.events max = 194349`), ядро
бесконечно вытесняло page cache контейнеров. За 3 минуты нода прочитала с NVMe
~97 GB, `iowait` занял ~73% CPU, `etcd` получил `slow fdatasync` до 8 с, а
локальные `kubelet`/`kube-apiserver` зависли настолько, что liveness-проба
убила `kube-apiserver` и `NodeNotReady` зафиксировал кластер.

Причина — на самой маленькой control-plane ноде одновременно работают
`vmstorage-metrics-2`, `tempo-0`, `keycloak-db-3`, `registry` и
`kube-apiserver` (~1.1–1.6 GiB), а у kubelet нет резервов памяти и порогов
вытеснения: `systemReserved = 0`, `kubeReserved = 0`, `evictionHard` по
умолчанию `memory.available < 100Mi`.

Отдельно в том же окне проявился отказ IdP Keycloak: под
`keycloak-5476df84b8-jsqfc` ушёл в `CrashLoopBackOff` (12 рестартов). При
`resources.limits.cpu: "1"` холодный старт `kc.sh start` (пересборка
Quarkus-образа ~92 с + старт Keycloak ~44 с + импорт realm ~35 с ≈ 184 с) не
укладывался в бюджет `startupProbe` (`150 + 5×3 = 165` с) — kubelet убивал
под за секунду до готовности. Итоговый манифест `k8s/keycloak/deployment.yaml`
(`limits cpu "4"`, `memory: 2Gi`, `startupProbe` 30/15/5/3, бюджет 75 с) уже
применён в кластере: холодный старт с 4 CPU занимает ~45 с, под `Running` на
`nuc2` с 0 рестартов. Поскольку лимит памяти IdP теперь `2Gi`, а allocatable
`nuc3` после резервов kubelet — `2590860Ki`, IdP тоже обязан быть закреплён
на `nuc1`/`nuc2` (сейчас у пода только анти-аффинити, и планировщик может
отправить его на `nuc3`).

## What Changes

- Настроить резервы и пороги вытеснения kubelet на всех трёх нодах через
  `kube-system/kubelet-config` и `/var/lib/kubelet/config.yaml`
  (`systemReserved`, `kubeReserved`, `evictionHard`/`evictionSoft`,
  `evictionPressureTransitionPeriod`) с идемпотентным применением по одной
  ноде.
- Освободить память на `nuc3`:
  - уменьшить `VMCluster metrics`: `vmstorage` 3 → 2 реплики на `nuc1`/`nuc2`
    (локальный PVC `vmstorage-metrics-2` на `nuc3` выводится из работы,
    `replicationFactor: 2` сохраняется);
  - перенести `tempo-0` (Helm values) с PVC на `nuc2` с сохранением истории
    трейсов;
  - перенести `registry` (Deployment + PVC `registry-data` 20Gi) на `nuc1` с
    сохранением образов;
  - уменьшить CNPG `Cluster keycloak-db` 3 → 2 инстанса (убрать инстанс на
    `nuc3`, оставить `nuc1`/`nuc2`) с сохранением данных и HA.
- Закрепить размещение перечисленных нагрузок только на `nuc1`/`nuc2`
  (`nodeAffinity`/`nodeSelector`), чтобы они не вернулись на `nuc3`.
- Починить и закрепить `Deployment keycloak` (`k8s/keycloak/deployment.yaml`):
  бюджет ресурсов `requests cpu 250m / memory 512Mi`, `limits cpu "4" /
  memory 2Gi`; `startupProbe` `initialDelaySeconds: 30`,
  `periodSeconds: 15`, `timeoutSeconds: 5`, `failureThreshold: 3`;
  `readinessProbe.timeoutSeconds: 5`; `nodeAffinity` только на `nuc1`/`nuc2`;
  синхронизировать `resources` в `k8s/keycloak/values.yaml` и комментарии/
  README (фактический бюджет пробы 75 с, холодный старт ~45 с).
- Добавить компонент `k8s/kubelet-resources/` (скрипты патча ConfigMap и
  применения на ноду, README по шаблону) и обновить README/`docs/plan.md`/
  `docs/versions.md`.

## Capabilities

### New Capabilities

- `cluster/node-memory-resilience`: резервы памяти/CPU и пороги вытеснения
  kubelet на всех нодах, гарантированный запас памяти на `nuc3` и запрет
  размещения прикладных/stateful-нагрузок и IdP Keycloak на этой ноде.

### Modified Capabilities

- `observability/alerting-resilience`: хранилище метрик — 2 экземпляра
  `vmstorage` на `nuc1`/`nuc2` (вместо 3 на трёх нодах) при
  `replicationFactor: 2`.
- `observability/centralized-telemetry`: число подов `vmstorage` (2 на
  `nuc1`/`nuc2`) и размещение PVC Tempo на `nuc2` вместо `nuc3`.
- `access/developer-access`: ёмкость компонентов IdP — 2 инстанса СУБД на
  `nuc1`/`nuc2` вместо 3 с размещением на `nuc3`; бюджет ресурсов, пробы и
  размещение Deployment `keycloak` (`limits 4 CPU/2Gi`, `startupProbe` 75 с,
  `nodeAffinity` `nuc1`/`nuc2`).

## Impact

- затрагиваемые пути репозитория: `k8s/kubelet-resources/` (новый компонент:
  скрипты + README), `k8s/monitoring/victoriametrics.yaml`,
  `k8s/monitoring/tempo-values.yaml`, `k8s/monitoring/README.md`,
  `k8s/registry/registry.yaml`, `k8s/registry/README.md`,
  `apps/registry/application.yaml` (комментарий), `k8s/keycloak/db-cluster.yaml`,
  `k8s/keycloak/deployment.yaml`, `k8s/keycloak/values.yaml`,
  `k8s/keycloak/README.md`, `apps/keycloak/application.yaml` (комментарий),
  `docs/plan.md`, `docs/versions.md`; канонические спеки меняются архивацией
  change.
- внешние эффекты: DNS-имена, LB-IP (`192.168.88.210` registry),
  порты и IP-план не меняются; `registry` продолжает отдаваться по
  `192.168.88.210:5000`, Tempo — `tempo.monitoring.svc:4317/3200`,
  Keycloak — через существующий Service/CNPG; kubelet перезапускается по
  одной control-plane ноде (кворум etcd 2/3 сохраняется); новые PVC на
  TopoLVM создаются на `nuc1`/`nuc2`, старые локальные PV на `nuc3`
  сохраняются до проверки и затем удаляются вручную.
- ёмкость: с `nuc3` уходит ~700 MiB working set, резервируется 1 GiB
  (`systemReserved 512Mi + kubeReserved 512Mi`), allocatable memory становится
  `2590860Ki` (~2.47 GiB); на `nuc1`/`nuc2` добавляется ~700 MiB суммарно
  (запас 6–10 GiB на каждой), а IdP Keycloak с `requests 512Mi`/`limits 2Gi`
  закрепляется на `nuc1`/`nuc2` (`nuc1` — 12 GiB, `nuc2` — 16 GiB).

## Вне области

- Сборка оптимизированного образа Keycloak (`kc.sh build` + запуск с
  `--optimized`), чтобы убрать пересборку Quarkus-образа на каждом старте, —
  отдельная оптимизация (сначала достаточно бюджета `startupProbe` 75 с и
  4 CPU).
- Апгрейд RAM `nuc3` до 16 GB (вариант 2) — отдельный change после проверки
  эффекта этого.
- Перенос `CoreDNS`, `cilium-operator` и других служебных подов с `nuc3`;
  изменение числа реплик CoreDNS.
- Настройка `kubelet.conf` на VIP `192.168.88.2:6443` вместо локального
  apiserver (вариант 4) и taint'ы control-plane.
- Введение лимитов памяти для `kube-apiserver` / остальных control-plane
  static-подов и правка `kubeadm-config`.
- Изменение retention/размера PVC мониторинга и registry, перевод TopoLVM на
  реплицируемое хранилище.

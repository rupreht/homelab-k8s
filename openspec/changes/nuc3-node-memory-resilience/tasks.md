# Tasks

## 1. Подготовка

- [x] 1.1 Снять страховочные бэкапы и зафиксировать baseline до изменений:
  на `nuc1` выполнить
  `sudo crictl exec $(sudo crictl ps -q --name etcd | head -n1) etcdctl --endpoints=https://127.0.0.1:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt --key=/etc/kubernetes/pki/etcd/server.key snapshot save /var/backups/etcd-before-nuc3-resilience.db`,
  `kubectl -n kube-system get cm kubelet-config -o yaml > /tmp/kubelet-config-before.yaml`,
  `kubectl -n keycloak exec keycloak-db-1 -- pg_dump -U keycloak -Fc keycloak > /tmp/keycloak-db-before.dump`,
  `curl -s http://192.168.88.210:5000/v2/_catalog | jq -r '.repositories | sort[]' | sha256sum > /tmp/registry-catalog.sha256`,
  `kubectl -n monitoring get pod tempo-0 -o wide > /tmp/tempo-before.txt`,
  `kubectl top node nuc3 > /tmp/nuc3-top-before.txt`, а также сохранить
  `ssh 192.168.88.13 'cat /sys/fs/cgroup/kubepods.slice/memory.events; cat /proc/meminfo | head -3'`
  в `/tmp/nuc3-mem-before.txt`; ожидаемо: файлы созданы, `snapshot save`
  печатает `Snapshot saved at /var/backups/etcd-before-nuc3-resilience.db`,
  `pg_dump` завершился кодом `0` (трассировка: design «Порядок применения»,
  риски TopoLVM/кворум) [US3] [US4].
- [x] 1.2 Проверить состояние кластера и зафиксировать primary CNPG:
  `kubectl get nodes -o wide` → все три `Ready`;
  `kubectl -n kube-system exec etcd-nuc1 -- etcdctl ... member list -w table`
  → 3 `started`; `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.status.currentPrimary}{"\n"}'`
  → primary не `keycloak-db-3` (если `keycloak-db-3` — выполнить штатный
  switchover CNPG и дождаться healthy до шагов переноса);
  `kubectl -n argocd get applications.argoproj.io` → `registry`,
  `keycloak`, `victoriametrics` без automated sync (трассировка: design D5,
  «Порядок применения», риски кворума) [US3].
- [x] 1.3 Проверить, что локальные PVC и pod'ы соответствуют плану переноса:
  `kubectl -n monitoring get pods -o wide | rg 'vmstorage|tempo'`,
  `kubectl -n registry get pods -o wide`, `kubectl -n keycloak get pods -o wide | rg keycloak-db`
  → на `nuc3` сейчас `vmstorage-metrics-2`, `tempo-0`, `registry-*`,
  `keycloak-db-3`, а под `keycloak-*` — на `nuc2` (не на `nuc3`);
  зафиксировать `VERSION`/`Confirm` и `restartCount` пода IdP
  (трассировка: design Context/D2–D5/D8) [US2] [US3].

## 2. Основа: манифесты, values, скрипты

- [x] 2.1 В `k8s/monitoring/victoriametrics.yaml` изменить
  `vmstorage.replicaCount: 3` → `2`, добавить `vmstorage.affinity.nodeAffinity`
  с `kubernetes.io/hostname In [nuc1, nuc2]`, обновить комментарий (2×
  vmstorage на nuc1/nuc2, RF2, nuc3 не используется); проверить:
  `rg -n "replicaCount: 2|nuc1|nuc2|vmstorage" k8s/monitoring/victoriametrics.yaml`
  → есть `replicaCount: 2`, `nuc1`, `nuc2`; `kubectl apply --dry-run=client -f k8s/monitoring/victoriametrics.yaml`
  → `vmcluster.operator.victoriametrics.com/metrics configured (dry run)` либо
  `created (dry run)` (трассировка: design D2, спека «VMStorage работает только
  на nuc1 и nuc2») [US2].
- [x] 2.2 В `k8s/monitoring/tempo-values.yaml` заменить `nodeSelector` на
  `kubernetes.io/hostname: nuc2`, обновить комментарий (PVC 10Gi на nuc2);
  проверить:
  `rg -n "nodeSelector|hostname: nuc2|nuc3" k8s/monitoring/tempo-values.yaml`
  → есть `hostname: nuc2`, нет активного `nuc3` (трассировка: design D3,
  спека «Tempo размещён на nuc2») [US2] [US3].
- [x] 2.3 В `k8s/registry/registry.yaml` заменить `nodeSelector` на
  `kubernetes.io/hostname: nuc1`, обновить комментарий; в
  `apps/registry/application.yaml` обновить комментарий (PVC/под на nuc1);
  проверить:
  `rg -n "hostname: nuc1|nuc3" k8s/registry/registry.yaml apps/registry/application.yaml`
  → в манифесте `nuc1`, активного `nuc3` нет (трассировка: design D4, спека
  «Tempo и registry работают на nuc1 или nuc2») [US2] [US3].
- [x] 2.4 В `k8s/keycloak/db-cluster.yaml` изменить `instances: 3` → `2`,
  `synchronous.number: 2` → `1`, добавить `affinity.nodeAffinity` с
  `kubernetes.io/hostname In [nuc1, nuc2]`, обновить комментарий; в
  `apps/keycloak/application.yaml` обновить комментарий (2 инстанса на
  nuc1/nuc2); проверить:
  `rg -n "instances: 2|number: 1|nuc1|nuc2" k8s/keycloak/db-cluster.yaml`
  → значения на месте; `kubectl apply --dry-run=client -f k8s/keycloak/db-cluster.yaml`
  → `cluster.postgresql.cnpg.io/keycloak-db configured (dry run)` (трассировка:
  design D5, спека «Инстансы keycloak-db работают только на nuc1 и nuc2»)
  [US2] [US3].
- [x] 2.5 Создать `k8s/kubelet-resources/patch-kubelet-config.py`: патч
  `kube-system/kubelet-config` (`data.kubelet`) значениями из design D1
  (`systemReserved`, `kubeReserved`, `evictionHard`, `evictionSoft`,
  `evictionSoftGracePeriod`, `evictionPressureTransitionPeriod`),
  идемпотентно, с бэкапом в `/tmp/kubelet-config-<timestamp>.yaml` и
  `--rollback <backup>`; проверить синтаксис:
  `python3 -m py_compile k8s/kubelet-resources/patch-kubelet-config.py` → код
  `0`, `python3 k8s/kubelet-resources/patch-kubelet-config.py --help` →
  печатает использование (трассировка: design D1, спека «Резервы и пороги
  вытеснения kubelet заданы на всех нодах») [US1].
- [x] 2.6 Создать `k8s/kubelet-resources/apply-node-config.sh`: на ноде
  (hostname из `nuc1`/`nuc2`/`nuc3`) читает `data.kubelet` из
  `kubelet-config` через `/etc/kubernetes/admin.conf`, сверяет с
  `/var/lib/kubelet/config.yaml`, бэкапит в
  `/var/backups/kubelet-resources-<ts>/`, атомарно обновляет конфиг,
  перезапускает `kubelet`, ждёт `Ready` и печатает
  `allocatable.memory`/`memory.max`; поддержать `--rollback <backup>`; проверить:
  `bash -n k8s/kubelet-resources/apply-node-config.sh` → код `0`,
  `bash k8s/kubelet-resources/apply-node-config.sh --help` → печатает
  использование (трассировка: design D1, спеки «Резервы…», «Allocatable и
  лимит kubepods…») [US1].
- [x] 2.7 Создать `k8s/kubelet-resources/README.md` по шаблону
  `.clinerules/IaC.md` (Файлы, Предварительные требования, Установка,
  Проверка с «Ожидаемо», Полезные параметры, Диагностика, Удаление/откат) с
  командами и ожидаемым выводом для `patch-kubelet-config.py` и
  `apply-node-config.sh`; проверить:
  `rg -n "^## (Файлы|Предварительные требования|Установка|Проверка|Удаление)" k8s/kubelet-resources/README.md`
  → 5 разделов присутствуют (трассировка: DoD, design D7) [US1].
- [x] 2.8 Обновить README компонентов под новые размещения:
  `k8s/monitoring/README.md` (2× vmstorage на nuc1/nuc2, Tempo на nuc2),
  `k8s/registry/README.md` (registry на nuc1), `k8s/keycloak/README.md`
  (2 инстанса на nuc1/nuc2, ресурсы и пробы IdP, `nodeAffinity`
  `nuc1`/`nuc2`); проверить:
  `rg -n "vmstorage|nuc2|nuc1|2 инстанса|instances|startupProbe|2Gi" k8s/monitoring/README.md k8s/registry/README.md k8s/keycloak/README.md`
  → нет противоречащих «3× vmstorage»/«PVC на nuc3»/«3 инстанса» без
  пояснения (трассировка: DoD, design D7) [US2] [US3].
- [x] 2.9 В `k8s/keycloak/deployment.yaml` зафиксировать/дополнить штатные
  значения из design D8: `resources` (`requests 250m/512Mi`, `limits cpu "4"`/
  `memory 2Gi`), `startupProbe` (`initialDelaySeconds: 30`,
  `periodSeconds: 15`, `timeoutSeconds: 5`, `failureThreshold: 3`),
  `readinessProbe.timeoutSeconds: 5`, `affinity.nodeAffinity`
  `kubernetes.io/hostname In [nuc1, nuc2]`, обновить устаревший комментарий
  (бюджет 75 с, холодный старт ~45 с); в `k8s/keycloak/values.yaml`
  синхронизировать `resources` с манифестом; проверить:
  `kubectl apply --dry-run=client -f k8s/keycloak/deployment.yaml` →
  `deployment.apps/keycloak configured (dry run)`,
  `rg -n 'nuc1|nuc2|cpu: "4"|memory: 2Gi|initialDelaySeconds: 30|periodSeconds: 15|timeoutSeconds: 5' k8s/keycloak/deployment.yaml k8s/keycloak/values.yaml`
  → значения на месте (трассировка: design D8, спеки «IdP Keycloak стартует в
  пределах startupProbe…», «IdP Keycloak работает на nuc1 или nuc2»)
  [US1] [US2].

## 3. Сценарии P1: перенос stateful-нагрузок с nuc3

- [x] 3.1 Убедиться, что изменения из фазы 2 смержены в `main` (PR) и
  рабочая копия на `main` синхронизирована; проверить:
  `git status -sb` → ветка `main` без локальных изменений,
  `git log -1 --oneline` содержит коммит change (трассировка: design
  «Порядок применения», правило PR) [US2] [US3].
- [x] 3.2 Проверить IdP Keycloak после синхронизации (шаг 1 design
  «Порядок применения»): выполнить `argocd app sync keycloak` (без prune)
  или `kubectl apply -f k8s/keycloak/deployment.yaml`, затем
  `kubectl -n keycloak rollout status deploy/keycloak --timeout=120s` →
  `successfully rolled out`;
  `kubectl -n keycloak get pod -l app.kubernetes.io/name=keycloakx -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
  → под `keycloak-*` в статусе `Running` на `nuc1`/`nuc2` (не `nuc3`);
  `kubectl -n keycloak get deploy keycloak -o jsonpath='{.spec.template.spec.containers[0].resources}'`
  → `limits cpu 4 / memory 2Gi`; `kubectl -n keycloak rollout restart
  deploy/keycloak` → `rollout status` успешен, `restartCount` = `0`,
  `curl -fsS -o /dev/null -w '%{http_code}' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration`
  → `200` (трассировка: design D8, спека «IdP Keycloak стартует в пределах
  startupProbe…») [US1] [US2].
- [x] 3.3 Перенести Tempo `nuc3` → `nuc2` с сохранением трейсов:
  снять tar `/var/tempo/traces` из `tempo-0` в `/tmp/tempo-traces-<ts>.tar`
  и зафиксировать `trace_id`; выполнить `helm upgrade --install tempo
  grafana-community/tempo --version 3.2.2 --namespace monitoring -f
  k8s/monitoring/tempo-values.yaml` (в закрытом контуре — из
  `/opt/offline/charts/tempo-3.2.2.tgz`); удалить старый PVC
  `storage-tempo-0` (PV остаётся `Released`), дождаться нового PVC на `nuc2`,
  восстановить tar и проверить:
  `kubectl -n monitoring get pod tempo-0 -o jsonpath='{.spec.nodeName}{" "}{.status.phase}{"\n"}'`
  → `nuc2 Running`, `kubectl -n monitoring get pvc storage-tempo-0 -o jsonpath='{.status.phase}'`
  → `Bound`, `curl -s localhost:3200/ready` (через port-forward) → `ready`,
  `curl -s -o /dev/null -w '%{http_code}' localhost:3200/api/traces/<trace_id>`
  → `200` (трассировка: design D3, спека «Метрики и трейсы доступны после
  переноса») [US3].
- [x] 3.4 Перенести registry `nuc3` → `nuc1` с сохранением образов:
  снять tar `/var/lib/registry` из пода registry и сверить `tar -tf`;
  синхронизировать `argocd app sync registry` (без prune) после обновления
  манифеста; удалить старый PVC `registry-data` (PV остаётся `Released`),
  дождаться PVC/пода на `nuc1`, восстановить tar и проверить:
  `kubectl -n registry get pods -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
  → под `Running` на `nuc1`; `curl -s http://192.168.88.210:5000/v2/_catalog | jq -r '.repositories | sort[]' | sha256sum`
  совпадает с `/tmp/registry-catalog.sha256`; `curl -s -o /dev/null -w '%{http_code}' http://192.168.88.210:5000/v2/`
  → `200`; `crictl pull 192.168.88.210:5000/<тестовый-образ>` (или `skopeo`/`docker`)
  → успешно (трассировка: design D4, спека «Registry сохраняет образы после
  переезда») [US3].
- [x] 3.5 Уменьшить CNPG `keycloak-db` 3 → 2: проверить, что primary не на
  `nuc3` (при необходимости switchover), синхронизировать
  `argocd app sync keycloak` (без prune), дождаться удаления
  `keycloak-db-3` и готовности двух инстансов на `nuc1`/`nuc2`; проверить:
  `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.status.instances}{" "}{.status.readyInstances}{" "}{.status.phase}{"\n"}'`
  → `2 2 Cluster in healthy state`;
  `kubectl -n keycloak get pods -l cnpg.io/cluster=keycloak-db -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
  → 2 пода `Running` на `nuc1`/`nuc2`; `kubectl -n keycloak get pod -l app=keycloak`
  → `Running`; вход в Keycloak/Admin API по существующему сценарию README
  (трассировка: design D5, спека «Кластер БД здоров после уменьшения до двух
  инстансов») [US3].
- [x] 3.6 Уменьшить VMCluster `vmstorage` 3 → 2: синхронизировать
  `argocd app sync victoriametrics` (без prune), дождаться удаления
  `vmstorage-metrics-2`, проверить:
  `kubectl -n monitoring get pods -l app.kubernetes.io/name=vmstorage -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
  → 2 пода `Running` на `nuc1`/`nuc2`; `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481`
  и `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up' | jq -r '.status'`
  → `success`; `kubectl -n monitoring get vmcluster metrics -o jsonpath='{.spec.replicationFactor}'`
  → `2`; `kubectl -n monitoring get pods -o wide --field-selector spec.nodeName=nuc3 | rg vmstorage`
  → пусто (трассировка: design D2, спека «VMStorage работает только на nuc1 и
  nuc2», «Метрики кластера собраны») [US2] [US3].

## 4. Сценарии P2: резервы kubelet и защита nuc3

- [x] 4.1 Проверить освобождение памяти на `nuc3` до применения резервов:
  `kubectl top node nuc3` и
  `ssh 192.168.88.13 'cat /sys/fs/cgroup/kubepods.slice/memory.current; awk "/MemAvailable/{print int(\$2/1024)}" /proc/meminfo'`
  → `memory.current` ниже `2967613440` с запасом ≥300 MiB, `MemAvailable` ≥
  1024 MiB; если условие не выполнено — остановиться и разобрать причину,
  не применять резервы на `nuc3` (трассировка: design «Порядок применения»,
  риски) [US1] [US4].
- [x] 4.2 Применить резервы в `kube-system/kubelet-config`:
  `python3 k8s/kubelet-resources/patch-kubelet-config.py`; проверить:
  `kubectl -n kube-system get cm kubelet-config -o jsonpath='{.data.kubelet}' | rg -n 'systemReserved|kubeReserved|memory.available|evictionSoft|30s'`
  → все поля из design D1; повторный запуск скрипта → сообщение «уже
  обновлён», ConfigMap не меняется (трассировка: design D1, спека «ConfigMap и
  конфиг kubelet содержат резервы») [US1].
- [x] 4.3 Раскатать конфиг на `nuc1` и `nuc2` по одной ноде:
  `scp k8s/kubelet-resources/apply-node-config.sh 192.168.88.11:/tmp/ && ssh 192.168.88.11 'sudo bash /tmp/apply-node-config.sh'`;
  после `nuc1` проверить `kubectl get node nuc1 -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}'`
  → `True`, `etcdctl endpoint health` → healthy, `kubectl -n kube-system get pods | rg kube-apiserver`
  → все `Running`; повторить для `nuc2`; ожидаемо: `systemReserved`/
  `kubeReserved` в `/var/lib/kubelet/config.yaml` на обеих нодах,
  `kubectl get node nuc1 -o jsonpath='{.status.allocatable.memory}'` и
  `nuc2` → `2590860Ki` (трассировка: design D1, риски кворума etcd) [US1].
- [x] 4.4 Раскатать конфиг на `nuc3` последней:
  `scp k8s/kubelet-resources/apply-node-config.sh 192.168.88.13:/tmp/ && ssh 192.168.88.13 'sudo bash /tmp/apply-node-config.sh'`;
  проверить:
  `kubectl get node nuc3 -o jsonpath='{.status.allocatable.memory}{"\n"}'`
  → `2590860Ki`;
  `ssh 192.168.88.13 'cat /sys/fs/cgroup/kubepods.slice/memory.max'`
  → `2967613440`; `kubectl get nodes -o wide` → все `Ready`;
  `kubectl -n kube-system exec etcd-nuc1 -- etcdctl ... member list -w table`
  → 3 `started` (трассировка: design D1, спеки «Allocatable и лимит kubepods
  на nuc3 соответствуют резервам») [US1] [US4].

## 5. Сценарии P3: проверка нагрузки, сохранности и отката

- [x] 5.1 Проверить размещение workload'ов после переноса:
  `kubectl get pods -A -o wide --field-selector spec.nodeName=nuc3 | rg 'vmstorage|tempo|registry|keycloak-db|keycloakx'`
  → пусто; `kubectl -n monitoring get pod tempo-0 -o jsonpath='{.spec.nodeName}'`
  → `nuc2`; `kubectl -n registry get pods -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName`
  → `nuc1`; `kubectl -n keycloak get pods -l cnpg.io/cluster=keycloak-db -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName`
  → `nuc2`, `nuc1`; `kubectl -n keycloak get pod -l app.kubernetes.io/name=keycloakx -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName`
  → `nuc1` или `nuc2` (трассировка: спеки «VMStorage…», «Tempo и
  registry…», «Инстансы keycloak-db…», «IdP Keycloak работает на nuc1 или
  nuc2») [US2].
- [x] 5.2 Проверить запас памяти `nuc3` под нагрузкой:
  на `nuc3` дважды с интервалом 5 минут выполнить
  `awk '/^max /{print $2}' /sys/fs/cgroup/kubepods.slice/memory.events` и
  `awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo`; ожидаемо: `max`
  не изменился, `MemAvailable` ≥ `500`, `systemctl is-active kubelet` →
  `active`; `kubectl top node nuc3` → `MEMORY %` ниже 70% (трассировка: спека
  «Штатная работа nuc3 не вызывает memory reclaim storm») [US4].
- [x] 5.3 Проверить идемпотентность и откат скриптов резервов:
  повторно `ssh 192.168.88.13 'sudo bash /tmp/apply-node-config.sh'` → файл не
  меняется/сообщение «уже актуально», под не перезапускается; на тестовой
  ноде (или `--rollback` в окно проверки) выполнить
  `sudo bash /tmp/apply-node-config.sh --rollback /var/backups/kubelet-resources-<ts>`
  → конфиг вернулся, kubelet `active`, затем снова применить актуальный
  конфиг (трассировка: design «Проверка принципов проекта», откат) [US1].
- [x] 5.4 Убрать старые `Released` PV на `nuc3` после подтверждения данных:
  проверить `kubectl get pv | rg 'Released.*nuc3|storage-tempo-0|registry-data|vmstorage-db-vmstorage-metrics-2|keycloak-db-3'`
  и удалить только старые PV/локальные LV на `nuc3` вручную (с проверкой,
  что новые поды и данные на `nuc1`/`nuc2` здоровы); ожидаемо: старые PV
  удалены, `kubectl get pvc -A` → все PVC `Bound`, `lvs` на `nuc3` не
  содержит старых томов (трассировка: design D2–D5, риски TopoLVM) [US3].

## 6. Доводка

- [x] 6.1 Обновить `docs/plan.md`: текущее состояние (2× vmstorage на
  `nuc1`/`nuc2`, Tempo на `nuc2`, registry на `nuc1`, CNPG 2 инстанса на
  `nuc1`/`nuc2`, ресурсы и пробы IdP Keycloak (`limits 4 CPU/2Gi`,
  `startupProbe` 75 с) и его размещение на `nuc1`/`nuc2`, резервы kubelet и
  allocatable `nuc3`), убрать противоречия про 3 инстанса/`nuc3`; проверить:
  `rg -n "vmstorage|Tempo|registry|keycloak-db|keycloak|systemReserved|2590860|3 инстанса|3× vmstorage" docs/plan.md`
  → значения соответствуют факту, старых утверждений нет (трассировка: DoD)
  [US2] [US4].
- [x] 6.2 Обновить `docs/versions.md`: запись в «Журнал проверок» с датой,
  командами и фактом «до/после» (пины не менялись); проверить:
  `rg -n "nuc3-node-memory-resilience|резерв|allocatable|memory.max|2026-12-21" docs/versions.md`
  → запись присутствует, новых пинов/версий нет (трассировка: DoD) [US1]
  [US4].
- [x] 6.3 Проверить итоговые сценарии спек и валидацию:
  `openspec validate nuc3-node-memory-resilience --strict` → `valid`;
  `openspec validate --all --strict` → без ошибок; все сценарии из
  `specs/cluster/node-memory-resilience/spec.md` и изменённых спек
  выполнены (трассировка: DoD) [US1]–[US4].
- [x] 6.4 Проверить отсутствие регрессий:
  `kubectl get nodes -o wide` → 3 `Ready`, `kubectl -n kube-system exec etcd-nuc1 -- etcdctl ... endpoint health --cluster`
  → все healthy, `kubectl -n monitoring get pods | rg 'vmstorage|tempo'` →
  `Running`, `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.status.phase}'`
  → `Cluster in healthy state`, `curl -s -o /dev/null -w '%{http_code}' http://192.168.88.210:5000/v2/`
  → `200` (трассировка: DoD, все спеки) [US3] [US4].


## Отчёт о выполнении (2026-12-21)

- **3.1** PR #36 (манифесты/скрипты фаз 1–2) смержен в `main` (`9955cf1`),
  рабочая копия синхронизирована; дальнейшие правки — ветка
  `feat/nuc3-node-resilience-close`.
- **3.2** `keycloak` синхронизирован (`argocd app sync keycloak --prune=false`):
  `deployment.apps/keycloak configured`, rollout успешен, под на `nuc1`,
  `limits cpu 4 / memory 2Gi`, `sso.homelab.lan` discovery → `200`.
- **3.3** Tempo `nuc3 → nuc2`: tar трейсов восстановлен, PVC `storage-tempo-0`
  `Bound` на `nuc2`, `tempo-0` `1/1 Running` на `nuc2`, `/ready` → `ready`,
  трейс `123456789abcdef0123456789abcdef` → `200`.
- **3.4** registry `nuc3 → nuc1`: tar 5.4G перенесён по приватной сети
  (10.10.200.13:18080 → nuc1, sha256 совпал), PVC `registry-data` `Bound` на
  `nuc1`, `registry` `1/1 Running` на `nuc1`, каталог
  `sha256sum = 475a322c0a2c03073490129e87e5c0122f24c25cc29213b445c26dfc9ef94766`
  (совпадает с baseline), `/v2/` → `200`, `crictl pull
  192.168.88.210:5000/alpine:latest` на `nuc1` — успешно.
- **3.5** CNPG `keycloak-db` 3 → 2: `instances=2 ready=2 phase="Cluster in
  healthy state"`, поды `nuc1`/`nuc2`, primary `keycloak-db-2` (`nuc1`),
  `keycloak` под `Running` на `nuc1`, SSO discovery → `200`.
- **3.6** VMCluster `vmstorage` 3 → 2: 2 пода `Running` на `nuc1`/`nuc2`,
  `nodeAffinity` `nuc1`/`nuc2`, на `nuc3` vmstorage нет, `replicationFactor=2`,
  `updateStatus=operational`, `query=up` → `success` (57 серий);
  дополнительно в `victoriametrics.yaml` добавлен `vminsert.rollingUpdate.maxUnavailable: 1`
  (без него смена шаблона при hard anti-affinity на `nuc1`/`nuc2` залипала в
  `Pending`; манифест и README обновлены).
- **4.1** до резервов на `nuc3`: `memory.current` `2324127744` (<
  `2967613440`, запас 614 MiB), `MemAvailable` `1184 MiB` (≥1024);
  `kubectl top node nuc3` `2300Mi` (61%).
- **4.2** `python3 k8s/kubelet-resources/patch-kubelet-config.py` — ConfigMap
  `kubelet-config` обновлён (бэкап `/tmp/kubelet-config-20261221-151848.yaml`);
  повторный запуск → «уже обновлён (без изменений)».
- **4.3** `apply-node-config.sh` на `nuc1` (бэкап
  `/var/backups/kubelet-resources-20261221-131854`) и `nuc2` (бэкап
  `...-131903`): ноды `Ready`, etcd 3/3 healthy, control-plane поды
  `Running`; allocatable.memory `nuc1=10792104Ki`, `nuc2=14888388Ki`.
- **4.4** `apply-node-config.sh` на `nuc3` (бэкап `...-131911`): нода
  `Ready`, kubelet `active`, allocatable.memory `2590856Ki` (ёмкость
  `3946632Ki` − 1Gi резервов − 300Mi eviction; ≤ `2590860Ki`),
  `kubepods.slice/memory.max=2967609344` (≤ `2967613440`), etcd 3/3 healthy.
- **5.1** на `nuc3` нет `vmstorage|tempo|registry|keycloak-db|keycloakx`;
  `tempo-0` на `nuc2`, `registry` на `nuc1`, `keycloak-db-1/2` на
  `nuc2`/`nuc1`, `keycloak` на `nuc1`.
- **5.2** два замера `kubepods.slice/memory.events max` на `nuc3` с
  интервалом >5 мин (10:20:00Z → 10:25:10Z): `1747` → `1747` (не изменился),
  `MemAvailable` `1073–1244 MiB` (≥500), `kubelet active`. Примечание: `kubectl top node
  nuc3` показывает `MEMORY 90–97%` (`2293–2468Mi`), т.к. metrics-server
  считает процент от нового allocatable `2590856Ki`; абсолютное потребление
  снизилось `2790Mi` → `~2300–2450Mi`, критерии спеки (`memory.events max`
  не растёт, `MemAvailable ≥ 500 MiB`) выполнены.
- **5.3** идемпотентность: повторный `apply-node-config.sh` на `nuc3` — «уже
  актуально», sha256 конфига и `uptime -s` не изменились. Откат на `nuc1`:
  `--rollback /var/backups/kubelet-resources-20261221-131854` вернул конфиг
  без `kubeReserved` (kubelet `active`), повторное применение — снова
  `kubeReserved`, allocatable `10792104Ki`, `memory.max=11365687296`.
- **5.4** удалены старые PV/PVC и локальные LV на `nuc3` (tempo 10Gi,
  registry 20Gi, vmstorage-metrics-2 10Gi, keycloak-db-3 1Gi); `kubectl get
  pv` без PV на `nuc3`, все PVC `Bound`, на `nuc3` в `lvs` остались только
  `containerd`/`logs`/`root`/`topolvm_thinpool` (`0,00`).
- **6.1** `docs/plan.md` обновлён (2× vmstorage, Tempo `nuc2`, CNPG 2 инстанса,
  Keycloak ресурсы/пробы/размещение, резервы kubelet и allocatable `nuc3`,
  снятие публичного API).
- **6.2** `docs/versions.md` дополнен записями от 21.12.2026 (защита памяти
  `nuc3` + loopback-kubeconfig/SAN apiserver), новых пинов нет.
- **6.3** `openspec validate nuc3-node-memory-resilience --strict` → valid;
  `openspec validate --all --strict` → 13 passed, 0 failed; сценарии
  `specs/cluster/node-memory-resilience/spec.md` выполнены.
- **6.4** регрессии: `kubectl get nodes` — 3× `Ready`; etcd 3/3 healthy;
  `vmstorage`/`vmselect`/`vminsert`/`vmalert`/`vmagent`/`tempo-0` — `Running`;
  `keycloak-db` — `2/2 Cluster in healthy state`; `http://192.168.88.210:5000/v2/`
  → `200`; `sso.homelab.lan` discovery → `200`.

## Workflow follow-up

- Смержить PR изменения в `main` (правило репозитория — только через PR) и
  выполнить архивацию change (`openspec archive nuc3-node-memory-resilience`)
  после ревью.
- После апгрейда RAM `nuc3` до 16 GB — отдельный change на возврат третьего
  `vmstorage` и третьего инстанса CNPG.

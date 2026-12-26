# Tasks

## 1. Планирование

- [x] 1.1 Создать артефакты change (`proposal.md`, `design.md`,
  `specs/cluster/node-memory-resilience/spec.md`, `tasks.md`); проверка:
  `openspec validate fix-raspisatr-replica-anti-affinity --strict` → valid.

## 2. api и dialog-service: hard anti-affinity [US1]

- [x] 2.1 В `k8s/raspisatr/api.yaml` заменить preferred anti-affinity на
  `requiredDuringSchedulingIgnoredDuringExecution` (`topologyKey:
  kubernetes.io/hostname`, `app.kubernetes.io/name=raspisatr-api`), добавить
  `nodeAffinity` `nuc1`/`nuc2` и `strategy.rollingUpdate.maxUnavailable: 1`;
  обновить комментарий. Проверка:
  `rg -n -A12 'podAntiAffinity' k8s/raspisatr/api.yaml` →
  `requiredDuringSchedulingIgnoredDuringExecution`, `preferred` отсутствует.
- [x] 2.2 То же в `k8s/raspisatr/dialog-service.yaml` (метка
  `raspisatr-dialog-service`); проверка:
  `rg -n 'preferredDuringScheduling' k8s/raspisatr/*.yaml` → пусто.
- [x] 2.3 Проверить рендер: `kubectl kustomize k8s/raspisatr > /tmp/raspisatr.yaml`
  (или `kustomize build`) → без ошибок; в `/tmp/raspisatr.yaml` у `api` и
  `dialog-service` hard anti-affinity, `nodeAffinity`, `maxUnavailable: 1`.
- [x] 2.4 Применить `api`/`dialog-service` (из рендера kustomize — в файлах
  тег `:dev`, а в кластере `1de5fdc`; `kubectl apply -f api.yaml` без
  kustomize даёт `ErrImagePull`): `kubectl kustomize k8s/raspisatr` →
  вырезать Deployment'ы `api` и `dialog-service` → `kubectl apply -f`;
  проверка: `kubectl -n dev-raspisatr rollout status deploy/api
  --timeout=180s` и `deploy/dialog-service` → успешно; поды
  `api-*`/`dialog-service-*` в `Running` на разных нодах (`nuc1`/`nuc2`);
  `maxUnavailable` → `1`. **Выполнено** (24.12.2026): оба rollout успешны,
  `api-767cf45fcd-j4lnk` (nuc1)/`-jj5w2` (nuc2),
  `dialog-service-8586464c9-tcxdb` (nuc1)/`-mmf62` (nuc2), `READY 2/2`,
  `maxUnavailable=1`.

## 3. Valkey: hard anti-affinity и перенос PVC реплики [US2]

- [x] 3.1 В `k8s/raspisatr/valkey.yaml` в `spec.affinity` добавить
  `podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution`
  (`app.kubernetes.io/name=valkey`, `topologyKey: kubernetes.io/hostname`),
  `nodeAffinity` `nuc1`/`nuc2` сохранить, добавить
  `topologySpreadConstraints` (`maxSkew: 1`, `topologyKey:
  kubernetes.io/hostname`, `whenUnsatisfiable: DoNotSchedule`, без
  `labelSelector` — оператор сам селектит поды кластера); обновить
  комментарий. Проверка: `rg -n -A8 'podAntiAffinity' k8s/raspisatr/valkey.yaml`
  → required-терм по hostname; `rg -n -A4 'topologySpreadConstraints'
  k8s/raspisatr/valkey.yaml` → `maxSkew: 1`, `DoNotSchedule`.
  **Выполнено**: оба правила в CR; `kubectl apply --dry-run=server -f
  k8s/raspisatr/valkey.yaml` → `valkey.hyperspike.io/valkey configured`.
- [x] 3.1a То же правило в HA-примере для команд
  `k8s/valkey/examples/valkey-ha.yaml` (тот же дефект: `affinity` с одним
  `nodeAffinity` заменял preferred anti-affinity оператора) и в
  `k8s/valkey/README.md`. Проверка: `rg -n -A4 'topologySpreadConstraints'
  k8s/valkey/examples/valkey-ha.yaml` → `maxSkew: 1`, `DoNotSchedule`;
  `kubectl -n dev-<логин> apply --dry-run=server -f
  k8s/valkey/examples/valkey-ha.yaml` → `configured (server dry run)`.
  **Выполнено**: пример и README обновлены, server dry-run — `configured
  (server dry run)`.
- [x] 3.2 Согласовать с оператором и перенести PVC реплики на `nuc1`:
  `kubectl apply` CR (рендер kustomize) → `valkey-1` Pending
  (`topologySpreadConstraints`/`PodAntiAffinity` не пускают на `nuc2`, PVC на
  `nuc2`) → `kubectl -n dev-raspisatr delete pod valkey-1` →
  `kubectl -n dev-raspisatr delete pvc valkey-data-valkey-1`; проверка:
  `kubectl -n dev-raspisatr get pod -l app.kubernetes.io/name=valkey -o custom-columns='N:.metadata.name,NODE:.spec.nodeName,ROLE:.metadata.labels.hyperspike\.io/role'`
  → разные ноды, `kubectl -n dev-raspisatr get pvc | rg valkey` → оба `Bound`.
  **Выполнено** (24.12.2026, по подтверждению оператора): после удаления
  `valkey-1`/PVC оператор пересоздал PVC
  `valkey-data-valkey-1` (`pvc-b2da1d9a…`) на `nuc1`, роли переехали:
  `valkey-1` primary на `nuc1`, `valkey-0` replica на `nuc2`, `status.ready=true`,
  оба PVC `Bound`; `topologySpreadConstraints` в поде — `maxSkew 1 /
  kubernetes.io/hostname / DoNotSchedule` с селектором оператора
  (`component/instance/name=valkey`).
- [x] 3.3 Проверить HA Valkey после переноса:
  `kubectl -n dev-raspisatr exec valkey-0 -c valkey -- sh -c 'valkey-cli -h valkey.dev-raspisatr.svc.cluster.local -p 6379 SET ha:probe 1 && valkey-cli -h valkey.dev-raspisatr.svc.cluster.local -p 6379 GET ha:probe'`
  → `OK` / `1`; `valkey_cluster_ready{namespace="dev-raspisatr",name="valkey"}`
  → `1`. **Выполнено** (24.12.2026): `SET/GET` через сервис primary →
  `OK`/`1`; на primary `INFO replication`: `role:master`,
  `connected_slaves:1`, `slave0` `valkey-0…` `state=online`, `lag=1`; CR
  `status.ready=true`.

## 4. Документация и доводка

- [x] 4.1 Обновить `k8s/raspisatr/README.md`: таблица файлов (hard
  anti-affinity у `api`/`dialog-service`/`valkey`, `topologySpreadConstraints`
  у `valkey`, `maxUnavailable: 1`), раздел «Проверка» (команды проверки
  распределения подов и поведения при выводе ноды — вторая реплика
  `Pending`, а не на одной ноде), и `k8s/valkey/README.md` (hard anti-affinity +
  `topologySpreadConstraints` в HA-примере). **Выполнено**: README обоих
  компонентов обновлены.
- [x] 4.2 Проверить `docs/plan.md` (топология/адреса не меняются) и
  `docs/versions.md` (образы/версии не меняются); зафиксировать факты
  проверок в задачах. **Выполнено**: топология, адреса и пины не менялись;
  факты — в 2.4, 3.1–3.3.
- [x] 4.3 `openspec validate --all --strict` чистый; коммит в ветке
  `fix/raspisatr-replica-anti-affinity`. **Выполнено**: 21/21 passed, PR
  #59 смержен в `main` (`00cdbcc`, 26.12.2026).
- [x] 4.4 Архивировать change (`openspec archive
  fix-raspisatr-replica-anti-affinity`) после подтверждения оператора/мержа PR.
  **Выполнено** (27.12.2026): change в
  `openspec/changes/archive/2026-12-27-fix-raspisatr-replica-anti-affinity`,
  канон `openspec/specs/cluster/node-memory-resilience/spec.md` дополнен
  4 требованиями.

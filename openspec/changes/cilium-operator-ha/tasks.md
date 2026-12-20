# Tasks

## 1. Подготовка

- [x] 1.1 Зафиксировать текущее состояние оператора:
  `kubectl -n kube-system get deploy cilium-operator -o jsonpath='{.spec.replicas} {.spec.template.spec.containers[0].resources}{"\n"}'`
  и `kubectl -n kube-system get pdb cilium-operator 2>&1`;
  ожидаемо: `1 map[limits:map[cpu:200m memory:128Mi] requests:map[cpu:50m
  memory:64Mi]]` и `NotFound` для PDB (трассировка: proposal Why, design Context)
  [US1] [US2].
- [x] 1.2 Проверить рендер нового values во временном файле (без правки
  кластера): `helm template cilium cilium/cilium --version 1.20.5 -n kube-system
  -f k8s/cilium/values.yaml -s templates/cilium-operator/deployment.yaml -s
  templates/cilium-operator/poddisruptionbudget.yaml | rg -n
  'replicas:|minAvailable|cpu: 100m|memory: 128Mi|cpu: 500m|memory: 256Mi'`;
  ожидаемо: `replicas: 2`, `minAvailable: 1`, `cpu: 500m`, `memory: 256Mi`,
  `cpu: 100m`, `memory: 128Mi` (трассировка: design D1–D3) [US1] [US2].

## 2. Основа

- [x] 2.1 В `k8s/cilium/values.yaml` в блоке `operator:` выставить
  `replicas: 2`, добавить
  `podDisruptionBudget: {enabled: true, minAvailable: 1, maxUnavailable: null}`,
  заменить `resources` на requests `cpu: 100m`, `memory: 128Mi`, limits
  `cpu: 500m`, `memory: 256Mi`; проверить:
  `helm template cilium cilium/cilium --version 1.20.5 -n kube-system -f k8s/cilium/values.yaml -s templates/cilium-operator/deployment.yaml -s templates/cilium-operator/poddisruptionbudget.yaml`
  → `replicas: 2`, `minAvailable: 1`, новые `resources`
  (трассировка: design D1–D3) [US1] [US2].
- [x] 2.2 Применить релиз идемпотентно:
  `helm upgrade --install cilium cilium/cilium --version 1.20.5 -n kube-system
  -f k8s/cilium/values.yaml`; дождаться
  `kubectl -n kube-system rollout status deploy/cilium-operator --timeout=180s`
  → `deployment "cilium-operator" successfully rolled out`
  (трассировка: design D1, Migration Plan) [US1].

## 3. Сценарии

- [x] 3.1 [P1] Проверить две реплики на разных нодах:
  `kubectl -n kube-system get deploy cilium-operator -o jsonpath='{.spec.replicas}'`
  → `2`; `kubectl -n kube-system get pods -l io.cilium/app=operator -o wide`
  → два пода `cilium-operator-*` в `Running`, `READY 1/1`, `NODE` различается
  (спека: «cilium-operator имеет две реплики на разных нодах и PDB», сценарий
  «Deployment имеет replicas 2 и оба пода Running на разных нодах») [US1].
- [x] 3.2 [P2] Проверить PDB:
  `kubectl -n kube-system get pdb cilium-operator -o custom-columns='NAME:.metadata.name,MIN:.spec.minAvailable,ALLOWED:.status.disruptionsAllowed'`
  → `cilium-operator 1 1` (спека: сценарий «PodDisruptionBudget разрешает
  вытеснение только одного пода») [US1].
- [x] 3.3 [P3] Проверить failover: удалить один под
  `kubectl -n kube-system delete pod <один-из-подов-оператора>`, дождаться
  `kubectl -n kube-system wait --for=condition=Ready pod -l io.cilium/app=operator --timeout=120s`;
  затем
  `kubectl -n kube-system get lease cilium-operator-resource-lock -o jsonpath='{.spec.holderIdentity}{"\n"}'`,
  `cilium status | rg Operator`,
  `kubectl -n kube-system get pods -l io.cilium/app=operator`;
  ожидаемо: lease на живом поде/ноде, `Operator: OK`, два пода `Running 1/1`
  (спека: сценарий «Лидер остаётся после удаления одного пода») [US1].
- [x] 3.4 [P4] Проверить ресурсы и QoS:
  `kubectl -n kube-system get deploy cilium-operator -o jsonpath='{.spec.template.spec.containers[0].resources}{"\n"}'`
  → `map[limits:map[cpu:500m memory:256Mi] requests:map[cpu:100m memory:128Mi]]`;
  `kubectl -n kube-system get pods -l io.cilium/app=operator -o custom-columns='NAME:.metadata.name,QOS:.status.qosClass,LAST:.status.containerStatuses[0].lastState.terminated.reason'`
  → `QOS=Burstable`, `LAST` пуст или не `OOMKilled` (спека: «cilium-operator
  имеет requests/limits с запасом», оба сценария) [US2].
- [x] 3.5 [P5] Проверить, что сеть не затронута: `cilium bgp peers` → три ноды
  `established` по `ipv4/unicast`; `kubectl get gateway -A` → все три
  `PROGRAMMED=True`; `kubectl -n kube-system get pods -l io.cilium/app=operator -o wide`
  → поды на разных нодах (нет конфликта `hostPort` 9234/9963)
  (трассировка: design «Сетевые требования») [US1].

## 4. Доводка

- [x] 4.1 Обновить `k8s/cilium/README.md`: в таблицу/раздел про устойчивость
  добавить `cilium-operator` — 2 реплики, PDB `minAvailable: 1`, requests
  `100m/128Mi`, limits `500m/256Mi`; добавить команды проверки и «Ожидаемо: …»
  для replicas/pdb/failover; проверить
  `rg -n 'cilium-operator|minAvailable|100m|500m' k8s/cilium/README.md`
  (трассировка: DoD, .clinerules/SDD.md).
- [x] 4.2 Обновить `docs/plan.md` (текущее состояние Cilium: operator 2
  реплики, PDB, resources) и `docs/versions.md` (запись проверки change с
  фактическим выводом команд); проверить `git diff --stat docs/plan.md
  docs/versions.md` — оба файла изменены.
- [x] 4.3 Проверить идемпотентность: повторно выполнить
  `helm upgrade --install cilium cilium/cilium --version 1.20.5 -n kube-system -f k8s/cilium/values.yaml`
  и `helm history cilium -n kube-system --max 2`; ожидаемо: релиз без
  изменений (revision не растёт или pods не перезапускаются:
  `kubectl -n kube-system get pods -l io.cilium/app=operator` — AGE не
  сбрасывается).
- [x] 4.4 Проверить откат на значениях из design «Migration Plan»: вернуть
  прежние `operator.replicas: 1`/`resources`/убрать PDB в тестовой копии values,
  выполнить `helm upgrade --install ... -f <копия>` и убедиться, что
  `kubectl -n kube-system get deploy cilium-operator -o jsonpath='{.spec.replicas}'`
  → `1`, а `kubectl -n kube-system get pdb cilium-operator` → `NotFound`; затем
  вернуть целевой `k8s/cilium/values.yaml` и снова применить
  (трассировка: design «Migration Plan», Risks).
- [x] 4.5 Проверить `openspec validate cilium-operator-ha --strict` и
  `openspec validate --all --strict`; ожидаемо: без ошибок.

## Workflow follow-up

- Заархивировать change после ревью/мержа PR: `openspec archive cilium-operator-ha`.

# Tasks

## 1. Диагностика и подготовка

- [x] 1.1 Зафиксировать состояние: `kubectl get node nuc3 -o
  jsonpath='{.spec.taints}'` → `dedicated=blocked:NoSchedule`;
  `kubectl -n topolvm-system get ds -o custom-columns='NAME:.metadata.name,DESIRED:.status.desiredNumberScheduled,CURRENT:.status.currentNumberScheduled,MISSCHED:.status.numberMisscheduled'`
  → `topolvm-lvmd-0` и `topolvm-node` `2 2 1`; `kubectl -n topolvm-system get
  pods -o wide` → поды на `nuc3` `Running`; `kubectl -n topolvm-system get
  deploy topolvm-controller -o jsonpath='{.spec.replicas}'` → `2` (трассировка:
  proposal Why, design «Контекст»).
- [x] 1.2 Сверить изменение с живым состоянием до применения: `helm -n
  topolvm-system get manifest topolvm > /tmp/topolvm-before.yaml`,
  `helm template topolvm /tmp/topo/topolvm-17.4.0.tgz -n topolvm-system -f
  k8s/storage/topolvm/values.yaml > /tmp/topolvm-after.yaml`, `diff` → отличия
  только toleration `dedicated` в DaemonSet'ах и `replicas: 2` у контроллера;
  `openspec validate topolvm-nuc3-taint-toleration --strict` → valid
  (трассировка: design D3).

## 2. Изменения и раскатка

- [x] 2.1 В `k8s/storage/topolvm/values.yaml` добавить в `lvmd.tolerations` и
  `node.tolerations` toleration `key: dedicated`, `operator: Exists`,
  `effect: NoSchedule`; проверка: `rg -n -A4 'tolerations:' k8s/storage/topolvm/values.yaml`
  → во всех трёх блоках есть `node-role.kubernetes.io/control-plane`, в `lvmd` и
  `node` — `key: dedicated` (трассировка: design D1, спека «DaemonSet'ы
  tolerate taint dedicated»).
- [x] 2.2 В `k8s/storage/topolvm/values.yaml` установить
  `controller.replicaCount: 2` (обновить комментарий): проверка `rg -n
  'replicaCount' k8s/storage/topolvm/values.yaml` → `replicaCount: 2`
  (трассировка: design D2, спека «Контроллер — 2 реплики на nuc1/nuc2»).
- [x] 2.3 Выполнить `helm upgrade --install topolvm
  /tmp/topo/topolvm-17.4.0.tgz --namespace topolvm-system --version 17.4.0 -f
  k8s/storage/topolvm/values.yaml`; проверка: `helm -n topolvm-system history
  topolvm | tail -2` → новая ревизия `deployed`
  (трассировка: design D3).

## 3. Проверка и документация

- [x] 3.1 Проверить DaemonSet'ы и алерт: `kubectl -n topolvm-system get ds -o
  custom-columns='NAME:.metadata.name,DESIRED:.status.desiredNumberScheduled,CURRENT:.status.currentNumberScheduled,READY:.status.numberReady,MISSCHED:.status.numberMisscheduled'`
  → `3 3 3 0` у обоих; `kubectl -n topolvm-system get pods -o wide` → `lvmd`
  и `node` на `nuc1`/`nuc2`/`nuc3` `Running`; `kubectl get node nuc3 -o
  jsonpath='{.status.conditions[?(@.type=="MemoryPressure")].status}'` → `False`;
  `kubectl get pvc -A` → все `Bound` без изменений; алерт
  `KubeDaemonSetMisScheduled` в Alertmanager по `namespace=topolvm-system`
  отсутствует (`curl -s --resolve alertmanager.homelab.lan:443:192.168.88.212
  'https://alertmanager.homelab.lan/api/v2/alerts?filter=namespace%3Dtopolvm-system' | jq length`
  → `0`) (трассировка: спека «DaemonSet'ы tolerate taint dedicated», сценарии
  1–2).
- [x] 3.2 Проверить контроллер: `kubectl -n topolvm-system get deploy
  topolvm-controller -o jsonpath='{.spec.replicas}{" "}{.status.readyReplicas}'`
  → `2 2`; `kubectl -n topolvm-system get pods -l
  app.kubernetes.io/component=controller -o
  custom-columns='NAME:.metadata.name,NODE:.spec.nodeName'` → две строки с
  `nuc1` и `nuc2`, без `nuc3`; `kubectl -n topolvm-system get pods -l
  app.kubernetes.io/component=controller -o jsonpath='{range .items[*]}{.spec.containers[0].image}{"\n"}{end}'`
  → `topolvm-with-sidecar:0.43.0` (трассировка: спека «Контроллер — 2 реплики
  на nuc1/nuc2», сценарии 1–2).
- [x] 3.3 Проверить идемпотентность: повторить `helm upgrade --install` (шаг
  2.3); UID подов `topolvm-lvmd-0`/`topolvm-node` до и после совпадают,
  ревизия Helm увеличилась, поды не перезапускались (трассировка: design D3,
  tasks 1.2).
- [x] 3.4 Обновить `k8s/storage/topolvm/README.md`: `values.yaml` (tolerations
  на control-plane и `dedicated`, `controller.replicaCount: 2`), «Схема»
  (контроллер 2 реплики), «Проверка» (команда со `status` DaemonSet'ов и
  ожидаемо `3 3 0`), «Диагностика» (пункт про `KubeDaemonSetMisScheduled` при
  неучтённом taint) (трассировка: DoD).
- [x] 3.5 Обновить `docs/plan.md` (строка TopoLVM в «Что развёрнуто»: 2
  реплики контроллера на `nuc1`/`nuc2`, DaemonSet'ы на всех трёх нодах с
  toleration `dedicated`) и `docs/versions.md` (запись журнала проверки
  2026-12-23 с фактическими выводами) (трассировка: DoD).
- [x] 3.6 `openspec validate --all --strict` → без ошибок; закрыть чекбоксы
  tasks.md; архивировать change `openspec archive
  topolvm-nuc3-taint-toleration -y` (обновляет `openspec/specs/storage/topolvm-node-placement/spec.md`)
  (трассировка: DoD).

## Workflow follow-up

- Ветка `fix/topolvm-nuc3-taint-toleration`, коммит после проверок; PR в `main`.

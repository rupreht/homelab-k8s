# Tasks

## 1. Диагностика и фиксация

- [x] 1.1 Зафиксировать текущее состояние подов kube-vip: выполнить
  `kubectl -n kube-system get pods -o custom-columns='NAME:.metadata.name,REQ:.spec.containers[0].resources.requests,LIM:.spec.containers[0].resources.limits,QOS:.status.qosClass,PRIO:.spec.priorityClassName' | rg '^kube-vip-'`
  и `kubectl -n kube-system top pod | rg 'kube-vip|NAME'`; ожидаемо: `REQ`/`LIM`
  `<none>`, `QOS` `BestEffort`, `PRIO` `<none>`, потребление 1–5m CPU / 17–40Mi
  (трассировка: proposal Why, design Context) [US1] [US2].
  **Выполнено**: `kube-vip-nuc1/2/3` — `REQ <none>`, `LIM <none>`, `QOS
  BestEffort`, `PRIO <none>`, `spec.priority 0`; `top pod`: `nuc1` 5m/21Mi
  (лидер), `nuc2` 1m/17Mi, `nuc3` 2m/40Mi.
- [x] 1.2 Зафиксировать лидера VIP перед раскаткой:
  `kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}{"\n"}'`
  → `nuc1` (трассировка: design D3) [US4].
  **Выполнено**: `holderIdentity` = `nuc1` (VIP `192.168.88.2` на `nuc1`).

## 2. Манифест и раскатка

- [x] 2.1 В `k8s/kube-vip/kube-vip.yaml` заменить `resources: {}` на
  `requests: {cpu: 20m, memory: 64Mi}` / `limits: {cpu: 200m, memory: 128Mi}` и
  добавить в `spec` `priorityClassName: system-node-critical` (design D1, D2);
  проверить: `python3 -c "import yaml,sys; d=yaml.safe_load(open('k8s/kube-vip/kube-vip.yaml')); c=d['spec']['containers'][0]; print(c['resources'], d['spec']['priorityClassName'])"`
  → `{'requests': {'cpu': '20m', 'memory': '64Mi'}, 'limits': {'cpu': '200m', 'memory': '128Mi'}} system-node-critical`
  (трассировка: спека «Манифест-источник содержит значения») [US3].
  **Выполнено**: блок `resources` (20m/64Mi → 200m/128Mi) и
  `priorityClassName: system-node-critical` добавлены с комментариями;
  `kubectl apply --dry-run=client -f k8s/kube-vip/kube-vip.yaml` → `pod/kube-vip
  created (dry run)` (PyYAML на машине оператора отсутствует — YAML проверен
  dry-run'ом и `grep`).
- [x] 2.2 Раскатать на standby-ноды (`nuc2`, затем `nuc3`): `scp
  k8s/kube-vip/kube-vip.yaml 192.168.88.12:/tmp/kube-vip.yaml` и
  `ssh 192.168.88.12 'sudo install -m 0644 /tmp/kube-vip.yaml /opt/offline/kube-vip/kube-vip.yaml && sudo nuc-kube-vip'`
  (аналогично `192.168.88.13`); после каждой ноды проверить
  `kubectl -n kube-system get pod kube-vip-nuc2 -o jsonpath='{.spec.containers[0].resources}{" "}{.status.qosClass}{" "}{.spec.priorityClassName}{"\n"}'`
  → ресурсы, `Burstable`, `system-node-critical` (трассировка: design D3) [US1] [US2].
  **Выполнено**: на `nuc2` и `nuc3` обновлён
  `/opt/offline/kube-vip/kube-vip.yaml`, запущен `nuc-kube-vip`
  (`vip_interface` = `wlp0s20f3` и `wlo1` соответственно); поды
  перезапущены: `REQ map[cpu:20m memory:64Mi]`, `LIM map[cpu:200m
  memory:128Mi]`, `Burstable`, `system-node-critical`, `RESTARTS 0`.
- [x] 2.3 Раскатать на лидера (`nuc1`, `192.168.88.11`) тем же порядком
  команд; проверить `curl -k https://192.168.88.2:6443/livez` → `ok`,
  `kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}'`
  → одна из нод `nuc1`/`nuc2`/`nuc3`, все `kube-vip-*` в `Running`
  (трассировка: design D3, Migration Plan) [US4].
  **Выполнено**: `nuc1` обновлён; при рестарте пода лидера VIP штатно переехал
  на `nuc2` (`holderIdentity` = `nuc2`), `livez` → `ok`, все три
  `kube-vip-*` в `Running` (`RESTARTS 0`).

## 3. Проверка и документация

- [x] 3.1 Проверить ресурсы/QoS всех подов:
  `kubectl -n kube-system get pods -o custom-columns='NAME:.metadata.name,REQ:.spec.containers[0].resources.requests,LIM:.spec.containers[0].resources.limits,QOS:.status.qosClass' | rg '^kube-vip-'`
  → для `kube-vip-nuc1/2/3`: `REQ map[cpu:20m memory:64Mi]`,
  `LIM map[cpu:200m memory:128Mi]`, `QOS Burstable`
  (трассировка: спека «Все поды kube-vip имеют requests, limits и QoS Burstable»)
  [US1].
  **Выполнено**: все три пода — `map[cpu:20m memory:64Mi]`, `map[cpu:200m
  memory:128Mi]`, `Burstable`.
- [x] 3.2 Проверить приоритет:
  `kubectl -n kube-system get pods -o custom-columns='NAME:.metadata.name,PRIORITYCLASS:.spec.priorityClassName,PRIORITY:.spec.priority' | rg '^kube-vip-'`
  → все три пода: `system-node-critical`, `2000001000`
  (трассировка: спека «kube-vip имеет приоритет system-node-critical») [US2].
  **Выполнено**: все три пода — `system-node-critical`, `2000001000`.
- [x] 3.3 Проверить VIP и API: `curl -k https://192.168.88.2:6443/livez` → `ok`;
  `kubectl -n kube-system get pods | rg '^kube-vip-'` → 3 × `Running`;
  `ip -4 addr show | rg 192.168.88.2` на нодах → VIP/32 ровно на одной
  (лидере) (трассировка: спека «VIP и API доступны после раскатки») [US4].
  **Выполнено**: `livez` → `ok`, 3 × `Running`, `192.168.88.2/32` только на
  `nuc2` (лидер), на `nuc1`/`nuc3` — нет.
- [x] 3.4 Идемпотентность: повторно выполнить на одной ноде
  `sudo nuc-kube-vip`, затем сверить
  `ssh 192.168.88.12 'sha256sum /etc/kubernetes/manifests/kube-vip.yaml'` до и
  после → хеш совпадает, под не перезапускается лишний раз
  (трассировка: design «Проверка принципов проекта») [US3].
  **Выполнено**: на `nuc2` sha256 до и после повторного `sudo nuc-kube-vip`
  совпал (`6ece7c0e…f5bbfc2`), под `kube-vip-nuc2` `RESTARTS 0`.
- [x] 3.5 Обновить `k8s/kube-vip/README.md`: таблица «Полезные параметры»
  (`resources`, `priorityClassName`), блок «Проверка» (команды 3.1–3.2),
  предупреждение, что генератор v1.3.2 не выводит `resources`/
  `priorityClassName` и их нужно добавлять после перегенерации
  (трассировка: DoD).
  **Выполнено**: добавлены строки таблицы `resources.requests`/`limits` и
  `priorityClassName`, шаг 6 «Проверки» с ожидаемым выводом, предупреждение в
  шаге 1 «Установка» и раздел «Раскатка изменений манифеста на существующие
  ноды».
- [x] 3.6 Обновить `docs/plan.md` (строка про kube-vip — requests/limits и
  приоритет) и `docs/versions.md` (запись в «Журнал проверок» с датой,
  командами и фактом «до/после», новых пинов нет) (трассировка: DoD).
  **Выполнено**: `docs/plan.md` (строка kube-vip), `docs/versions.md`
  (шапка + раздел «2026-12-20 — Ресурсы и приоритет kube-vip static pod»).
- [x] 3.7 `openspec validate kube-vip-priority-resources --strict` → valid;
  архивация change — после ревью PR (трассировка: DoD).
  **Выполнено**: `openspec validate kube-vip-priority-resources --strict` →
  «Change 'kube-vip-priority-resources' is valid»; реализация смержена в `main`
  (PR #24, `17c6563`); change заархивирован 21.12.2026
  (`openspec/changes/archive/2026-12-21-kube-vip-priority-resources/`).

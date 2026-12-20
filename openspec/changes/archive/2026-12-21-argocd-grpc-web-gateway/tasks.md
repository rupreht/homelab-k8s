# Tasks

## 1. Манифест CiliumGatewayClassConfig и привязка к GatewayClass

- [x] 1.1 Создать `k8s/cilium/cilium-gateway-class-config.yaml`:
  `CiliumGatewayClassConfig` `cilium-homelab` в namespace `kube-system` с
  `spec.httpOptions.grpcWebTranslation.enabled: false` и шапкой-комментарием
  (назначение, порядок применения, почему отключена трансляция; трассировка:
  D1, D2). Проверка: `kubectl apply --dry-run=client -f
  k8s/cilium/cilium-gateway-class-config.yaml` → `created (dry run)`.
  **Выполнено**: манифест создан; `kubectl apply --dry-run=server -f …` →
  `ciliumgatewayclassconfig.cilium.io/cilium-homelab unchanged (server dry run)`.
- [x] 1.2 Применить манифест: `kubectl apply -f
  k8s/cilium/cilium-gateway-class-config.yaml`; проверка: `kubectl -n
  kube-system get ciliumgatewayclassconfig cilium-homelab -o
  jsonpath='{.spec.httpOptions.grpcWebTranslation.enabled}{"\n"}{.status.conditions[?(@.type=="Accepted")].status}'`
  → `false` и `True` (трассировка: D2). **Выполнено**: вывод `false` / `True`;
  повторный apply — `unchanged`.
- [x] 1.3 Привязать к GatewayClass: `kubectl patch gatewayclass cilium --type
  merge -p '{"spec":{"parametersRef":{"group":"cilium.io","kind":"CiliumGatewayClassConfig","name":"cilium-homelab","namespace":"kube-system"}}}'`;
  проверка: `kubectl get gatewayclass cilium -o
  jsonpath='{.spec.parametersRef.name}{"\n"}{.status.conditions[?(@.type=="Accepted")].status}'`
  → `cilium-homelab` и `True` (трассировка: D2). **Выполнено**: вывод
  `cilium-homelab` / `True`; повторный patch — `patched (no change)`.
- [x] 1.4 Дождаться обновления Envoy-конфига и проверить отсутствие фильтра
  трансляции: `kubectl -n argocd get ciliumenvoyconfig
  cilium-gateway-argocd-gateway -o json | jq -r
  '[.spec.resources[]|select(.["@type"]|test("Listener"))|.filterChains[].filters[0].typedConfig.httpFilters[].name]|unique|join(",")'`
  → `envoy.filters.http.grpc_stats,envoy.filters.http.router` (без
  `envoy.filters.http.grpc_web`; трассировка: D1, [US1]). **Выполнено**:
  вывод `envoy.filters.http.grpc_stats,envoy.filters.http.router`; фильтр
  `envoy.filters.http.grpc_web` ушёл через несколько секунд после patch.

## 2. Проверка gRPC-web через gateway и регрессия

- [x] 2.1 `curl -s -D - -o /dev/null -X POST
  https://argocd.homelab.lan/session.SessionService/Create -H
  'Content-Type: application/grpc-web+proto' --data-binary ''` → `HTTP/1.1 200
  OK`, `content-type: application/grpc-web+proto`, `grpc-status: 13`
  (`cardinality violation...`), не `404 page not found` (трассировка: D1,
  [US1]). **Выполнено**: `HTTP/1.1 200 OK`, `grpc-status: 13`,
  `grpc-message: cardinality violation: received no request message from
  non-client-streaming RPC` (до фикса — `404`, `grpc-status: 12`,
  `404 page not found`).
- [x] 2.2 `argocd login argocd.homelab.lan --grpc-web --skip-test-tls
  --username admin --password invalid` → `rpc error: code = Unauthenticated
  desc = Invalid username or password` (не `404`; трассировка: D3, [US1]).
  **Выполнено**: вывод `rpc error: code = Unauthenticated desc = Invalid
  username or password`.
- [x] 2.3 Регрессия остальных LAN-входов и REST/UI Argo CD:
  `curl -s -o /dev/null -w '%{http_code}\n' https://grafana.homelab.lan/` →
  `302`, `https://alertmanager.homelab.lan/` → `200`, `https://sso.homelab.lan/`
  → `302`, `https://argocd.homelab.lan/` → `200`; `curl -s -X POST
  https://argocd.homelab.lan/api/v1/session -H 'Content-Type: application/json'
  -d '{"username":"admin","password":"invalid"}'` → `Invalid username or
  password`; `/auth/login` → `303` на `sso.homelab.lan` (трассировка: D4,
  [US2]). **Выполнено**: коды `302`/`200`/`302`/`200`; REST —
  `{"error":"Invalid username or password","code":16,…}`; `/auth/login` —
  `location: https://sso.homelab.lan/realms/homelab/protocol/openid-connect/auth?client_id=argocd&…`.
- [x] 2.4 Проверить идемпотентность: повторно `kubectl apply -f
  k8s/cilium/cilium-gateway-class-config.yaml` → `unchanged`; повторный
  `kubectl patch gatewayclass cilium ...` → `patched` без изменения
  `parametersRef`; `kubectl -n argocd get gateway argocd-gateway -o
  jsonpath='{.status.listeners[*].conditions[?(@.type=="Programmed")].status}'`
  → `True` (трассировка: D2). **Выполнено**: `unchanged`; `patched (no
  change)`; оба listener `Programmed=True`.
- [x] 2.5 Проверить откат: `kubectl patch gatewayclass cilium --type json -p
  '[{"op":"remove","path":"/spec/parametersRef"}]'`, дождаться возврата
  фильтра `grpc_web` в `CiliumEnvoyConfig`, убедиться в возврате `404` на
  gRPC-web `curl`; затем повторить шаги 1.2–1.4 и 2.1–2.2 (трассировка:
  design «Откат»). **Выполнено**: после remove фильтр
  `envoy.filters.http.grpc_web` вернулся и gRPC-web снова `404`/`grpc-status:
  12`; после повторного `patch` — `200`/`grpc-status: 13` (конфиг Envoy
  применяется через несколько секунд).

## 3. Документация

- [x] 3.1 `k8s/cilium/README.md`: добавить `cilium-gateway-class-config.yaml`
  в таблицу «Файлы», раздел применения (apply + patch GatewayClass +
  повтор после пересоздания GatewayClass), «Проверка» (фильтры Envoy,
  gRPC-web через gateway) и «Удаление» (откат `parametersRef` + delete) с
  фактическим выводом (трассировка: D1–D4). **Выполнено**: строка в таблице
  «Файлы» + подраздел «Gateway API (L7)» → «gRPC-web через Gateway
  (`CiliumGatewayClassConfig`)» с apply/patch/проверкой/откатом.
- [x] 3.2 `k8s/gateway-api/README.md`: раздел про `CiliumGatewayClassConfig`
  (`grpcWebTranslation: false`) и почему gRPC-web проксируется как есть;
  ссылка на `k8s/cilium/README.md` (трассировка: D1). **Выполнено**: строка
  в «Полезные параметры», строка в «Диагностика» (`404 page not found` на
  gRPC-web) и абзац отката в «Удаление».
- [x] 3.3 `k8s/argocd/README.md`: заменить команды CLI в «Установке» и
  «Проверке» на `argocd login argocd.homelab.lan --grpc-web --skip-test-tls`;
  обновить «Диагностику» (gRPC-web `404` → причина и фикс; `WARNING: server
  is not configured with TLS` + `--skip-test-tls`; `kubectl port-forward` —
  альтернатива без gateway); убрать утверждение, что gateway проксирует
  только HTTP/1.1 (трассировка: D3, [US1]). **Выполнено**: шаг 9 «Установки»,
  пункт «CLI через gateway по gRPC-web» в «Почему так», блок «Проверки»,
  три строки «Диагностики» и «Ожидаемо».
- [x] 3.4 `docs/plan.md` (строка про Cilium Gateway API / Argo CD — упомянуть
  `CiliumGatewayClassConfig cilium-homelab`) и `docs/versions.md` (запись в
  журнал проверок: факты до/после и вывод команд) (трассировка: DoD).
  **Выполнено**: обновлены абзац про Argo CD, строка «Ingress / L7» и дерево
  репозитория в `docs/plan.md`; в `docs/versions.md` — запись «21.12.2026 —
  CLI Argo CD через LAN-gateway».

## 4. Доводка

- [x] 4.1 `openspec validate argocd-grpc-web-gateway --strict` и `openspec
  validate --all --strict` → без ошибок (трассировка: гейт реализации).
  **Выполнено**: `Change 'argocd-grpc-web-gateway' is valid`; `Totals: 14
  passed, 0 failed (14 items)`.
- [x] 4.2 `git status`/`git diff` — в коммите только файлы change'а и
  документации; ветка `fix/argocd-grpc-web-gateway`, коммит с осмысленным
  сообщением; PR в `main` (трассировка: правила Git). **Выполнено**: ветка
  `fix/argocd-grpc-web-gateway`, коммит `322e706` (7 файлов: change,
  манифест, README, docs), PR #29
  https://github.com/rupreht/homelab-k8s/pull/29.
- [x] 4.3 После merge PR — `openspec archive argocd-grpc-web-gateway`
  (обновить `openspec/specs/cluster/gitops-delivery/spec.md`, перенести
  change в `archive/`), отдельный commit/PR (трассировка: DoD). **Выполнено**:
  PR #29 смержен в `main` (squash, `7b38e7b`); спека `cluster/gitops-delivery`
  дополнена требованием «CLI-доступ к Argo CD через LAN-gateway по gRPC-web»,
  change перенесён в `openspec/changes/archive/2026-12-21-argocd-grpc-web-gateway/`.

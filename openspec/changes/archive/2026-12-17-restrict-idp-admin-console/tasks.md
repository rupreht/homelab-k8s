# Tasks: Закрыть публичный доступ к консоли администратора IdP

## Phase 1: Подготовка

- [x] 1.1 Проверить текущие правила HTTPRoute `keycloak` (только префикс `/`) и наличие фильтра `URLRewrite` в CRD Gateway API v1.6.3
  ```bash
  kubectl -n keycloak get httproute keycloak -o jsonpath='{.spec.rules[*].matches[*].path.value}{"\n"}'
  ```
  Ожидаемо: `/`

- [x] 1.2 Сверить спеку `openspec/specs/access/developer-access/spec.md` и активные изменения: требование о закрытии `/admin` отсутствует, конфликтов нет
  ```bash
  openspec list
  ```
  Ожидаемо: активный change `restrict-idp-admin-console` и ранее начатый `keycloak-statefulset-to-deployment`; спека `developer-access` не содержит требования про `/admin`

## Phase 2: Основа

- [x] 2.1 Добавить в `k8s/keycloak/values.yaml` правило `/admin` с фильтром `URLRewrite` → `/__admin_disabled__` перед правилом `/`
  ```bash
  grep -n -A14 'rules:' k8s/keycloak/values.yaml
  ```
  Ожидаемо: в `httpRoute.rules` есть правило с `value: /admin` и `ReplacePrefixMatch: /__admin_disabled__`, затем правило с `value: /`

- [x] 2.2 Отрендерить HTTPRoute из чарта и убедиться, что фильтр попал в манифест
  ```bash
  helm template keycloak codecentric/keycloakx --version 7.4.0 --namespace keycloak \
    -f k8s/keycloak/values.yaml --show-only templates/httproute.yaml | grep -A8 'value: /admin'
  ```
  Ожидаемо: в выводе есть `type: URLRewrite` и `replacePrefixMatch: /__admin_disabled__`

## Phase 3: Сценарии

- [x] 3.1 [US1] Применить HTTPRoute и проверить, что `/admin` и Admin REST API с публичного адреса отдают `404`
  ```bash
  helm template keycloak codecentric/keycloakx --version 7.4.0 --namespace keycloak \
    -f k8s/keycloak/values.yaml --show-only templates/httproute.yaml | kubectl apply -f -
  ssh 192.168.88.11 'for p in /admin/ /admin/realms/homelab/events; do curl -sk -o /dev/null -w "%{http_code} %{url_effective}\n" --resolve sso.homelab.lan:443:192.168.88.211 "https://sso.homelab.lan$p"; done'
  ```
  Ожидаемо: две строки с кодом `404`

- [x] 3.2 [US2] Проверить, что discovery и OIDC-страницы продолжают отвечать `200`
  ```bash
  ssh 192.168.88.11 'for p in /realms/homelab/.well-known/openid-configuration /realms/homelab/account/; do curl -sk -o /dev/null -w "%{http_code} %{url_effective}\n" --resolve sso.homelab.lan:443:192.168.88.211 "https://sso.homelab.lan$p"; done'
  ```
  Ожидаемо: обе строки с кодом `200`

- [x] 3.3 [US3] Проверить внутренний доступ администратора к Admin REST API через port-forward
  ```bash
  kubectl -n keycloak port-forward svc/keycloak-http 18080:80 >/tmp/keycloak-pf.log 2>&1 &
  PF=$!; sleep 2
  curl -sS -H 'Host: sso.homelab.lan' -o /dev/null -w '%{http_code}\n' \
    http://127.0.0.1:18080/admin/realms/homelab/events
  kill "$PF"
  ```
  Ожидаемо: `401` (Admin REST API доступен, требуется токен)

- [x] 3.4 Проверить идемпотентность повторного применения и отсутствие рестартов подов IdP/БД
  ```bash
  helm template keycloak codecentric/keycloakx --version 7.4.0 --namespace keycloak \
    -f k8s/keycloak/values.yaml --show-only templates/httproute.yaml | kubectl apply -f -
  kubectl -n keycloak get pods
  ```
  Ожидаемо: `kubectl diff` пуст (объект не меняется), поды `keycloak` и `keycloak-db-*` с `RESTARTS 0`

## Phase 4: Доводка

- [x] 4.1 Обновить `k8s/keycloak/README.md`: раздел о закрытии `/admin`, порядок применения через `helm template --show-only`, внутренний доступ администратора, факт проверки
  ```bash
  grep -n '/admin' k8s/keycloak/README.md
  ```
  Ожидаемо: есть раздел с описанием `404` для `/admin/`, командой применения HTTPRoute и внутренним доступом через port-forward

- [x] 4.2 Обновить `docs/plan.md`: в строке IdP и разделе текущего состояния отметить закрытие `/admin` с публичного адреса
  ```bash
  grep -n 'admin' docs/plan.md
  ```
  Ожидаемо: есть упоминание `/admin` в описании IdP/доступа

- [x] 4.3 Обновить `docs/versions.md`: запись в журнале проверок о change `restrict-idp-admin-console` (пины не менялись) с командами проверки
  ```bash
  grep -n 'restrict-idp-admin-console' docs/versions.md
  ```
  Ожидаемо: запись найдена

- [x] 4.4 Проверить спеку, README и откат; заархивировать change
  ```bash
  openspec validate restrict-idp-admin-console --strict
  openspec archive restrict-idp-admin-console
  ```
  Ожидаемо: валидация без ошибок, change перенесён в `openspec/changes/archive/`, спека `access/developer-access` дополнена требованием о недоступности `/admin`

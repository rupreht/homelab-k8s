# Tasks: Доступ к консоли администратора IdP только из приватных сетей

## Phase 1: Подготовка

- [x] 1.1 Проверить текущее правило HTTPRoute `/admin` и отсутствие `CiliumClusterwideNetworkPolicy`
  ```bash
  kubectl -n keycloak get httproute keycloak -o jsonpath='{.spec.rules[*].matches[*].path.value}{"\n"}'
  kubectl get ccnp keycloak-admin-private-only 2>&1
  ```
  Ожидаемо: в HTTPRoute есть `/admin` и `/`; `ccnp` не найдена (`NotFound`)

- [x] 1.2 Сверить каноническую спеку `openspec/specs/access/developer-access/spec.md` и активные изменения
  ```bash
  openspec list
  ```
  Ожидаемо: активный change `idp-admin-console-private-ips`; конфликтов с другими change нет

## Phase 2: Основа

- [x] 2.1 Убрать правило `/admin` с `URLRewrite` из `k8s/keycloak/values.yaml` (оставить только `/` для OIDC и остальных путей)
  ```bash
  helm template keycloak codecentric/keycloakx --version 7.4.0 --namespace keycloak \
    -f k8s/keycloak/values.yaml --show-only templates/httproute.yaml | grep -c 'value: /admin'
  ```
  Ожидаемо: `0`

- [x] 2.2 Создать `k8s/keycloak/ciliumnetworkpolicy-admin-private.yaml`: `CiliumClusterwideNetworkPolicy` на `reserved:ingress`, `/admin` только из `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `127.0.0.0/8`, `fc00::/7`, `fe80::/10`, `::1/128` (и `cluster`/`host`/`ingress` по identity), остальным — пути вне `/admin`; `fromCIDRSet` и `fromEntities` — в разных правилах, `egress` к `cluster`/`host` и loopback, `toPorts` 80/443/10000-20000
  ```bash
  kubectl apply --dry-run=server -f k8s/keycloak/ciliumnetworkpolicy-admin-private.yaml
  ```
  Ожидаемо: `ciliumclusterwidenetworkpolicy.cilium.io/keycloak-admin-private-only created (server dry run)`

## Phase 3: Сценарии

- [x] 3.1 [US1] Применить HTTPRoute и политику; проверить, что LAN (`192.168.88.0/24`) снова имеет доступ к `/admin` и Admin REST API
  ```bash
  helm template keycloak codecentric/keycloakx --version 7.4.0 --namespace keycloak \
    -f k8s/keycloak/values.yaml --show-only templates/httproute.yaml | kubectl apply -f -
  kubectl apply -f k8s/keycloak/ciliumnetworkpolicy-admin-private.yaml
  kubectl get ccnp keycloak-admin-private-only -o jsonpath='{.status.conditions[0].status} {.status.conditions[0].message}{"\n"}'
  for p in /admin/ /admin/realms/homelab/events /realms/homelab/.well-known/openid-configuration; do curl -sk -o /dev/null -w "%{http_code} $p\n" --resolve sso.homelab.lan:443:192.168.88.211 "https://sso.homelab.lan$p"; done
  ```
  Ожидаемо: `True Policy validation succeeded`; `/admin/` → `302`, `/admin/realms/homelab/events` → `401`, discovery → `200`

- [x] 3.2 [US2] Проверить, что с неприватного источника `/admin` закрыт (`403`), а остальные пути доступны; временная политика без LAN-CIDR, затем вернуть финальную
  ```bash
  # временный тест: приватные CIDR не включают 192.168.88.0/24
  kubectl patch ccnp keycloak-admin-private-only --type=json \
    -p='[{"op":"replace","path":"/spec/ingress/0/fromCIDRSet","value":[{"cidr":"203.0.113.0/24"}]}]'
  for p in /admin/ /admin/realms/homelab/events /realms/homelab/.well-known/openid-configuration; do curl -sk -o /dev/null -w "%{http_code} $p\n" --resolve sso.homelab.lan:443:192.168.88.211 "https://sso.homelab.lan$p"; done
  kubectl apply -f k8s/keycloak/ciliumnetworkpolicy-admin-private.yaml
  ```
  Ожидаемо: с ноутбука LAN (при исключённом 192.168.88.0/24) `/admin/` → `403`, `/admin/realms/homelab/events` → `403`, discovery → `200`; после `kubectl apply` финальная политика восстановлена

- [x] 3.3 [US3] Проверить, что OIDC-вход, discovery и `/realms/homelab/account/` не затронуты, а поды не перезапускались
  ```bash
  ssh 192.168.88.11 'for p in /realms/homelab/.well-known/openid-configuration /realms/homelab/account/; do curl -sk -o /dev/null -w "%{http_code}\n" --resolve sso.homelab.lan:443:192.168.88.211 "https://sso.homelab.lan$p"; done'
  kubectl -n keycloak get pods
  ```
  Ожидаемо: `200`, `200`; поды `keycloak` и `keycloak-db-*` с `RESTARTS 0`

- [x] 3.4 Проверить идемпотентность повторного применения
  ```bash
  helm template keycloak codecentric/keycloakx --version 7.4.0 --namespace keycloak \
    -f k8s/keycloak/values.yaml --show-only templates/httproute.yaml | kubectl diff -f -; echo "httproute_diff=$?"
  kubectl diff -f k8s/keycloak/ciliumnetworkpolicy-admin-private.yaml; echo "policy_diff=$?"
  ```
  Ожидаемо: `httproute_diff=0`, `policy_diff=0`

## Phase 4: Доводка

- [x] 4.1 Обновить `k8s/keycloak/README.md`: таблица файлов, раздел о доступе к `/admin` только из приватных сетей, порядок применения, проверка и факт
  ```bash
  grep -n 'ciliumnetworkpolicy-admin-private\|приватн' k8s/keycloak/README.md
  ```
  Ожидаемо: есть описание политики, приватных диапазонов, команды применения и проверки

- [x] 4.2 Обновить `docs/plan.md` и `docs/versions.md` под новое поведение (LAN снова имеет доступ к `/admin`, публичные адреса — `403`)
  ```bash
  grep -n 'приватн\|keycloak-admin-private' docs/plan.md docs/versions.md
  ```
  Ожидаемо: записи найдены в обоих файлах

- [x] 4.3 Проверить спеку, README и откат; заархивировать change
  ```bash
  openspec validate idp-admin-console-private-ips --strict
  openspec archive idp-admin-console-private-ips --yes
  ```
  Ожидаемо: валидация без ошибок, change перенесён в `openspec/changes/archive/`, спека `access/developer-access` обновлена

- [x] 4.4 Зафиксировать в `AGENTS.md` правило согласования ограничений доступа с оператором
  ```bash
  grep -n 'согласуй план с оператором' AGENTS.md
  ```
  Ожидаемо: правило найдено

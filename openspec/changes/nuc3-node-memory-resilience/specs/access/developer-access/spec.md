# Spec Delta

## Purpose

Даёт разработчикам лаборатории вход в Kubernetes по OIDC-токену IdP и личный изолированный namespace с квотами, а администратору — воспроизводимое из git заведение тенантов и разбор инцидентов по журналам входа и аудита. IdP Keycloak стартует в пределах `startupProbe` с бюджетом ресурсов и не размещается на `nuc3`.

## REMOVED Requirements

### Requirement: БД IdP реплицирована на три ноды с автоматическим primary

**Reason**: CNPG `keycloak-db` уменьшается с 3 до 2 инстансов и закрепляется на `nuc1`/`nuc2` (design D5) — 3-й инстанс на `nuc3` убирается ради памяти control-plane ноды.

**Migration**: Требование заменено на «БД IdP реплицирована на две ноды с автоматическим primary» (ниже).

## ADDED Requirements

### Requirement: БД IdP реплицирована на две ноды с автоматическим primary

IdP SHALL хранить пользователей, группы и клиентов в СУБД, реплицированной на
два экземпляра (по одному на `nuc1` и `nuc2`, принудительное анти-размещение),
с синхронной репликацией (`synchronous.number: 1`, `method: any`) и
автоматическим выбором нового primary при потере ноды.

#### Scenario: Два экземпляра на nuc1 и nuc2

- **WHEN** выполняют
  `kubectl -n keycloak get pods -l cnpg.io/cluster=keycloak-db -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
- **THEN** вывод содержит два пода в статусе `Running` на `nuc1` и `nuc2`
  (без `nuc3`)

#### Scenario: Потеря пода с primary

- **WHEN** удаляют под БД, который был primary
- **THEN** в течение 5 минут в кластере БД появляется primary на другой ноде, а `curl` из сценария discovery остаётся `200`

### Requirement: IdP Keycloak стартует в пределах startupProbe с бюджетом ресурсов

Deployment `keycloak` (`k8s/keycloak/deployment.yaml`) SHALL задавать
`resources` (`requests.cpu: 250m`, `requests.memory: 512Mi`,
`limits.cpu: "4"`, `limits.memory: 2Gi`), `startupProbe`
(`initialDelaySeconds: 30`, `periodSeconds: 15`, `timeoutSeconds: 5`,
`failureThreshold: 3` — бюджет 75 с) и `readinessProbe.timeoutSeconds: 5`;
`k8s/keycloak/values.yaml` SHALL содержать те же значения `resources`.

#### Scenario: Параметры проб и ресурсов в манифесте

- **WHEN** выполняют
  `kubectl -n keycloak get deploy keycloak -o jsonpath='{.spec.template.spec.containers[0].resources}'`
  и `kubectl -n keycloak get deploy keycloak -o jsonpath='{.spec.template.spec.containers[0].startupProbe}'`,
  а также `rg -n 'cpu: "4"|memory: 2Gi' k8s/keycloak/values.yaml`
- **THEN** `resources` содержат `requests` `250m`/`512Mi` и `limits`
  `4`/`2Gi`, `startupProbe` — `initialDelaySeconds: 30`,
  `periodSeconds: 15`, `timeoutSeconds: 5`, `failureThreshold: 3`, а
  `values.yaml` содержит `cpu: "4"` и `memory: 2Gi`

#### Scenario: Холодный старт проходит без рестартов

- **WHEN** выполняют `kubectl -n keycloak rollout restart deploy/keycloak`
  и `kubectl -n keycloak rollout status deploy/keycloak --timeout=120s`
- **THEN** вывод содержит `deployment "keycloak" successfully rolled out`,
  `kubectl -n keycloak get pod -l app.kubernetes.io/name=keycloakx -o jsonpath='{.items[0].status.containerStatuses[0].restartCount}'`
  равен `0`, а
  `curl -fsS -o /dev/null -w '%{http_code}' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration`
  возвращает `200`

## MODIFIED Requirements

### Requirement: Ёмкость компонентов на самых маленьких нодах

Компоненты фичи (2 экземпляра СУБД, IdP, оператор) SHALL помещаться в ёмкость
нод `nuc1`/`nuc2`, а инстансы СУБД и под IdP SHALL NOT размещаться на `nuc3`
(4 CPU / ~3.9 GiB): requests компонентов удовлетворены, поды в состоянии
`Running`. Под IdP использует `requests` `250m`/`512Mi` и `limits`
`4 CPU`/`2Gi`, что укладывается в свободную память `nuc1` (12 GiB) и `nuc2`
(16 GiB).

#### Scenario: Запросы компонентов удовлетворены

- **WHEN** фича развёрнута и администратор выполняет `kubectl top nodes` и
  `kubectl -n keycloak describe nodes`
- **THEN** все поды фичи `Running`, нет `Evicted`/`OOMKilled`, инстансы
  `keycloak-db` и под `keycloak` находятся на `nuc1`/`nuc2`, а запросы
  компонентов удовлетворены

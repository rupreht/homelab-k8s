# Spec Delta

## MODIFIED Requirements

### Requirement: Пилотные пост-bootstrap компоненты управляются из apps/

Манифесты пост-bootstrap компонентов, ранее применявшиеся вручную, SHALL быть
описаны как Applications в каталоге `apps/` (app-of-apps: root Application
создаёт дочерние), а их живые объекты MUST совпадать с git (`Synced`).

#### Scenario: Root Application создаёт дочерние Applications

- **WHEN** выполняют
  `kubectl -n argocd get application homelab-root -o jsonpath='{.status.sync.status}{"\n"}{.status.health.status}'`
  и `kubectl -n argocd get applications.argoproj.io -l app.kubernetes.io/part-of=homelab -o name`
- **THEN** `homelab-root` в `Synced`/`Healthy`, а дочерние Applications
  (LAN-gateway'и мониторинга и Hubble, `victoriametrics`, `keycloak`, `registry`)
  перечислены и имеют статус `Synced`; Application `public-gateway` отсутствует
  (удалён 23.12.2026, change `retire-public-gateway`)

#### Scenario: Управляемые компоненты живы после перехода на GitOps

- **WHEN** выполняют
  `kubectl -n monitoring get gateway monitoring-gateway -o jsonpath='{.status.addresses[0].value}'`,
  `kubectl -n monitoring get vmcluster metrics -o jsonpath='{.status.clusterStatus}'`,
  `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.status.phase}'` и
  `kubectl -n registry get deploy registry -o jsonpath='{.status.readyReplicas}'`
- **THEN** Gateway отдаёт `192.168.88.212`, `VMCluster` — `operational` (или
  `phase` не пустой), `Cluster keycloak-db` — `Cluster in healthy state` /
  `phase: Healthy`, а `readyReplicas` у registry равно `1`

# Design: Keycloak Deployment Migration

## Context

Keycloak развёрнут через чарт `codecentric/keycloakx` 7.4.0, который создаёт StatefulSet. При отказе ноды `nuc2` под `keycloak-0` не переместился автоматически — остался в статусе `Terminating`.

StatefulSet не обеспечивает быстрый failover для Keycloak в текущей конфигурации:
- Внешняя БД (CloudNativePG) — данные не в PVC Keycloak
- Нет необходимости в стабильных сетевых идентификаторах
- Нужен быстрый переезд на живую ноду при отказе

## Decision

Мигрировать с StatefulSet на Deployment путём создания custom manifest в `extraManifests`.

### Implementation

1. **Создать Deployment manifest** в `k8s/keycloak/deployment.yaml` с теми же параметрами, что и StatefulSet из чарта
2. **Удалить StatefulSet** через `helm uninstall` или manual delete
3. **Применить Deployment** через `kubectl apply`
4. **Обновить values.yaml** — задокументировать изменение
5. **Обновить README** — отразить новую процедуру установки

### Deployment Specification

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: keycloak
  namespace: keycloak
  labels:
    app.kubernetes.io/instance: keycloak
    app.kubernetes.io/name: keycloakx
    app.kubernetes.io/version: "26.8.1"
    helm.sh/chart: keycloakx-7.4.0
spec:
  replicas: 1
  selector:
    matchLabels:
      app.kubernetes.io/instance: keycloak
      app.kubernetes.io/name: keycloakx
  template:
    metadata:
      labels:
        app.kubernetes.io/instance: keycloak
        app.kubernetes.io/name: keycloakx
    spec:
      affinity:
        podAntiAffinity:
          preferredDuringSchedulingIgnoredDuringExecution:
          - podAffinityTerm:
              labelSelector:
                matchExpressions:
                - key: app.kubernetes.io/component
                  operator: NotIn
                  values:
                  - test
                matchLabels:
                  app.kubernetes.io/instance: keycloak
                  app.kubernetes.io/name: keycloakx
              topologyKey: topology.kubernetes.io/zone
            weight: 100
          requiredDuringSchedulingIgnoredDuringExecution:
          - labelSelector:
              matchExpressions:
              - key: app.kubernetes.io/component
                operator: NotIn
                values:
                - test
              matchLabels:
                app.kubernetes.io/instance: keycloak
                app.kubernetes.io/name: keycloakx
            topologyKey: kubernetes.io/hostname
      containers:
      - name: keycloak
        image: quay.io/keycloak/keycloak:26.8.1
        # ... (все env, volumes, probes из statefulset.yaml чарта)
```

### Migration Steps

1. **Backup current StatefulSet spec** (для референса)
2. **Create Deployment manifest** в git
3. **Delete StatefulSet** (или scale to 0)
4. **Apply Deployment**
5. **Verify pod scheduling** на живой ноде
6. **Test failover** (optional, можно отложить)

## Alternatives Considered

### Alternative 1: Use different chart
- Нет чарта с Deployment для Keycloak в codecentric repo
- Создание своего чарта — overkill для одной фичи

### Alternative 2: Patch StatefulSet to behave like Deployment
- Не рекомендуется — StatefulSet designed для stateful workloads
- Сложнее отлаживать

### Alternative 3: Accept StatefulSet limitation
- Не соответствует design.md из исходного change
- Медленный failover при отказе ноды

## Consequences

### Positive
- Быстрый failover при отказе ноды
- Соответствие design.md
- Простота масштабирования (если понадобится)

### Negative
- Отклонение от стандартного чарта
- Дополнительный манифест в git
- Нужна ручная миграция

### Neutral
- Данные в БД не теряются
- Service и HTTPRoute не меняются
- TLS и realm конфиг не меняются

## Migration Plan

### Phase 1: Preparation
- [ ] Создать Deployment manifest в `k8s/keycloak/deployment.yaml`
- [ ] Задокументировать в README новую процедуру

### Phase 2: Migration
- [ ] Удалить StatefulSet: `kubectl -n keycloak delete statefulset keycloak`
- [ ] Применить Deployment: `kubectl -n keycloak apply -f deployment.yaml`
- [ ] Проверить scheduling: `kubectl -n keycloak get pods -o wide`

### Phase 3: Verification
- [ ] Проверить доступность: `curl https://sso.homelab.lan/...`
- [ ] Проверить логины: `kubectl auth whoami` (через kubelogin)

## Rollback Plan

Если что-то пошло не так:
1. Удалить Deployment
2. Переустановить через Helm: `helm upgrade --install keycloak codecentric/keycloakx --version 7.4.0 -f values.yaml`
3. Данные в БД не потеряются

## References

- Original design: `openspec/changes/archive/2026-12-16-oidc-dev-namespaces/design.md`
- Chart templates: `/tmp/kc/keycloakx/templates/statefulset.yaml`
- Keycloak docs: https://www.keycloak.org/documentation
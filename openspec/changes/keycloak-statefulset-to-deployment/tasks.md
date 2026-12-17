# Tasks: Keycloak StatefulSet to Deployment Migration

## Phase 1: Preparation

- [x] 1.1 Create Deployment manifest `k8s/keycloak/deployment.yaml`
  - Extract spec from live StatefulSet (helm release keycloak, chart keycloakx 7.4.0)
  - Remove volumeClaimTemplates (not needed — all data in external PostgreSQL)
  - Preserve affinity, probes, resources, volumes from StatefulSet
  - Add RollingUpdate strategy with maxUnavailable=1, maxSurge=0

- [x] 1.2 Document migration in README
  - Add section "Миграция StatefulSet → Deployment"
  - Explain why Deployment instead of StatefulSet
  - Provide step-by-step migration procedure

## Phase 2: Migration

- [x] 2.1 Delete StatefulSet
  ```bash
  kubectl -n keycloak delete statefulset keycloak
  ```
  - This will delete pod keycloak-0
  - Service and HTTPRoute remain unchanged

- [x] 2.2 Apply Deployment
  ```bash
  kubectl -n keycloak apply -f k8s/keycloak/deployment.yaml
  ```
  - Deployment will create new pod on available node
  - Pod should schedule on nuc1 or nuc3 (nuc2 is NotReady)

- [x] 2.3 Verify pod scheduling
  ```bash
  kubectl -n keycloak get pods -o wide
  ```
  - Expected: pod Running on nuc1 or nuc3

## Phase 3: Verification

- [x] 3.1 Verify IdP availability
  ```bash
  curl -fsS -o /dev/null -w '%{http_code}\n' \
    https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration
  ```
  - Expected: 200

- [x] 3.2 Verify login flow (if kubelogin available)
  ```bash
  kubectl auth whoami -o yaml
  ```
  - Expected: username shows oidc:<user>

- [x] 3.3 Verify DB connectivity
  ```bash
  kubectl -n keycloak logs deployment/keycloak --tail=20
  ```
  - Expected: no DB connection errors

## Phase 4: Documentation Update

- [x] 4.1 Update values.yaml comment
  - Note that StatefulSet is replaced by Deployment
  - Reference deployment.yaml

- [x] 4.2 Update spec (if needed)
  - Check if spec.md requires changes for Deployment vs StatefulSet

## Rollback (if needed)

If migration fails:
```bash
# Delete Deployment
kubectl -n keycloak delete deployment keycloak

# Reinstall via Helm
helm upgrade --install keycloak codecentric/keycloakx \
  --namespace keycloak --version 7.4.0 -f k8s/keycloak/values.yaml
```

Data in PostgreSQL is preserved — no data loss.
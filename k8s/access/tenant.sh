#!/usr/bin/env bash
# tenant.sh — идемпотентное заведение тенанта разработчика dev-<логин>.
#
# Назначение: одной командой создать (или обновить) личный namespace
# разработчика и всё, что к нему прилагается:
#   * Namespace dev-<логин> с метками Pod Security `restricted` (enforce);
#   * RoleBinding группы IdP `k8s-dev-<логин>` на ClusterRole `edit`;
#   * ResourceQuota (квоты из спеки) + отдельная ResourceQuota
#     deny-high-priority (запрет подов с PriorityClass=high-priority);
#   * LimitRange (дефолты запроса/лимита контейнера).
#
# Почему так (openspec/changes/oidc-dev-namespaces/design.md, решение 6):
#   * kubectl apply по heredoc: повторный запуск ничего не меняет — без
#     генерации случайных значений и меток времени; поды не перезапускаются;
#   * права даются только группе IdP, а не конкретному пользователю: состав
#     группы администратор меняет в консоли IdP, а манифест в git не меняется;
#   * запрет high-priority — по образцу
#     k8s/priority-classes/resourcequota-deny-high-priority.yaml (квота со
#     scopeSelector по PriorityClass), иначе разработчик может вытеснить
#     системные поды;
#   * JSON-санитизация логина (`[a-z0-9-]+`) — защита от инъекции в имена
#     объектов и YAML.
#
# Предусловия:
#   * доступ к кластеру (kubectl с правами apply на namespace и quota —
#     администраторский kubeconfig, в т.ч. break-glass сертификатный);
#   * группа k8s-dev-<логин> есть в realm homelab (realm-homelab.json) и в неё
#     добавлен пользователь в консоли IdP — иначе RoleBinding создастся, но
#     права будут никому не выданы.
#
# Использование:
#   k8s/access/tenant.sh alice
#   k8s/access/tenant.sh bob
#
# Проверка (ожидаемо):
#   kubectl -n dev-alice get rolebinding,resourcequota,limitrange
#   kubectl get ns dev-alice -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}'
#   → restricted

set -euo pipefail

usage() {
  echo "Использование: $0 <логин>  (логин: только [a-z0-9-]+)" >&2
}

if [ "$#" -ne 1 ]; then
  usage
  exit 2
fi

LOGIN="$1"
if ! printf '%s' "${LOGIN}" | grep -Eq '^[a-z0-9-]+$'; then
  echo "ОШИБКА: логин '${LOGIN}' не соответствует шаблону [a-z0-9-]+" >&2
  usage
  exit 2
fi

command -v kubectl >/dev/null 2>&1 || { echo "ОШИБКА: нужен kubectl" >&2; exit 1; }
if ! kubectl get nodes >/dev/null 2>&1; then
  echo "ОШИБКА: нет доступа к кластеру — проверьте kubeconfig (администратор/break-glass)" >&2
  exit 1
fi

NS="dev-${LOGIN}"
GROUP="k8s-dev-${LOGIN}"

# apply обрабатывает документы по порядку: Namespace создаётся раньше
# namespaced-объектов. Повторный запуск даёт «unchanged» и ничего не меняет.
kubectl apply -f - <<EOF
# Namespace тенанта разработчика. Pod Security "restricted" (enforce):
# привилегированные поды отклоняются, а совместимый манифест запускается
# (пример и требования к образу — k8s/access/README.md).
apiVersion: v1
kind: Namespace
metadata:
  name: ${NS}
  labels:
    app.kubernetes.io/part-of: homelab
    app.kubernetes.io/managed-by: tenant.sh
    pod-security.kubernetes.io/enforce: restricted
    pod-security.kubernetes.io/enforce-version: latest
---
# Права разработчика: только группа IdP k8s-dev-<логин> (claim groups без
# префикса), роль edit — в пределах своего namespace.
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: dev-edit
  namespace: ${NS}
  labels:
    app.kubernetes.io/part-of: homelab
subjects:
  - kind: Group
    name: ${GROUP}
    apiGroup: rbac.authorization.k8s.io
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: edit
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: ${NS}-cnpg-view
  namespace: ${NS}
  labels:
    app.kubernetes.io/part-of: homelab
subjects:
  - kind: Group
    name: k8s-postgresql-cnpg-clients
    apiGroup: rbac.authorization.k8s.io
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: cnpg-cloudnative-pg-view
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: ${NS}-cnpg-edit
  namespace: ${NS}
  labels:
    app.kubernetes.io/part-of: homelab
subjects:
  - kind: Group
    name: k8s-postgresql-cnpg-clients
    apiGroup: rbac.authorization.k8s.io
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: cnpg-cloudnative-pg-edit
---
# Квоты тенанта (значения из спеки access/developer-access).
apiVersion: v1
kind: ResourceQuota
metadata:
  name: tenant-quota
  namespace: ${NS}
  labels:
    app.kubernetes.io/part-of: homelab
spec:
  hard:
    requests.cpu: "16"
    limits.cpu: "16"
    requests.memory: 16Gi
    limits.memory: 16Gi
    pods: "30"
    persistentvolumeclaims: "6"
    requests.storage: 60Gi
    services.loadbalancers: "3"
    services.nodeports: "0"
---
# Запрет подов с PriorityClass=high-priority в тенантском namespace
# (образец — k8s/priority-classes/resourcequota-deny-high-priority.yaml).
apiVersion: v1
kind: ResourceQuota
metadata:
  name: deny-high-priority
  namespace: ${NS}
  labels:
    app.kubernetes.io/part-of: homelab
spec:
  hard:
    pods: "0"
  scopeSelector:
    matchExpressions:
      - scopeName: PriorityClass
        operator: In
        values:
          - high-priority
---
# Дефолты ресурсов контейнера: без них под без requests/limits нарушил бы
# ResourceQuota (она требует явных requests/limits). Значения — из спеки.
apiVersion: v1
kind: LimitRange
metadata:
  name: tenant-limits
  namespace: ${NS}
  labels:
    app.kubernetes.io/part-of: homelab
spec:
  limits:
    - type: Container
      defaultRequest:
        cpu: 100m
        memory: 256Mi
      default:
        cpu: 500m
        memory: 512Mi
EOF

echo "==> тенант ${NS} готов (группа ${GROUP} → edit, ${GROUP}-admins → apiGroup: postgresql.cnpg.io)"
echo "Проверка:"
echo "  kubectl -n ${NS} get rolebinding,resourcequota,limitrange"
echo "  kubectl get ns ${NS} -o jsonpath='{.metadata.labels.pod-security\\.kubernetes\\.io/enforce}{\"\\n\"}'"

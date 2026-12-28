# Argo Rollouts — контроллер прогрессивного выката (v1.11.0)

Контроллер `Argo Rollouts` и его CRD (`Rollout`, `AnalysisTemplate`,
`AnalysisRun`, `Experiment`, `ClusterAnalysisTemplate`) в отдельном namespace
`argo-rollouts`. Нужен приложению `raspisatr` (change
`89-argocd-progressive-delivery` в репозитории raspisatr): api выкатывается
ресурсом `Rollout` вместо `Deployment` — BlueGreen/Canary, анализ на метриках
и автоматический откат. Argo CD progressive delivery не делает: он только
синхронизирует манифесты, шаги/паузы/анализ ведёт этот контроллер.

## Файлы

| Файл | Назначение |
|---|---|
| `k8s/argo-rollouts/namespace.yaml` | Namespace `argo-rollouts` (метка `app.kubernetes.io/part-of: homelab`) |
| `k8s/argo-rollouts/install.yaml` | Официальный `install.yaml` релиза **v1.11.0**, адаптированный под закрытый контур: образ из приватного registry `192.168.88.210:5000/argoproj/argo-rollouts:v1.11.0`, `imagePullPolicy: IfNotPresent`, `namespace: argo-rollouts` у namespaced-ресурсов, requests/limits (`50m`/`128Mi` → `200m`/`256Mi`), `priorityClassName: medium-priority` у Deployment контроллера |
| `apps/argo-rollouts/application.yaml` | Argo CD Application `argo-rollouts` (`project: homelab`, ручной синк, **без prune**, `ServerSideApply=true` — CRD > 256 KiB, client-side apply падает на лимите аннотации) |
| `apps/homelab-project.yaml` | AppProject расширен: destination namespace `argo-rollouts` и `apiextensions.k8s.io/CustomResourceDefinition` в `clusterResourceWhitelist` |
| `images/common/images.list` | Пин образа `quay.io/argoproj/argo-rollouts:v1.11.0@sha256:33929dff…` (manifest list) |
| `docs/versions.md` | Пин версии и журнал |

## Предварительные требования

1. Кластер поднят, Argo CD `v3.6.7` (namespace `argocd`) с AppProject
   `homelab` и app-of-apps `homelab-root` — [`../argocd/README.md`](../argocd/README.md).
2. Приватный registry `192.168.88.210:5000` запущен — [`../registry/README.md`](../registry/README.md).
3. Образ контроллера скопирован в приватный registry (закрытый контур, ноды
   не ходят в `quay.io`):

   ```bash
   crane copy --insecure quay.io/argoproj/argo-rollouts:v1.11.0 \
     192.168.88.210:5000/argoproj/argo-rollouts:v1.11.0
   ```

   Проверка: `curl -sS http://192.168.88.210:5000/v2/argoproj/argo-rollouts/tags/list`
   → `{"name":"argoproj/argo-rollouts","tags":["v1.11.0"]}`.
4. Обновлённый `apps/homelab-project.yaml` применён (иначе Argo CD отклонит
   CRD/namespace `argo-rollouts`): `kubectl apply -f apps/homelab-project.yaml`.

## Установка

```bash
# 1. AppProject с destination argo-rollouts и CRD в whitelist (идемпотентно)
kubectl apply -f apps/homelab-project.yaml
# 2. Application argo-rollouts (идемпотентно)
kubectl apply -f apps/argo-rollouts/application.yaml
# 3. Ручной синк (syncPolicy.automated не задаётся; PRUNE ЗАПРЕЩЁН —
#    prune удалил бы CRD вместе с Rollout/AnalysisTemplate'ами приложения)
argocd app sync argo-rollouts
argocd app wait argo-rollouts --health
```

Без Argo CD (ручная проверка манифестов; порядок — сначала namespace):

```bash
kubectl apply -f k8s/argo-rollouts/namespace.yaml
kubectl apply --server-side -f k8s/argo-rollouts/install.yaml
```

## Проверка

```bash
kubectl get crd rollouts.argoproj.io analysistemplates.argoproj.io \
  analysisruns.argoproj.io experiments.argoproj.io
kubectl -n argo-rollouts get pods
kubectl -n argo-rollouts get deploy argo-rollouts \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
kubectl -n argocd get application argo-rollouts \
  -o jsonpath='{.status.sync.status}{" "}{.status.health.status}{"\n"}'
```

Ожидаемо:

- `kubectl get crd` печатает 4 CRD `*.argoproj.io` со статусом
  `Established`;
- под `argo-rollouts-…` в `argo-rollouts` — `1/1 Running` (контроллер и
  notifications в одном поде);
- образ — `192.168.88.210:5000/argoproj/argo-rollouts:v1.11.0`;
- Application `argo-rollouts` — `Synced Healthy`.

Проверка работы контроллера (без приложения raspisatr):

```bash
kubectl -n argo-rollouts logs deploy/argo-rollouts --tail=20 | grep -i "controller\|started"
```

## Удаление

```bash
# удалить Application без каскадного удаления ресурсов (--cascade=orphan),
# затем — манифесты; CRD удаляются последними (их удаление сносит все
# Rollout/AnalysisTemplate/AnalysisRun во всех namespace!)
kubectl -n argocd patch application argo-rollouts --type=merge -p '{"metadata":{"finalizers":null}}'
kubectl -n argocd delete application argo-rollouts --cascade=orphan
kubectl delete -f k8s/argo-rollouts/install.yaml
kubectl delete -f k8s/argo-rollouts/namespace.yaml
```

Остаётся после отката: образ в приватном registry (безвредно), записи
`docs/versions.md`/`images/common/images.list` до `git revert` коммита change.
Rollout'ы приложения raspisatr без CRD работать не смогут — откат инфраструктуры
делается только вместе с откатом raspisatr на `Deployment`.

## Диагностика

- Контроллер не запускается: образ не найден в registry (см. шаг 3
  предусловий), `kubectl -n argo-rollouts describe pod -l
  app.kubernetes.io/name=argo-rollouts`.
- Argo CD отклоняет синк `CustomResourceDefinition`/`Namespace` — не применён
  `apps/homelab-project.yaml` или синкается не `homelab-root`.
- Синк с `--prune` запрещён: CRD и Rollout'ы продуктовых приложений будут
  удалены.

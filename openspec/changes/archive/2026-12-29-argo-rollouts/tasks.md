# Tasks

## 1. Подготовка

- [x] 1.1 Скопировать образ `quay.io/argoproj/argo-rollouts:v1.11.0` в
  приватный registry: `crane copy --insecure quay.io/argoproj/argo-rollouts:v1.11.0
  192.168.88.210:5000/argoproj/argo-rollouts:v1.11.0`; проверить
  `curl -sS http://192.168.88.210:5000/v2/argoproj/argo-rollouts/tags/list` →
  `"tags":["v1.11.0"]`, дайджест manifest list — `sha256:33929dff…`.
- [x] 1.2 Закрепить пин в `images/common/images.list` (диджест) и
  `docs/versions.md` (строка + журнал 28.12.2026).

## 2. Основа

- [x] 2.1 Добавить `k8s/argo-rollouts/namespace.yaml` (namespace
  `argo-rollouts`, метка `app.kubernetes.io/part-of: homelab`) и
  `k8s/argo-rollouts/install.yaml` (официальный install.yaml v1.11.0: образ
  зеркала, `imagePullPolicy: IfNotPresent`, `namespace: argo-rollouts` у
  namespaced-ресурсов, requests/limits, `priorityClassName: medium-priority`).
  Проверка: `kubectl apply --server-side --dry-run=server -f
  k8s/argo-rollouts/namespace.yaml -f k8s/argo-rollouts/install.yaml` без
  ошибок (CRD > 256 KiB — client-side apply падает на лимите аннотации,
  поэтому Application синкается с `ServerSideApply=true`).
- [x] 2.2 Расширить `apps/homelab-project.yaml`: destination `argo-rollouts`,
  `apiextensions.k8s.io/CustomResourceDefinition` в
  `clusterResourceWhitelist`. Проверка: `kubectl apply -f
  apps/homelab-project.yaml`; `dev-raspisatr`-прав не прибавилось.
- [x] 2.3 Добавить `apps/argo-rollouts/application.yaml` (Application
  `argo-rollouts`, ручной синк, без prune) и README компонента
  `k8s/argo-rollouts/README.md` по шаблону (Файлы, Предварительные условия,
  Установка, Проверка, Удаление).

## 3. Сценарии

- [x] 3.1 Применить приложение и синк: `kubectl apply -f
  apps/argo-rollouts/application.yaml`, `argocd app sync argo-rollouts`.
  Проверка: `kubectl get crd rollouts.argoproj.io analysistemplates.argoproj.io
  analysisruns.argoproj.io experiments.argoproj.io` — 4 CRD; `kubectl -n
  argo-rollouts get pods` — `1/1 Running`; `kubectl -n argocd get app
  argo-rollouts` — `Synced Healthy` (US1).
- [x] 3.2 Проверить закреплённую версию: `kubectl -n argo-rollouts get deploy
  argo-rollouts -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'`
  → `192.168.88.210:5000/argoproj/argo-rollouts:v1.11.0` (US2).
- [x] 3.3 Проверить, что приложение raspisatr не получило cluster-scoped прав:
  `kubectl -n argocd get appproject raspisatr -o jsonpath='{.spec.destinations}'`
  → только `dev-raspisatr` (US3).

## 4. Доводка

- [x] 4.1 Обновить `docs/plan.md` (список Applications) и `docs/versions.md`;
  идемпотентность проверена повторным `kubectl apply` + `argocd app sync`.
- [x] 4.2 Откат описан в README и design (`delete application --cascade=orphan`
  → install.yaml → namespace, CRD последними).

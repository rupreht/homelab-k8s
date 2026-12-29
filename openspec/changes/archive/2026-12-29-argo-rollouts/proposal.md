# Proposal: контроллер Argo Rollouts для прогрессивного выката

## Why

Приложению `raspisatr` нужен прогрессивный выкат api (BlueGreen и Canary с
анализом метрик и автоматическим откатом): Argo CD сам этого не умеет — он
лишь синхронизирует манифесты и показывает здоровье. Нужен контроллер
`Argo Rollouts` с CRD `Rollout`/`AnalysisTemplate`/`AnalysisRun`/`Experiment`.
Ставить его вместе с приложением `raspisatr` нельзя: приложение продукта
ограничено namespaced-ресурсами в `dev-raspisatr`, а CRD и кластерные роли —
инфраструктурный слой кластера.

## What Changes

- Отдельная инфраструктурная Argo CD-аппликация `argo-rollouts` в
  namespace `argo-rollouts`: официальный `install.yaml` закреплённой версии
  v1.11.0 (CRD, ServiceAccount, ClusterRole/Binding, Deployment контроллера),
  образ из приватного registry.
- AppProject `homelab` расширяется destination'ом `argo-rollouts` и CRD в
  `clusterResourceWhitelist`; `dev-raspisatr` и прочие destination'ы не
  расширяются cluster-scoped правами.
- Пины: версия контроллера в `docs/versions.md`, образ в
  `images/common/images.list`, зеркало в `192.168.88.210:5000/argoproj/argo-rollouts`.

## Вне области

- Манифесты приложения raspisatr (`Rollout api`, `AnalysisTemplate`, стратегии
  BlueGreen/Canary) — живут в репозитории raspisatr (change
  `89-argocd-progressive-delivery`).
- Прогрессивный выкат остальных приложений лаборатории (webui, ops и т.д.).
- Автосинк Argo CD и установка ingress-контроллеров/mesh для деления трафика.

Затрагиваемые пути: `k8s/argo-rollouts/`, `apps/argo-rollouts/`,
`apps/homelab-project.yaml`, `images/common/images.list`, `docs/versions.md`,
`docs/plan.md`. Внешние эффекты: новые CRD в кластере, namespace
`argo-rollouts`, образ в приватном registry.

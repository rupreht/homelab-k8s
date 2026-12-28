# Design: контроллер Argo Rollouts

## Целевая среда

Кластер homelab (3× NUC, kubeadm v1.36.8, Cilium 1.20.5), Argo CD v3.6.7
(`argocd`), GitOps-контур `apps/` (app-of-apps `homelab-root`), приватный
registry `192.168.88.210:5000`. См. `docs/plan.md`, `docs/versions.md`.

## Пины и поставка (закрытый контур)

- Контроллер Argo Rollouts **v1.11.0** — официальный `install.yaml` релиза
  `https://github.com/argoproj/argo-rollouts/releases/tag/v1.11.0`
  (проверено 28.12.2026: `install.yaml` и `argo-rollouts-checksums.txt`).
- Образ `quay.io/argoproj/argo-rollouts:v1.11.0` (manifest list
  `sha256:33929dffd2f74bb328e16b0575c821a5afcee0c032465145b6ffd2ba491212fb`)
  скопирован `crane copy --insecure` в приватный registry
  `192.168.88.210:5000/argoproj/argo-rollouts:v1.11.0`; в манифесте — тег
  зеркала с `imagePullPolicy: IfNotPresent`. Пин также в
  `images/common/images.list` (запекание в golden-образы нод) и
  `docs/versions.md`.
- Адаптация `install.yaml`: `namespace: argo-rollouts` у namespaced-ресурсов,
  requests/limits `50m`/`128Mi` → `200m`/`256Mi`, `priorityClassName:
  medium-priority` (namespace без метки high-priority), `imagePullPolicy:
  IfNotPresent`.

## Сетевые требования

Контроллеру нужен только доступ к Kubernetes API (in-cluster, штатный
ServiceAccount/ClusterRole из `install.yaml`) и к VictoriaMetrics (vmselect в
`monitoring`) для AnalysisRun приложения raspisatr — исходящий HTTP из
`argo-rollouts` в `monitoring`; отдельных NetworkPolicy/Ingress контроллер не
требует. Метрик-сервис `argo-rollouts-metrics:8090` остаётся внутренним.

## Порядок применения и откат

Применение: `kubectl apply -f apps/homelab-project.yaml`, `kubectl apply -f
apps/argo-rollouts/application.yaml`, `argocd app sync argo-rollouts` (без
`--prune`), проверки — `k8s/argo-rollouts/README.md`. Идемпотентно
(`kubectl apply`, ручной синк).

Откат: `kubectl -n argocd delete application argo-rollouts --cascade=orphan`,
затем `kubectl delete -f k8s/argo-rollouts/install.yaml` и namespace (CRD
удаляются последними — их удаление сносит все `Rollout`/`AnalysisTemplate`).
Остаётся: образ в registry, записи пинов до `git revert`. Rollout'ы
raspisatr без CRD не работают — инфраструктуру откатывают только вместе с
откатом raspisatr на `Deployment`.

## Риски

- **Prune запрещён**: `--prune` удалил бы CRD → удаление Rollout всех
  приложений. Синк только вручную без prune.
- **Ёмкость**: 1 под контроллера, requests `50m`/`128Mi` — пренебрежимо для
  nuc3 (самая маленькая нода), контроллер может встать на любую ноду.
- **Кворум etcd**: контроллер не трогает control-plane; +1 под не влияет.
- **TopoLVM**: постоянных томов не требуется (emptyDir `/tmp`,
  `plugin-bin`), PVC не создаются.
- **Доступы**: CRD в `clusterResourceWhitelist` AppProject `homelab` —
  единственное расширение кластерных прав; приложение raspisatr
  cluster-scoped прав не получает (Rollout/AnalysisTemplate — namespaced в
  `dev-raspisatr`).

## Проверка принципов проекта

| Гейт | Статус |
|---|---|
| Пины с источником, без latest/плавающих тегов | соблюдено: v1.11.0 + дайджест, ссылка на релиз и дату проверки |
| Закрытый контур поставки | соблюдено: образ в приватном registry + `images/common/images.list` |
| Идемпотентность применения | соблюдено: `kubectl apply` + ручной синк |
| Секретов в git нет | соблюдено: `argo-rollouts-notification-secret` из upstream пуст, значений нет |
| Критерий успеха — команда и вывод | соблюдено: проверки в `k8s/argo-rollouts/README.md` и спеке |
| Порядок применения и откат | соблюдено: разделы выше и в README |
| Ёмкость nuc3 | соблюдено: requests `50m`/`128Mi` |
| Топология/кворум etcd | не затрагивается |
| TopoLVM | PVC нет |

# cluster/progressive-delivery Specification

## Purpose

Прогрессивный выкат приложений кластера: контроллер Argo Rollouts в namespace `argo-rollouts` с CRD `Rollout`, `AnalysisTemplate`, `AnalysisRun`, `Experiment`, `ClusterAnalysisTemplate`, установленный отдельной Argo CD-апликацией `argo-rollouts` из закрытого контура (приватный registry `192.168.88.210:5000`, закреплённая версия v1.11.0). Приложение `raspisatr` остаётся в границах namespaced-ресурсов `dev-raspisatr` и cluster-scoped прав не получает.

## Requirements

### Requirement: Контроллер Argo Rollouts закреплённой версии

В кластере SHALL быть установлен контроллер Argo Rollouts v1.11.0 с CRD
`Rollout`, `AnalysisTemplate`, `AnalysisRun`, `Experiment`,
`ClusterAnalysisTemplate` отдельной Argo CD-апликацией `argo-rollouts` в
namespace `argo-rollouts`; образ SHALL браться из приватного registry
`192.168.88.210:5000/argoproj/argo-rollouts:v1.11.0`. Приложение `raspisatr`
MUST NOT получать cluster-scoped прав и MUST управлять только
namespaced-ресурсами в `dev-raspisatr`.

#### Scenario: CRD и контроллер готовы

- **WHEN** выполняют
  `kubectl get crd rollouts.argoproj.io analysistemplates.argoproj.io analysisruns.argoproj.io experiments.argoproj.io`
  и `kubectl -n argo-rollouts get pods`
- **THEN** вывод первого запроса содержит 4 CRD `*.argoproj.io` (Established),
  второй — под контроллера `1/1 Running`

#### Scenario: Версия контроллера закреплена

- **WHEN** выполняют
  `kubectl -n argo-rollouts get deploy argo-rollouts -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'`
  и `rg -n 'argo-rollouts:v1.11.0' k8s/argo-rollouts/install.yaml docs/versions.md images/common/images.list`
- **THEN** первый вывод — `192.168.88.210:5000/argoproj/argo-rollouts:v1.11.0`,
  второй печатает совпадения в трёх файлах (пин v1.11.0)

#### Scenario: Приложение raspisatr не получает cluster-scoped прав

- **WHEN** выполняют
  `kubectl -n argocd get appproject raspisatr -o jsonpath='{.spec.destinations}'`
  и `kubectl -n argocd get app raspisatr -o jsonpath='{.spec.source.path}'`
- **THEN** destination остаётся только `dev-raspisatr`, а источник — `deploy/k8s`
  (namespaced `Rollout`/`AnalysisTemplate`, cluster-scoped ресурсов нет)

#### Scenario: Application argo-rollouts синхронизирована

- **WHEN** выполняют
  `kubectl -n argocd get application argo-rollouts -o jsonpath='{.status.sync.status}{" "}{.status.health.status}{"\n"}'`
- **THEN** вывод — `Synced Healthy`

### Requirement: Доставка образа в закрытом контуре

Образ контроллера SHALL быть скопирован в приватный registry
`192.168.88.210:5000/argoproj/argo-rollouts:v1.11.0` и закреплён в
`images/common/images.list`, а манифесты SHALL ставить его с
`imagePullPolicy: IfNotPresent`.

#### Scenario: Образ доступен в приватном registry

- **WHEN** выполняют
  `curl -sS http://192.168.88.210:5000/v2/argoproj/argo-rollouts/tags/list`
- **THEN** ответ содержит `"tags":["v1.11.0"]`

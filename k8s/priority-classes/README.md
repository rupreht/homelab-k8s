# PriorityClass — приоритеты планировщика и защита `high-priority`

**PriorityClass** задаёт приоритет пода для планировщика и вытеснения
(preemption): при нехватке ресурсов поды с большим `value` вытесняют поды с
меньшим. В лаборатории три класса отделяют системные компоненты от приложений и
CI/CD.

> **Почему это важно для безопасности.** В кластере, где не все пользователи
> доверенные, злоумышленник может создать под с самым высоким приоритетом и
> вытеснить чужие поды/не дать им запланироваться. Поэтому `high-priority`
> закрыт двумя механизмами: `ResourceQuota` в прикладных namespace (как
> рекомендует документация Kubernetes) и cluster-wide
> `ValidatingAdmissionPolicy` — см. «Ограничение `high-priority`».

## Файлы

| Файл | Назначение |
| --- | --- |
| `priorityclass.yaml` | Три `PriorityClass`: `high-priority` (2000000), `medium-priority` (1005000), `low-priority` (1000000) |
| `resourcequota-deny-high-priority.yaml` | `ResourceQuota` для прикладного namespace: `hard.pods: "0"` со `scopeSelector` по `PriorityClass=high-priority` — запрещает поды с этим классом |
| `validatingadmissionpolicy-high-priority.yaml` | `ValidatingAdmissionPolicy` + `Binding`: cluster-wide запрет `high-priority` везде, кроме namespace с меткой `priority.homelab.io/allow-high-priority=true` |
| `README.md` | этот файл |

## Схема

```
                        value        кто использует
system-node-critical   2000001000   встроенный (kubelet; cilium-agent, cilium-envoy)
system-cluster-critical 2000000000  встроенный (cilium-operator, control-plane)
        ...
high-priority           2000000    системные компоненты (PV/CSI-контроллеры,
                                    private registry) — только в разрешённых NS
medium-priority         1005000    продуктивные приложения
low-priority            1000000    CI/CD и второстепенные задачи
(без priorityClassName)       0    обычные поды
```

> Встроенные классы `system-node-critical`/`system-cluster-critical` использует
> Cilium: `cilium-agent` и `cilium-envoy` — `system-node-critical`,
> `cilium-operator` — `system-cluster-critical`
> ([`../cilium/README.md`](../cilium/README.md)). `ValidatingAdmissionPolicy`
> `restrict-high-priority` их не блокирует (проверяет только `high-priority`),
> поэтому метка `priority.homelab.io/allow-high-priority` на `kube-system` не
> нужна.

Чем больше `value`, тем «важнее» под: при нехватке ресурсов планировщик
вытесняет поды с меньшим приоритетом в пользу подов с большим. Приоритет также
влияет на порядок планирования в очереди, но **не** заменяет `requests/limits`
(QoS) и не ограничивает потребление ресурсов.

## Предварительные требования

1. Кластер инициализирован (`kubeadm init`, Фаза 2 в
   [`../../docs/plan.md`](../../docs/plan.md)), `kubectl` настроен на VIP
   `192.168.88.2:6443` ([`../kube-vip/README.md`](../kube-vip/README.md)).

2. Kubernetes **>= 1.30** — для `ValidatingAdmissionPolicy` в стабильном
   `admissionregistration.k8s.io/v1`. В лаборатории — v1.36.7.

3. Права кластерного администратора: создание `priorityclasses`,
   `validatingadmissionpolicies`, `validatingadmissionpolicybindings`,
   `resourcequotas`.

4. Порядок не важен для самих объектов (все независимы), но применять их нужно
   **до** установки рабочих нагрузок, которые используют эти классы.

## Установка

Порядок: сначала классы, затем ограничения. Всё применяется сразу после
`kubeadm init`, до Cilium и прочих рабочих нагрузок (PriorityClass не зависит от
CNI).

```bash
kubectl apply -f k8s/priority-classes/priorityclass.yaml
kubectl apply -f k8s/priority-classes/validatingadmissionpolicy-high-priority.yaml
kubectl apply -f k8s/priority-classes/resourcequota-deny-high-priority.yaml
```

> На нодах из preseed-носителя ([`../../packer/preseed/README.md`](../../packer/preseed/README.md))
> шаг выполняется автоматически: манифесты лежат в `/opt/offline/priority-classes/`,
> юнит `nuc-priority-classes.service` применяет их после `kubeadm init`. Ручной
> `kubectl apply` ниже нужен для golden-образа и ручной установки.

- `priorityclass.yaml` — cluster-scoped, идемпотентен (`kubectl apply`
  обновляет существующие классы).
- `validatingadmissionpolicy-high-priority.yaml` — тоже cluster-scoped; до
  появления подов с `high-priority` policy ни на что не влияет.
- `resourcequota-deny-high-priority.yaml` — **namespaced**: файл создаёт квоту в
  `default`. Для каждого прикладного namespace её нужно применить отдельно
  (см. ниже).

### `ResourceQuota` в каждый прикладной namespace

`ResourceQuota` — namespaced объект, cluster-wide квоты не бывает. Файл
`resourcequota-deny-high-priority.yaml` создаёт квоту `deny-high-priority` в
`default`. Скопируйте объект в каждый namespace, где `high-priority` запрещён,
изменив `metadata.namespace`:

```bash
# пример: запрет high-priority в namespace demo
sed 's/^  namespace: default$/  namespace: demo/' \
  k8s/priority-classes/resourcequota-deny-high-priority.yaml \
  | kubectl apply -f -
```

> В системные namespace, где `high-priority` реально нужен (`kube-system`,
> `registry`, `topolvm-system`, `monitoring`), квоту `deny-high-priority` **не
> создавайте** и помечайте их меткой `priority.homelab.io/allow-high-priority=true`
> (см. «Как выдать приложению высокий приоритет»). Без метки policy отклонит
> поды с `high-priority` даже там.

## Проверка

```bash
# классы созданы, у каждого свой value и globalDefault=false
kubectl get priorityclass

# policy и binding на месте
kubectl get validatingadmissionpolicy restrict-high-priority
kubectl get validatingadmissionpolicybinding restrict-high-priority

# квота в default и её лимит (pods: 0 для high-priority)
kubectl describe resourcequota -n default deny-high-priority
```

Ожидаемо: в `kubectl get priorityclass` есть `high-priority` (`2000000`),
`medium-priority` (`1005000`), `low-priority` (`1000000`) с
`GLOBAL-DEFAULT=false`; policy/binding — `restrict-high-priority`; в квоте
`pods: 0 / 0` (scoped по `high-priority`).

### Проверка запрета

Под с `high-priority` в namespace без разрешающей метки (например, `default`)
создать нельзя:

```bash
kubectl -n default run probe-high --image=busybox --restart=Never \
  --overrides='{"spec":{"priorityClassName":"high-priority"}}' -- sleep 3600
```

Ожидаемо: `Error from server (Forbidden): ... priorityClassName=high-priority
разрешён только в namespace с меткой ...` (сработал `ValidatingAdmissionPolicy`)
либо `exceeded quota: deny-high-priority ...` (сработала квота). В обоих случаях
под **не** создаётся.

### Проверка разрешения

```bash
kubectl create namespace priority-demo
kubectl label namespace priority-demo priority.homelab.io/allow-high-priority=true

kubectl -n priority-demo run probe-high --image=busybox --restart=Never \
  --overrides='{"spec":{"priorityClassName":"high-priority"}}' -- sleep 3600

kubectl -n priority-demo get pod probe-high \
  -o jsonpath='{.spec.priorityClassName}{"\n"}'
```

Ожидаемо: под создан, `jsonpath` печатает `high-priority`.

Убрать тестовые объекты:

```bash
kubectl delete namespace priority-demo --ignore-not-found
kubectl -n default delete pod probe-high --ignore-not-found
```

> Под с `medium-priority`/`low-priority` в `default` создаётся без ошибок —
> ограничения касаются только `high-priority`.

## Как выдать приложению приоритет

Минимальный `Deployment` с приоритетом:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: my-app
  namespace: app
spec:
  replicas: 2
  selector:
    matchLabels:
      app: my-app
  template:
    metadata:
      labels:
        app: my-app
    spec:
      priorityClassName: medium-priority   # high | medium | low
      containers:
        - name: app
          image: nginx:1.29.0
```

Правила:

- `medium-priority` — продуктивные приложения, `low-priority` — CI/CD и
  второстепенные задачи; они доступны в любом namespace.
- `high-priority` — только системные компоненты. Нужны **оба** условия:
  1. namespace помечен `priority.homelab.io/allow-high-priority=true`;
  2. в namespace нет квоты `deny-high-priority` (если она там есть — удалите).
- `priorityClassName` не влияет на QoS и не заменяет `requests/limits`: под без
  requests/limits остаётся `BestEffort` и всё равно может быть вытеснен первым
  среди равных приоритетов.
- `globalDefault: false` у всех классов: поды без `priorityClassName` получают
  приоритет 0.

### Как выдать высокий приоритет системному namespace

```bash
# разрешаем high-priority в namespace registry (private registry)
kubectl label namespace registry priority.homelab.io/allow-high-priority=true
```

Затем в манифесте пода/деплоймента укажите `priorityClassName: high-priority`.
Метка — явное разрешение; без неё `ValidatingAdmissionPolicy` отклонит под.

## Ограничение `high-priority`

Два независимых слоя защиты:

| Слой | Что делает | Где действует | Когда обходить нельзя |
| --- | --- | --- | --- |
| `ResourceQuota` `deny-high-priority` | `hard.pods: "0"` для `PriorityClass=high-priority` | только namespace, где создана квота | нельзя создать под с `high-priority` в этом namespace |
| `ValidatingAdmissionPolicy` `restrict-high-priority` | отклоняет `priorityClassName=high-priority` | весь кластер (кроме namespace с меткой-разрешением) | нельзя создать под вне разрешённых namespace |

Квота — механизм, который рекомендует предупреждение Kubernetes (и он
применяется по namespace), policy — cluster-wide страховка от новых/забытых
namespace. Для полной защиты прикладных namespace используйте оба.

## Полезные параметры

| Класс | `value` | Назначение | Доступен в прикладных NS |
| --- | --- | --- | --- |
| `high-priority` | `2000000` | PV/CSI-контроллеры, private registry, системные сервисы | нет (нужна метка namespace) |
| `medium-priority` | `1005000` | продуктивные приложения | да |
| `low-priority` | `1000000` | CI/CD, второстепенные задачи | да |

| Поле | Значение | Комментарий |
| --- | --- | --- |
| `globalDefault` | `false` у всех | иначе поды без класса получили бы этот приоритет; глобальный default может быть только один |
| `ResourceQuota.spec.scopeSelector.matchExpressions[].scopeName` | `PriorityClass` | область квоты — поды указанного класса |
| `ResourceQuota.spec.hard.pods` | `"0"` | ноль подов в этой области = полный запрет класса |
| `ValidatingAdmissionPolicy.spec.failurePolicy` | `Fail` | при ошибке вычисления CEL запрос отклоняется (fail-closed) |
| `ValidatingAdmissionPolicyBinding.spec.validationActions` | `["Deny"]` | не только аудит, но и отказ |
| метка namespace | `priority.homelab.io/allow-high-priority: "true"` | единственный способ разрешить `high-priority` в namespace |

## Диагностика

| Симптом | Причина и решение |
| --- | --- |
| `Error from server (Forbidden): ... priorityClassName=high-priority ...` | namespace без метки-разрешения — `kubectl label namespace <ns> priority.homelab.io/allow-high-priority=true` (только если это действительно системный namespace) |
| `exceeded quota: deny-high-priority, requested: pods=1, used: pods=0, limited: pods=0` | в namespace создана `ResourceQuota deny-high-priority` — уберите квоту, если класс там нужен: `kubectl -n <ns> delete resourcequota deny-high-priority` |
| Под создан, но `spec.priority` равен `0` | не задан `priorityClassName` либо опечатка в имени класса — `kubectl get priorityclass` |
| `kubectl get validatingadmissionpolicy` пусто | policy не применена или Kubernetes < 1.30 — примените файл, проверьте `kubectl version` |
| Под с `medium-priority` вытесняется | вытесняет под с большим `value` (`high-priority`) при нехватке ресурсов — это ожидаемо; для защиты используйте `requests/limits` и `medium-priority` вместо `low-priority` |
| Удаление `PriorityClass` отклоняется | класс ещё используется? API обычно удаляет класс, а существующие поды сохраняют вычисленный приоритет; новые поды с этим `priorityClassName` создаваться не будут |

## Удаление

Порядок: снять ограничения, затем классы. `--ignore-not-found` — чтобы
повторный запуск не падал.

```bash
# 1) cluster-wide policy
kubectl delete -f k8s/priority-classes/validatingadmissionpolicy-high-priority.yaml --ignore-not-found

# 2) квоты (в default из файла + в остальных namespace по имени)
kubectl delete -f k8s/priority-classes/resourcequota-deny-high-priority.yaml --ignore-not-found
kubectl delete resourcequota deny-high-priority -n <ns> --ignore-not-found

# 3) классы (поды с этими priorityClassName после этого перестанут создаваться)
kubectl delete -f k8s/priority-classes/priorityclass.yaml --ignore-not-found
```

> Удаление `PriorityClass` не меняет уже запущенные поды (приоритет вычислен при
> создании), но новые поды с удалённым `priorityClassName` создать нельзя.
> Метки-разрешения на namespace (`priority.homelab.io/allow-high-priority`)
> можно снять: `kubectl label namespace <ns> priority.homelab.io/allow-high-priority-`.

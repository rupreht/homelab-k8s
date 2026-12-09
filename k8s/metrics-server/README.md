# Metrics Server — метрики для `kubectl top` и HPA

**Metrics Server** — компонент core metrics pipeline Kubernetes: собирает
CPU/память контейнеров с `/metrics/resource` kubelet и публикует их через
Metrics API (`metrics.k8s.io/v1beta1`) в kube-apiserver. На этих данных работают
`kubectl top` и Horizontal Pod Autoscaler (HPA). Это **не** система мониторинга:
для истории, дашбордов и алертов — Prometheus/kube-prometheus-stack
([`../../docs/plan.md`](../../docs/plan.md)), а metrics-server нужен только autoscaling-
пайплайну.

В лаборатории ставится Helm-чартом `metrics-server/metrics-server` **3.14.0**
(appVersion **0.9.0**, Kubernetes-зависимости v1.36.2 — совместим с кластером
v1.36.7), namespace `kube-system`, одна реплика.

## Файлы

| Файл | Назначение |
| --- | --- |
| `values.yaml` | Helm values: `--kubelet-insecure-tls`, 1 реплика, toleration control-plane, requests 100m/200Mi, APIService `v1beta1.metrics.k8s.io` |
| `README.md` | этот файл |

Отдельных манифестов нет: Deployment, Service, ServiceAccount, RBAC, APIService
и self-signed serving-сертификат создаёт чарт.

## Схема

```
 kubelet :10250/metrics/resource        (на каждой ноде)
        ▲
        │ scrape (TLS, CA не проверяется — --kubelet-insecure-tls)
        │
 metrics-server (Deployment, kube-system, system-cluster-critical)
        ▲
        │ APIService v1beta1.metrics.k8s.io (Service metrics-server:443)
        │
 kube-apiserver (aggregation layer) ──► kubectl top / HPA
```

`kubectl top` и HPA не ходят в metrics-server напрямую: они обращаются к
kube-apiserver, а тот через aggregation layer проксирует запрос в APIService.
Поэтому «сломанный» APIService виден как `Metrics API not available`, даже если
под metrics-server запущен.

## Предварительные требования

1. Кластер инициализирован (`kubeadm`, Фаза 2 в [`../../docs/plan.md`](../../docs/plan.md)),
   `kubectl` настроен на VIP `192.168.88.2:6443`.
2. **Aggregation layer** в kube-apiserver включён — это дефолт kubeadm,
   отдельной настройки не требует. Проверить можно по наличию других
   APIService: `kubectl get apiservices`.
3. **Kubelet-сертификаты самоподписанные** (kubeadm по умолчанию). Поэтому в
   `values.yaml` задан `--kubelet-insecure-tls`; без него сбор метрик падает с
   `x509: certificate signed by unknown authority`.
4. Helm >= 3.8 и права кластерного администратора (создание `APIService`,
   `ClusterRole`, `ClusterRoleBinding`).
5. Сеть: kube-apiserver должен доходить до пода metrics-server по pod IP.
   Cilium с `kubeProxyReplacement=true` это обеспечивает; `hostNetwork`
   включать не нужно (см. «Диагностика», если сеть нестандартная).

> **Закрытый контур (preseed/golden-образ).** В текущий offline-набор
> metrics-server **не входит**: в [`../../images/common/images.list`](../../images/common/images.list)
> нет образа `registry.k8s.io/metrics-server/metrics-server:v0.9.0`, а в
> [`../../images/cloud/scripts/05-assets.sh`](../../images/cloud/scripts/05-assets.sh) — чарта
> `metrics-server-3.14.0.tgz`. Перед установкой на таких нодах добавьте образ в
> containerd/`images.list` и чарт в `/opt/offline/charts`, затем ставьте из
> локального файла (как Cilium/TopoLVM).

## Установка

```bash
helm repo add metrics-server https://kubernetes-sigs.github.io/metrics-server/
helm repo update

cd k8s/metrics-server
helm upgrade --install metrics-server metrics-server/metrics-server --version 3.14.0 \
  --namespace kube-system \
  -f values.yaml
```

`helm upgrade --install` идемпотентен; версия чарта и образ пиннятся.
Дождаться готовности:

```bash
kubectl -n kube-system rollout status deploy/metrics-server --timeout=180s
```

## Проверка

```bash
# под Running, APIService доступен
kubectl -n kube-system get deploy,po -l app.kubernetes.io/name=metrics-server -o wide
kubectl get apiservice v1beta1.metrics.k8s.io

# метрики нод и подов (первый ответ — через 15–30 с после старта пода)
kubectl top nodes
kubectl top pods -A --sort-by=memory | head

# «сырой» ответ Metrics API
kubectl get --raw "/apis/metrics.k8s.io/v1beta1/nodes" | head -c 400; echo
```

Ожидаемо: под `metrics-server-*` — `Running` (`READY 1/1`); у APIService
`v1beta1.metrics.k8s.io` в колонке `AVAILABLE` — `True`; `kubectl top nodes`
показывает три ноды с `CPU(cores)`/`MEMORY(bytes)` (значения не `0` и не
`<unknown>`). Если сразу после установки `kubectl top` отвечает
`error: Metrics API not available` — подождите 15–30 с (metric-resolution 15s,
readinessProbe initialDelay 20s) и повторите.

## Как выдать приложению HPA

HPA работает только если у контейнера задан `resources.requests.cpu`.
Используем nginx из [`../gateway-api/httproute-example.yaml`](../gateway-api/httproute-example.yaml)
(там уже есть `requests.cpu: 50m`):

```bash
kubectl apply -f - <<'EOF'
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: nginx
  namespace: gateway-demo
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: nginx
  minReplicas: 1
  maxReplicas: 4
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 70
EOF

kubectl -n gateway-demo get hpa nginx
```

Ожидаемо: `TARGETS` вида `1%/70%` (не `<unknown>`), `MINPODS 1`,
`MAXPODS 4`. Если `<unknown>` — у пода нет `requests.cpu` либо метрики ещё не
собраны (подождите 30 с).

## Полезные параметры

| Параметр | В `values.yaml` | Зачем |
| --- | --- | --- |
| `args` | `--kubelet-insecure-tls` | Не проверять CA самоподписанных kubelet-сертификатов |
| `replicas` | `1` | Для HPA/`kubectl top` достаточно; HA — см. ниже |
| `priorityClassName` | `system-cluster-critical` | Защита от вытеснения (выше `high-priority`) |
| `resources.requests` | `100m` / `200Mi` | Upstream-рекомендация; `limits` не задаём намеренно |
| `tolerations` | control-plane `NoSchedule` | Работа при ручной установке / кластере > 3 нод |
| `hostNetwork.enabled` | `false` | Нестандартная CNI, если apiserver не видит pod IP |
| `apiService.insecureSkipTLSVerify` | `true` | kube-apiserver не проверяет serving-сертификат metrics-server |
| `tls.type` | `metrics-server` | Self-signed сертификат генерирует сам metrics-server |
| `metrics.enabled` / `serviceMonitor.enabled` | `false` | Включить после установки kube-prometheus-stack |

**HA-вариант.** `replicas: 3` (по числу нод) + флаг
`--enable-aggregator-routing=true` у kube-apiserver (в
`/etc/kubernetes/manifests/kube-apiserver.yaml`, затем
`systemctl restart kubelet` на control-plane) — иначе агрегатор направляет все
запросы в один endpoint. Для лаборатории не требуется.

**Ужесточение TLS.** Вместо `insecureSkipTLSVerify: true` можно включить
`tls.type: helm` + `apiService.insecureSkipTLSVerify: false` (Helm генерирует
self-signed cert и сам подставляет `caBundle`; не GitOps-friendly) или
`tls.type: cert-manager` (нужен cert-manager). Для закрытого контура проще
оставить дефолт.

## Диагностика

| Симптом | Причина / что делать |
| --- | --- |
| `kubectl top`: `Metrics API not available` | APIService не `Available`: `kubectl get apiservice v1beta1.metrics.k8s.io -o yaml`, `kubectl -n kube-system get endpoints metrics-server`, логи пода |
| В логах `unable to fully scrape metrics` + `x509` | Нет `--kubelet-insecure-tls` (или kubelet слушает не тот порт). Проверьте аргументы: `kubectl -n kube-system get deploy metrics-server -o yaml \| grep -A5 args` |
| APIService `AVAILABLE=False`, в деталях `no endpoints available` | Под не запущен/не готов: `kubectl -n kube-system describe pod -l app.kubernetes.io/name=metrics-server`; часто — taint control-plane без toleration |
| `kubectl top pods`: `<unknown>` / `no metrics known for pod` | Метрики собираются раз в 15 с и нужны два цикла; подождите 30–60 с |
| HPA `TARGETS <unknown>` | У контейнера нет `resources.requests.cpu` — HPA по CPU без requests не работает |
| apiserver не доходит до pod IP (нестандартная CNI) | Временно `hostNetwork.enabled: true` и `helm upgrade --install` заново |

Логи и события:

```bash
kubectl -n kube-system logs deploy/metrics-server --tail=50
kubectl -n kube-system get events --sort-by=.lastTimestamp | tail
```

## Удаление

```bash
helm uninstall metrics-server --namespace kube-system

# APIService удаляет чарт; страховка, если релиз остался неконсистентным
kubectl delete apiservice v1beta1.metrics.k8s.io --ignore-not-found
```

После удаления `kubectl top` и HPA по CPU/памяти перестанут получать метрики
(`Metrics API not available`); сами HPA-объекты можно оставить — они
восстановятся после повторной установки.


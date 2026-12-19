# Monitoring — централизованные метрики, логи и трейсы (OpenTelemetry + Grafana-стек)

Единый контур наблюдаемости лаборатории в namespace `monitoring`:
**kube-prometheus-stack** (Prometheus, Alertmanager, Grafana, node-exporter,
kube-state-metrics, prometheus-operator) + **OpenTelemetry Operator/Collector**
(агент логов и шлюз приёма OTLP) + **Loki** (логи) + **Tempo** (трейсы).
Grafana доступна из LAN по `https://grafana.homelab.lan` на LB-IP
`192.168.88.212`; в WAN не публикуется. Change:
`openspec/changes/centralized-observability/`.

## Файлы

| Файл | Назначение |
|---|---|
| `namespace.yaml` | Namespace `monitoring` с меткой `priority.homelab.io/allow-high-priority=true` |
| `kube-prometheus-stack-values.yaml` | Values чарта `prometheus-community/kube-prometheus-stack` **96.8.1** (Prometheus 15Gi/15d/12GiB, Alertmanager 1Gi, Grafana 1Gi + datasources Loki/Tempo, Secret `grafana-admin`) |
| `loki-values.yaml` | Values чарта `grafana/loki` **7.7.0** (single-binary, filesystem, PVC 10Gi, retention 168h, лимиты, OTLP-маппинг labels) |
| `tempo-values.yaml` | Values чарта `grafana/tempo` **1.24.4** (single-binary, local, PVC 10Gi, retention 168h) |
| `opentelemetry-operator-values.yaml` | Values чарта `open-telemetry/opentelemetry-operator` **0.132.0** (contrib-образ коллектора, autoGenerateCert, RBAC коллекторов) |
| `otel-collectors.yaml` | CR `OpenTelemetryCollector` `otel-agent` (DaemonSet, filelog) и `otel-gateway` (Deployment, OTLP 4317/4318 → Prometheus/Loki/Tempo), Service `otel-gateway`/`otel-agent`, ServiceMonitor'ы |
| `grafana-gateway.yaml` | Cilium Gateway `grafana-gateway` (LB-IP `.212`, TLS `grafana-tls`), HTTPRoute `grafana` и редирект 80→443 |
| `alert-delivery/` | Доставка алертов Alertmanager в Telegram через Cloudflare Worker-релей `tg-relay` (`https://tg-relay.rupreht.ru`): Worker, тест, README — [`alert-delivery/README.md`](alert-delivery/README.md) |
| `tls/issue-cert.sh` | Выпуск сертификата `grafana.homelab.lan` от `homelab-ca` (ключи вне git, `~/.homelab-ca/`) |
| `README.md` | этот файл |

Связанные файлы: `mikrotik/dns-static-grafana.rsc` (A-запись
`grafana.homelab.lan → 192.168.88.212`), `k8s/metrics-server/values.yaml`
(`metrics.enabled`/`serviceMonitor.enabled`), `images/common/images.list`
(образы с дайджестами), `images/onprem/build.sh` и
`images/cloud/scripts/05-assets.sh` (чарты для офлайн-набора),
`docs/versions.md` (пины).

## Схема

```
 приложения (OTLP 4317/4318) ─┐
                               ▼
 /var/log/pods ── otel-agent (DaemonSet, filelog+k8s_attributes+transform)
                               │ OTLP
                               ▼
                   otel-gateway.monitoring.svc:4317/4318
                    ├── metrics → Prometheus :9090 /api/v1/write (remote_write)
                    ├── logs    → Loki :3100 /otlp/v1/logs
                    └── traces  → Tempo :4317
 Prometheus ← ServiceMonitor'ы (node-exporter, kube-state-metrics, metrics-server,
              operator, OTel Collector, kubelet/apiserver/etcd/...)
 Grafana (LAN https://grafana.homelab.lan → Cilium Gateway .212) → datasources
              Prometheus / Loki / Tempo (declarative)
```

Хранилище (TopoLVM, StorageClass `topolvm-thin-retain`, локальные LV без
репликации): Prometheus 15Gi и Alertmanager 1Gi — `nuc1`; Loki 10Gi и Grafana
1Gi — `nuc2`; Tempo 10Gi — `nuc3`.

## Предварительные требования

1. Кластер v1.36.x, Cilium 1.20.5 с Gateway API и LB IPAM (пул
   `192.168.88.200–240`), TopoLVM с StorageClass `topolvm-thin-retain`,
   `homelab-ca` доверен нодам — см. `docs/plan.md`.
2. Свободное место в thin-pool: ≥26Gi `nuc1`, ≥21Gi `nuc2`, ≥20Gi `nuc3`
   (с учётом `spare-gb: 10GiB`) и ≥1.5Gi свободной RAM на `nuc3`.
   Дублирующий стек `lens-metrics` удалён (освобождает 20Gi на `nuc2`).
3. Для установки из интернета — `helm repo add` (см. «Установка»); в закрытом
   контуре — чарты `/opt/offline/charts/<чарт>-<версия>.tgz` и образы из
   `images/common/images.list` (или приватный registry `192.168.88.210:5000`).
4. Созданы Secret'ы `grafana-admin` и `grafana-tls` (создаются вручную, в git
   только команды/placeholder).
5. `metrics-server` чарт 3.14.0 (обновляется по values из
   `k8s/metrics-server/values.yaml`).
6. Для доставки алертов в Telegram — Telegram-бот, добавленный в чат дежурного,
   и аккаунт Cloudflare с зоной `rupreht.ru` (Worker `tg-relay`); порядок —
   [`alert-delivery/README.md`](alert-delivery/README.md).

## Установка

Порядок важен: namespace → секреты → kube-prometheus-stack → Loki → Tempo →
оператор OTel → коллекторы → Gateway → metrics-server → DNS.

```bash
# 1) Namespace
kubectl apply -f k8s/monitoring/namespace.yaml

# 2) Секреты (значения — вне git; пароль генерируется на месте)
kubectl -n monitoring create secret generic grafana-admin \
  --from-literal=admin-user=admin \
  --from-literal=admin-password="$(openssl rand -base64 24)"
# Сертификат grafana.homelab.lan от homelab-ca: ключи вне git (~/.homelab-ca/grafana)
k8s/monitoring/tls/issue-cert.sh
kubectl -n monitoring create secret tls grafana-tls \
  --cert="$HOME/.homelab-ca/grafana/tls.crt" \
  --key="$HOME/.homelab-ca/grafana/tls.key"

# 2.5) Доставка алертов в Telegram: Worker tg-relay и Secret alertmanager-telegram
#      (обязательно ДО helm upgrade kube-prometheus-stack: values ссылаются на Secret).
#      Полный порядок — k8s/monitoring/alert-delivery/README.md

# 3) Репозитории Helm (на машине с интернетом; в закрытом контуре — пропустить и
#    использовать /opt/offline/charts/<чарт>-<V>.tgz из шага 4)
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts
helm repo add grafana https://grafana.github.io/helm-charts
helm repo update

# 4) kube-prometheus-stack (в закрытом контуре: /opt/offline/charts/kube-prometheus-stack-96.8.1.tgz)
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack \
  --version 96.8.1 --namespace monitoring \
  -f k8s/monitoring/kube-prometheus-stack-values.yaml

# 5) Loki (в закрытом контуре: /opt/offline/charts/loki-7.7.0.tgz)
helm upgrade --install loki grafana/loki --version 7.7.0 \
  --namespace monitoring -f k8s/monitoring/loki-values.yaml

# 6) Tempo (в закрытом контуре: /opt/offline/charts/tempo-1.24.4.tgz)
helm upgrade --install tempo grafana/tempo --version 1.24.4 \
  --namespace monitoring -f k8s/monitoring/tempo-values.yaml

# 7) OpenTelemetry Operator (в закрытом контуре: /opt/offline/charts/opentelemetry-operator-0.132.0.tgz)
helm upgrade --install opentelemetry-operator open-telemetry/opentelemetry-operator \
  --version 0.132.0 --namespace monitoring \
  -f k8s/monitoring/opentelemetry-operator-values.yaml

# 8) Коллекторы, Service и ServiceMonitor'ы
kubectl apply -f k8s/monitoring/otel-collectors.yaml

# 9) LAN-вход Grafana и DNS (A-запись grafana.homelab.lan → 192.168.88.212)
kubectl apply -f k8s/monitoring/grafana-gateway.yaml
# файл mikrotik/dns-static-grafana.rsc скопировать на роутер (Winbox/файлы) и:
#   /import file=dns-static-grafana.rsc

# 10) metrics-server: ServiceMonitor в Prometheus (образ и чарт не меняются)
helm upgrade --install metrics-server metrics-server/metrics-server \
  --version 3.14.0 -n kube-system -f k8s/metrics-server/values.yaml
```

Замечания:

- В закрытом контуре `--version` оставляйте: он документирует пин, даже если
  чарт ставится из локального tgz (`helm upgrade --install ... /opt/offline/charts/<чарт>-<V>.tgz --version <V>`).
- Оператор OTel создаёт для коллекторов `ServiceAccount`, `ClusterRole` и
  `ClusterRoleBinding` сам (`manager.createRbacPermissions: true` в values —
  нужно `k8s_attributes`-процессору). После смены этого флага перезапустите
  оператор: `kubectl -n monitoring rollout restart deploy/opentelemetry-operator`.
- В `otel-collectors.yaml` образ коллектора — `opentelemetry-collector-contrib`
  0.165.0 (в k8s-дистрибутиве нет `prometheus_remote_write` экспортёра).

## Проверка

```bash
# Поды и PVC
kubectl -n monitoring get pods
kubectl -n monitoring get pvc
kubectl -n monitoring get opentelemetrycollector
kubectl -n monitoring get svc otel-gateway
```

Ожидаемо (`18.12.2026`): все поды `Running`: `prometheus-...-0` (2/2,
`nuc1`), `alertmanager-...-0` (2/2, `nuc1`), `grafana-0` (3/3, `nuc2`),
`loki-0` (2/2, `nuc2`), `tempo-0` (1/1, `nuc3`), `opentelemetry-operator-...`,
`otel-gateway-collector-...`, `otel-agent-collector-...` на каждой из трёх нод,
`monitoring-kube-prometheus-operator-...`, `monitoring-kube-state-metrics-...`,
`monitoring-prometheus-node-exporter-...` ×3. PVC `Bound` на
`topolvm-thin-retain`: 15Gi + 1Gi + 1Gi + 10Gi + 10Gi. Оба
`OpenTelemetryCollector` — `3/3` и `1/1`; `otel-gateway` — `ClusterIP` с
портами `4317/TCP,4318/TCP,8888/TCP`.

```bash
# Prometheus
kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-prometheus 9090:9090 &
curl -s localhost:9090/-/ready                 # Prometheus Server is Ready.
curl -s 'localhost:9090/api/v1/query?query=up' \
  | jq -r '.data.result[].metric.job' | sort -u
```

Ожидаемо: `Prometheus Server is Ready.`; в списке job'ов есть `node-exporter`,
`kube-state-metrics`, `metrics-server`, `otel-agent`, `otel-gateway`,
`apiserver`, `coredns`, `kubelet`, `kube-etcd`, `kube-scheduler`,
`kube-controller-manager`, `grafana`, `monitoring-kube-prometheus-*`.

```bash
# Loki
kubectl -n monitoring port-forward svc/loki 3100:3100 &
curl -s localhost:3100/ready                    # ready
curl -sG 'http://localhost:3100/loki/api/v1/query_range' \
  --data-urlencode 'query={namespace="monitoring",container="prometheus"}' \
  --data-urlencode 'limit=5' | jq -r '.status, (.data.result|length)'
```

Ожидаемо (`18.12.2026`): `ready`, `success`, `5`; в `stream` метки
`namespace=monitoring`, `pod=prometheus-...`, `container=prometheus`,
`node=nuc1` и уровня `detected_level=info`.

```bash
# Tempo
kubectl -n monitoring port-forward svc/tempo 3200:3200 &
curl -s localhost:3200/ready                    # ready
# после отправки тестового трейса (ниже, trace_id 0123...cdef):
curl -s -o /dev/null -w '%{http_code}\n' localhost:3200/api/traces/0123456789abcdef0123456789abcdef  # 200
```

```bash
# Grafana из LAN
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
curl -sk -o /dev/null -w '%{http_code}\n' \
  --resolve grafana.homelab.lan:443:192.168.88.212 https://grafana.homelab.lan/login   # 200
echo | openssl s_client -connect 192.168.88.212:443 -servername grafana.homelab.lan 2>/dev/null \
  | openssl x509 -noout -subject -issuer     # CN=grafana.homelab.lan, issuer CN=homelab-ca
curl -sk -u admin:<пароль> --resolve grafana.homelab.lan:443:192.168.88.212 \
  https://grafana.homelab.lan/api/datasources | jq -r '.[].type'
for u in prometheus loki tempo; do
  curl -sk -u admin:<пароль> --resolve grafana.homelab.lan:443:192.168.88.212 \
    https://grafana.homelab.lan/api/datasources/uid/$u/health; echo
done
```

Ожидаемо (`18.12.2026`): `200` на `/login`, сертификат от `CN=homelab-ca` с
`CN=grafana.homelab.lan`; datasources типов `prometheus`, `loki`, `tempo` (и
`alertmanager`), health каждого: `{"status":"OK", ...}`. `getent hosts
grafana.homelab.lan` на ноде → `192.168.88.212` (после импорта
`mikrotik/dns-static-grafana.rsc`).

```bash
# Правила алертов и Alertmanager
kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-prometheus 9090:9090 &
curl -s localhost:9090/api/v1/rules | jq -r '.status, .data.groups[].name'
```

Ожидаемо: `success`, группы `alertmanager.rules`, `etcd`,
`kube-prometheus-*`, `kubernetes-*`, `node-exporter`, `node.rules` и др.

Тестовый алерт (гарантированно `firing`, удалить после проверки):

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: observability-smoke-test
  namespace: monitoring
  labels:
    release: monitoring
spec:
  groups:
    - name: observability-smoke-test
      rules:
        - alert: ObservabilitySmokeTestAlert
          expr: vector(1)
          for: 0m
          labels:
            severity: warning
            namespace: monitoring
          annotations:
            summary: "Smoke test alert for centralized-observability"
```

```bash
kubectl apply -f test-rule.yaml
kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-alertmanager 9093:9093 &
# через ~30–45 с (интервал оценки группы):
curl -s localhost:9093/api/v2/alerts | jq -r '.[]|select(.labels.alertname=="ObservabilitySmokeTestAlert")|.labels.alertname+" ns="+.labels.namespace'
# ObservabilitySmokeTestAlert ns=monitoring
kubectl delete -f test-rule.yaml
# из Prometheus алерт исчезает сразу после перезагрузки правил, из Alertmanager —
# после resolve_timeout (5m)
```

Проверено `18.12.2026`: правило загружается, алерт `firing` в Prometheus,
`state=active` в Alertmanager; после удаления правила Prometheus: 0 алертов,
Alertmanager: 0 после resolve.

Закрытость из WAN:

```bash
# на MikroTik: /ip/firewall/nat/print — правила dst-nat на 192.168.88.212 нет
curl -m 5 -k https://192.168.88.212/     # с внешнего адреса — timeout
```

Ожидаемо: dst-nat на `.212` отсутствует, снаружи `.212` недоступен; публичный
Gateway `.220` не менялся.

## Как приложению отправлять телеметрию (OTLP)

Внутрикластерный контракт приёма (ClusterIP, наружу не публикуется):

| Сигнал | Эндпоинт |
|---|---|
| OTLP gRPC (метрики/логи/трейсы) | `otel-gateway.monitoring.svc.cluster.local:4317` |
| OTLP HTTP | `http://otel-gateway.monitoring.svc.cluster.local:4318` (`/v1/metrics`, `/v1/logs`, `/v1/traces`) |
| Метрики самого Collector'а | `:8888/metrics` (scrape Prometheus) |

Переменные окружения для приложения (OpenTelemetry SDK):

```yaml
env:
  - name: OTEL_EXPORTER_OTLP_ENDPOINT
    value: http://otel-gateway.monitoring.svc.cluster.local:4318   # HTTP
  # или gRPC: http://otel-gateway.monitoring.svc.cluster.local:4317
  - name: OTEL_EXPORTER_OTLP_PROTOCOL
    value: http/protobuf
  - name: OTEL_SERVICE_NAME
    value: my-app
```

Логи подов собираются **без изменений приложения**: `otel-agent` читает
`/var/log/pods` на каждой ноде и шлёт в Loki с метками
`namespace/pod/container/node`.

Минимальные smoke-проверки (порт-форвард `svc/otel-gateway 4318:4318`):

```bash
# Метрика: otel_smoke_metric → Prometheus через remote_write
curl -sS -X POST http://localhost:4318/v1/metrics -H 'Content-Type: application/json' \
  -d '{"resourceMetrics":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"otel-smoke"}}]},"scopeMetrics":[{"metrics":[{"name":"otel_smoke_metric","gauge":{"dataPoints":[{"timeUnixNano":"'$(date +%s)000000000'","asDouble":1.5}]}}]}]}]}'
curl -s 'localhost:9090/api/v1/query?query=otel_smoke_metric'   # status success, непустой result (≤60 с)

# Трейс: фиксированный trace_id → Tempo
curl -sS -X POST http://localhost:4318/v1/traces -H 'Content-Type: application/json' \
  -d '{"resourceSpans":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"otel-smoke"}}]},"scopeSpans":[{"spans":[{"traceId":"0123456789abcdef0123456789abcdef","spanId":"0123456789abcdef","name":"smoke-span","kind":1,"startTimeUnixNano":"'$(date +%s)000000000'","endTimeUnixNano":"'$(date +%s)000000000'"}]}]}]}'
curl -s -o /dev/null -w '%{http_code}\n' localhost:3200/api/traces/0123456789abcdef0123456789abcdef   # 200

# Лог без изменений приложения: временный под, строка в stdout
kubectl run otel-log-smoke --image=docker.io/library/registry:2.8.3 --restart=Never \
  --command -- sh -c 'echo otel-log-smoke; sleep 120'
curl -sG 'http://localhost:3100/loki/api/v1/query_range' \
  --data-urlencode 'query={namespace="default"}' --data-urlencode 'limit=5'   # строка otel-log-smoke ≤60 с
kubectl delete pod otel-log-smoke
```

Проверено `18.12.2026`: `otel_smoke_metric` появилась в Prometheus с метками
`job=otel-smoke`; трейс вернул `200` и спан `smoke-span`; лог `otel-log-smoke`
найден в Loki с метками namespace/pod/container/node.

## Доставка в закрытом контуре

Чарты (`--version` обязателен): `kube-prometheus-stack-96.8.1.tgz`,
`opentelemetry-operator-0.132.0.tgz`, `loki-7.7.0.tgz`, `tempo-1.24.4.tgz`
(в `images/onprem/build.sh` и `images/cloud/scripts/05-assets.sh`; на ноде —
`/opt/offline/charts/`).

Образы (дайджесты в `images/common/images.list`):

```bash
# залить те же образы в приватный registry текущего кластера (insecure HTTP)
crane copy --insecure quay.io/prometheus/prometheus:v3.17.0-distroless \
  192.168.88.210:5000/prometheus/prometheus:v3.17.0-distroless
# …и остальные 14 образов из блока «Централизованная наблюдаемость» images.list
```

Проверено `18.12.2026`: все 15 образов скопированы в
`192.168.88.210:5000` с теми же дайджестами, что и в `images.list`.

Доставка алертов в Telegram (Cloudflare Worker `tg-relay`) новых образов и
чартов не добавляет: Worker разворачивается в Cloudflare из исходников
репозитория (вне контура кластера) — см. [`alert-delivery/README.md`](alert-delivery/README.md).

## Полезные параметры

| Параметр | Где | Значение |
|---|---|---|
| Retention метрик | `kube-prometheus-stack-values.yaml` (`prometheus.prometheusSpec`) | `15d`, жёсткий предел `12GiB` на PVC 15Gi, `scrapeInterval: 30s`, `enableRemoteWriteReceiver: true` |
| Retention логов | `loki-values.yaml` (`loki.limits_config` / `compactor`) | `168h`, compactor `retention_enabled: true`, `delete_request_store: filesystem` |
| Лимиты Loki | `loki-values.yaml` | `ingestion_rate_mb: 10`, `ingestion_burst_size_mb: 20`, `max_streams_per_user: 5000` |
| OTLP-маппинг логов | `loki-values.yaml` (`otlp_config.resource_attributes`) | index labels `namespace`, `pod`, `container`, `node`; остальное — structured metadata |
| Retention трейсов | `tempo-values.yaml` (`tempo.retention`) | `168h` (`compactor.compaction.block_retention`) |
| `memBallastSizeMbs` | `tempo-values.yaml` | `0` (дефолтный 1024Mi не влезает в limit 512Mi на `nuc3`) |
| Prometheus/Alertmanager | `kube-prometheus-stack-values.yaml` | PVC 15Gi/1Gi, `nodeSelector` `nuc1`, requests 500m/1Gi и 50m/128Mi |
| Grafana | `kube-prometheus-stack-values.yaml` | PVC 1Gi `nuc2`, Secret `grafana-admin`, datasources Loki/Tempo |
| OTel Collector | `otel-collectors.yaml` | contrib 0.165.0 (digest), агент DaemonSet `otel-agent`, шлюз Deployment `otel-gateway` |
| LB-IP / DNS | `grafana-gateway.yaml`, `mikrotik/dns-static-grafana.rsc` | `192.168.88.212`, `grafana.homelab.lan` (`homelab-ca`, `grafana-tls`), только LAN |
| PVC | все бэкенды | `topolvm-thin-retain`; при переполнении — `allowVolumeExpansion: true` (расширить PVC) или сократить retention |
| Секреты | вручную | `monitoring/grafana-admin` (admin-user/admin-password), `monitoring/grafana-tls`; в git только команды/placeholder |
| Мониторинг kube-proxy | `kube-prometheus-stack-values.yaml` (`kubeProxy.enabled`) | `false`: в кластере Cilium с `kubeProxyReplacement=true`, kube-proxy нет — правила `KubeProxyDown`/`KubeProxyInstanceUnreachable`, ServiceMonitor и дашборд kube-proxy отключены |

## Диагностика

| Симптом | Причина и решение |
|---|---|
| `kubectl -n monitoring get pods` — `ContainerCreating` надолго | медленная загрузка образа с docker.io; прогресс — `kubectl -n monitoring describe pod <pod>` (события `Pulling/Pulled`); в закрытом контуре образы должны быть в containerd/приватном registry |
| `otel-agent` в `CrashLoopBackOff`, в логах `storage extension 'file_storage' not found` | расширение не перечислено в `service.extensions` (в `otel-collectors.yaml` должно быть `extensions: [file_storage]`) |
| `otel-agent` в логах `pods is forbidden ... cannot list pods` | у оператора нет прав создавать RBAC коллекторов: `manager.createRbacPermissions: true`, затем `kubectl -n monitoring rollout restart deploy/opentelemetry-operator` (после рестарта появляется `ClusterRole otel-agent-monitoring-cluster-role`) |
| `otel-agent` в логах `mkdir /var/lib/otel-agent/storage: permission denied` | том offset'ов не должен быть hostPath (контейнер не root) — используется `emptyDir`; при рестарте агент начинает с конца файлов (`start_at: end`) |
| `otel-gateway` не принимает конфиг CR: `cannot unmarshal string into ... Config` | в operator 0.132.0 (v1beta1) `spec.config` — объект, а не строка YAML; так и записано в `otel-collectors.yaml` |
| Loki `/ready` отдаёт `503` сразу после старта | нормально: readiness-проба до готовности ingester; поднимается за 1–2 минуты |
| Grafana `/login` → 404/503 | Gateway ещё не запрограммирован (`kubectl -n monitoring get gateway grafana-gateway` — `PROGRAMMED True`) или не создан Secret `grafana-tls`; смотрите `kubectl -n monitoring describe gateway grafana-gateway` |
| `getent hosts grafana.homelab.lan` пусто | не импортирован `mikrotik/dns-static-grafana.rsc` на роутере (запись только в LAN DNS) |
| `helm upgrade` падает `another operation is in progress` | прерванный `helm ... --wait` (например, долгая загрузка образа): `helm -n monitoring uninstall <release>` (PVC `Retain` сохранится) и установить заново |
| Grafana datasource `alertmanager`: `Plugin unavailable` | плагин alertmanager не входит в образ Grafana 13; на сценарии Prometheus/Loki/Tempo не влияет (Prometheus сам шлёт алерты в Alertmanager) |
| В Alertmanager/Telegram срабатывает `KubeProxyDown` | в кластере нет kube-proxy (Cilium `kubeProxyReplacement=true`): проверить `kubeProxy.enabled: false` в values и отсутствие PrometheusRule `monitoring-kube-prometheus-kubernetes-system-kube-proxy` |
| Алерты не приходят в Telegram | см. [`alert-delivery/README.md`](alert-delivery/README.md), «Диагностика»: Secret `alertmanager-telegram`, совпадение `RELAY_SECRET` и `relay-token`, Worker/домен `tg-relay.rupreht.ru` |
| Alertmanager не поднимается (`CreateContainerConfigError` / `error loading config`) после helm upgrade | не создан Secret `alertmanager-telegram` (values ссылаются на него через `alertmanagerSpec.secrets`) — создать по [`alert-delivery/README.md`](alert-delivery/README.md) |
| Тонкий пул заполняется / `no space left on device` | `sudo lvs -o lv_name,lv_size,data_percent,metadata_percent nuc-vg` на ноде; расширить PVC (StorageClass `allowVolumeExpansion: true`) или уменьшить retention; запасной вариант — `sudo lvextend -l +100%FREE nuc-vg/topolvm_thinpool` |
| `nuc3` под memory pressure / OOM | на `nuc3` только Tempo (limit 512Mi) и DaemonSet'ы; при давлении — снизить limit Tempo или перенести его на `nuc1`/`nuc2` (поменять `nodeSelector` в `tempo-values.yaml`), уменьшить retention |

## Удаление

### Откат

**Полный откат стека на живом кластере не проверялся** (риск потери истории
новой инсталляции); порядок ниже — из `design.md`, «Migration Plan», откат.
PVC/PV/LV данных мониторинга имеют `reclaimPolicy: Retain` и остаются до
ручной очистки; CRD prometheus-operator/OTel остаются, пока не удалены вручную
(удаление CRD удаляет все CR и правила — только осознанно).

```bash
# 1) Убрать тестовые правила/поды и вернуть metrics-server без ServiceMonitor
kubectl delete prometheusrule observability-smoke-test -n monitoring --ignore-not-found
kubectl delete pod otel-log-smoke --ignore-not-found
# вернуть k8s/metrics-server/values.yaml с metrics.enabled/serviceMonitor.enabled=false
# и выполнить helm upgrade --install metrics-server ... (см. k8s/metrics-server/README.md)

# 2) Удалить коллекторы и релизы (в обратном порядке)
kubectl delete -f k8s/monitoring/otel-collectors.yaml --ignore-not-found
helm -n monitoring uninstall opentelemetry-operator tempo loki monitoring

# 3) Удалить LAN-вход и DNS; Secret'ы удалить вручную
kubectl delete -f k8s/monitoring/grafana-gateway.yaml --ignore-not-found
kubectl -n monitoring delete secret grafana-admin grafana-tls --ignore-not-found
# на MikroTik: /ip/dns/static/remove [find where name="grafana.homelab.lan"]

# 4) PVC/PV/LV (с потерей истории) — вручную
kubectl -n monitoring get pvc
kubectl -n monitoring delete pvc --all
kubectl get pv | rg monitoring        # затем kubectl delete pv <имя> и sudo lvremove на ноде
kubectl delete namespace monitoring --ignore-not-found
```

`lens-metrics` откатом не восстанавливается (при необходимости пересоздаётся
resource stack'ом Lens); WAN и остальные сервисы не затрагиваются.

> Примечание по фактической проверке `18.12.2026`: полный откат не
> выполнялся (причина выше); тестовые объекты (PrometheusRule/под) удалены,
> проверено их исчезновение.

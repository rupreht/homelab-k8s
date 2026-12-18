# Tasks

Трассировка к сценариям спеки: `[US1]` метрики, `[US2]` логи, `[US3]` трейсы,
`[US4]` Grafana и LAN-доступ, `[US5]` алерты/Alertmanager, `[US6]` секреты,
`[US7]` пины и закрытый контур.

## 1. Подготовка (пины, ёмкость, закрытый контур)

- [x] 1.1 Проверить и зафиксировать пины чартов на машине с интернетом:
      выполнить `helm repo add`/`helm repo update` и `helm search repo
      prometheus-community/kube-prometheus-stack --versions`,
      `open-telemetry/opentelemetry-operator --versions`, `grafana/loki
      --versions`, `grafana/tempo --versions` (см. design.md, «Пины и
      поставка»), выбрать последние стабильные версии, записать их с источником
      в `docs/versions.md`.
      Проверка: `rg -n "kube-prometheus-stack|opentelemetry-operator|loki|tempo"
      docs/versions.md` показывает четыре строки с версиями и источником; ни в
      одной нет `latest`. [US7]
- [x] 1.2 Удалить дублирующий стек Lens (согласовано с оператором):
      `kubectl delete namespace lens-metrics` и отключить resource stack в
      приложении Lens, чтобы namespace не пересоздавался; убедиться, что PVC
      `data-prometheus-0` (20Gi, `topolvm-thin`, `nuc2`) и его PV/LV удалены.
      Проверка: `kubectl get ns lens-metrics` → `NotFound`; на `nuc2`
      `sudo lvs -o lv_name,lv_size nuc-vg` не содержит LV на 20Gi; через 10 мин
      namespace не появился снова. [US7]
- [x] 1.3 Проверить ёмкость thin-pool и RAM под раскладку v2 (Prometheus 15Gi +
      Alertmanager 1Gi — `nuc1`; Loki 10Gi + Grafana 1Gi — `nuc2`; Tempo 10Gi —
      `nuc3`): на каждой ноде `sudo lvs -o lv_name,lv_size,data_percent,metadata_percent
      nuc-vg`, `kubectl get pv`, `kubectl describe node nuc3` (Allocated memory)
      и `kubectl top nodes`.
      Проверка: свободно thin-pool ≥ 26Gi на `nuc1`, ≥ 21Gi на `nuc2`, ≥ 20Gi
      на `nuc3` (с учётом `spare-gb: 10GiB`), на `nuc3` свободной RAM ≥ 1.5Gi;
      иначе `sudo lvextend -l +100%FREE nuc-vg/topolvm_thinpool` или уменьшить
      PVC/retention до установки (зафиксировать в design.md). [US7]
- [x] 1.4 Скачать tgz выбранных чартов в кэш офлайн-сборки и добавить их в
      `images/onprem/build.sh` (переменные `CHART_*`, список загрузки в
      `assets/offline/charts`) и `images/cloud/scripts/05-assets.sh` (`CHARTS`).
      Проверка: `rg -n "kube-prometheus-stack|opentelemetry-operator|loki|tempo"
      images/onprem/build.sh images/cloud/scripts/05-assets.sh` находит все
      четыре tgz-имени с версиями; `helm template` для каждого чарта с
      values из `k8s/monitoring/` проходит без ошибок. [US7]
- [x] 1.5 Собрать список образов из `helm template` закреплённых чартов
      (`crane digest <image>`), добавить их с `@sha256:` в
      `images/common/images.list`; для текущего кластера залить те же образы в
      приватный registry `192.168.88.210:5000` (команда `crane copy` в README).
      Проверка: `rg -n ":(latest)\\b" k8s/monitoring images/common/images.list`
      — пусто; `rg -c "@sha256:" images/common/images.list` вырос на число
      добавленных образов. [US7]

## 2. Основа: namespace, kube-prometheus-stack, Loki, Tempo, OTel, сеть

- [x] 2.1 Создать `k8s/monitoring/namespace.yaml` (Namespace `monitoring`,
      метка `priority.homelab.io/allow-high-priority=true`) и
      `k8s/monitoring/kube-prometheus-stack-values.yaml`: `fullnameOverride`/имена
      сервисов, Prometheus PVC 15Gi `topolvm-thin-retain` + `nodeSelector` `nuc1`
      + retention `15d` + `retentionSize: 12GiB` + `scrapeInterval: 30s` +
      `enableRemoteWriteReceiver: true`, Alertmanager PVC 1Gi
      `nuc1`, Grafana persistence 1Gi `nuc2` + `admin.existingSecret:
      grafana-admin` + `additionalDataSources` Loki/Tempo, `nodeSelector`/resources
      из design.md (Prometheus request 1Gi), отключены `prometheus-adapter`, `ingress-nginx`,
      `prometheus-node-exporter` остаётся; шапка с чартом/версией/командой.
      Проверка: `helm template monitoring <chart> --version <V> -n monitoring
      -f k8s/monitoring/kube-prometheus-stack-values.yaml >/dev/null` без ошибок;
      `kubectl apply --dry-run=client -f k8s/monitoring/namespace.yaml`. [US1]
- [x] 2.2 Создать Secret'ы вручную по инструкции будущего README:
      `kubectl -n monitoring create secret generic grafana-admin
      --from-literal=admin-user=admin
      --from-literal=admin-password="$(openssl rand -base64 24)"`; выпустить
      сертификат `grafana.homelab.lan` от `homelab-ca` (скрипт по образцу
      `k8s/keycloak/tls/issue-cert.sh`, ключ вне git) и создать
      `kubectl -n monitoring create secret tls grafana-tls --cert=... --key=...`.
      Проверка: `kubectl -n monitoring get secret grafana-admin grafana-tls` —
      оба существуют; `git grep -n "admin-password=" -- k8s/` не содержит
      реального пароля (только `$(openssl ...)`/placeholder). [US6]
- [x] 2.3 Установить kube-prometheus-stack (`helm upgrade --install monitoring
      prometheus-community/kube-prometheus-stack --version <V> -n monitoring
      -f k8s/monitoring/kube-prometheus-stack-values.yaml`), дождаться
      готовности.
      Проверка: `kubectl -n monitoring get pods` — Prometheus/Alertmanager/
      Grafana/operator/kube-state-metrics/node-exporter `Running`;
      `kubectl -n monitoring get pvc` — три PVC `Bound` на `topolvm-thin-retain`;
      `kubectl -n monitoring port-forward svc/prometheus-operated 9090:9090` и
      `curl -s localhost:9090/-/ready` → `Prometheus Server is Ready.` [US1]
- [x] 2.4 Создать `k8s/monitoring/loki-values.yaml` (single-binary, filesystem,
      PVC 10Gi `topolvm-thin-retain`, `nodeSelector` `nuc2`, retention 168h,
      compactor `retention_enabled: true` + `delete_request_store: filesystem`,
      лимиты `ingestion_rate_mb: 10`, `ingestion_burst_size_mb: 20`,
      `max_streams_per_user: 5000`, отключены gateway/canary/кэши,
      auth_enabled false) и установить релиз
      `loki` чартом `grafana/loki --version <V> -n monitoring`.
      Проверка: `kubectl -n monitoring get pods -l app.kubernetes.io/name=loki` —
      `Running`; `kubectl -n monitoring port-forward svc/loki 3100:3100` и
      `curl -s localhost:3100/ready` → `ready`; PVC `Bound`. [US2]
- [x] 2.5 Создать values/манифесты Tempo (`k8s/monitoring/tempo-values.yaml`
      или raw-манифесты, если чарт не поддерживает single-binary — проверить
      `helm show values`): local storage, PVC 10Gi `topolvm-thin-retain`,
      `nodeSelector` `nuc3`, retention 168h, memcached/gateway отключены,
      resources request 200m/256Mi limit 512Mi;
      установить релиз `tempo` (`grafana/tempo --version <V> -n monitoring`).
      Проверка: под Tempo `Running`; `kubectl -n monitoring port-forward
      svc/tempo 3200:3200` и `curl -s localhost:3200/ready` → `ready`; PVC
      `Bound`. [US3]
- [x] 2.6 Установить `opentelemetry-operator` (`open-telemetry/opentelemetry-operator
      --version <V> -n monitoring`), создать RBAC для `k8sattributes` (если
      чарт не создаёт), манифесты `k8s/monitoring/otel-collectors.yaml` с CR
      `OpenTelemetryCollector otel-agent` (DaemonSet: filelog `/var/log/pods`,
      k8sattributes, otlp → gateway) и `otel-gateway` (Deployment: OTLP
      4317/4318, prometheusremotewrite → Prometheus, логи → Loki OTLP, трейсы →
      Tempo OTLP, метрики :8888 под ServiceMonitor), применить.
      Проверка: `kubectl -n monitoring get opentelemetrycollector` — оба Ready;
      `kubectl -n monitoring get pods -l app.kubernetes.io/component=opentelemetry-collector`
      — `Running` на всех трёх нодах для agent и 1 под gateway;
      `kubectl -n monitoring get svc otel-gateway` — тип `ClusterIP`, порты
      4317/4318/8888. [US1]/[US2]/[US3]
- [x] 2.7 Выложить LAN-вход Grafana: `k8s/monitoring/grafana-gateway.yaml`
      (Cilium Gateway `grafana-gateway`, аннотация
      `lbipam.cilium.io/ips: "192.168.88.212"`, метка `bgp: advertise`, HTTPS
      443 + HTTP 80 redirect, `certificateRefs: grafana-tls`; HTTPRoute
      `grafana` → Service Grafana) и `mikrotik/dns-static-grafana.rsc` (A-запись
      `grafana.homelab.lan → 192.168.88.212`, идемпотентно, по образцу
      `mikrotik/dns-static.rsc`); применить манифесты и импортировать `.rsc` на
      роутере.
      Проверка: `kubectl apply --dry-run=client -f k8s/monitoring/grafana-gateway.yaml`;
      с ноды `getent hosts grafana.homelab.lan` → `192.168.88.212`;
      `curl -sk -o /dev/null -w '%{http_code}' --resolve
      grafana.homelab.lan:443:192.168.88.212 https://grafana.homelab.lan/login`
      → `200`; `echo | openssl s_client -connect 192.168.88.212:443 -servername
      grafana.homelab.lan 2>/dev/null | openssl x509 -noout -subject -issuer`
      содержит `grafana.homelab.lan` и `homelab-ca`. [US4]
- [x] 2.8 Включить ServiceMonitor для `metrics-server`: в
      `k8s/metrics-server/values.yaml` выставить `metrics.enabled: true` и
      `serviceMonitor.enabled: true`, выполнить `helm upgrade --install
      metrics-server metrics-server/metrics-server --version 3.14.0 -n
      kube-system -f values.yaml` (команда из README metrics-server).
      Проверка: `kubectl -n kube-system rollout status deploy/metrics-server`;
      `curl -s 'localhost:9090/api/v1/query?query=up{job="metrics-server"}'`
      возвращает результат. [US1]

## 3. Сценарии: метрики (P1)

- [x] 3.1 Проверить сбор метрик кластера: port-forward Prometheus 9090 и
      `curl -s 'localhost:9090/api/v1/query?query=up' | jq -r
      '.data.result[].metric.job' | sort -u`.
      Проверка (ожидаемо): в списке есть `node-exporter`,
      `kube-state-metrics`, `metrics-server`, задачи OTel Collector; метрики
      нод/control-plane не пусты. [US1]
- [x] 3.2 Проверить приём OTLP-метрики: `kubectl -n monitoring port-forward
      svc/otel-gateway 4318:4318`, отправить `curl -sS -X POST
      http://localhost:4318/v1/metrics -H 'Content-Type: application/json' -d
      '<OTLP JSON с уникальной метрикой otel_smoke_metric>'`, затем запросить
      её в Prometheus (`curl -s 'localhost:9090/api/v1/query?query=otel_smoke_metric'`).
      Проверка (ожидаемо): запрос возвращает `status: success` и непустой
      `data.result` в течение 60 с; тот же рецепт сохранить в README. [US1]
- [x] 3.3 Проверить сохранность метрик при рестарте: удалить под Prometheus
      (`kubectl -n monitoring delete pod -l app.kubernetes.io/name=prometheus`),
      дождаться нового пода, повторить запрос ранее записанной метрики.
      Проверка (ожидаемо): метрика по-прежнему есть в API, PVC остаётся `Bound`
      на том же PV. [US1]

## 4. Сценарии: логи (P2)

- [x] 4.1 Проверить логи подов в Loki: port-forward `svc/loki 3100:3100`,
      `curl -sG 'http://localhost:3100/loki/api/v1/query_range' --data-urlencode
      'query={namespace="monitoring",container="prometheus"}' --data-urlencode 'limit=5'`.
      Проверка (ожидаемо): `status: success`, в `data.result` есть потоки с
      метками `namespace`, `pod`, `container`, `node` и записи за последние
      минуты; тот же запрос — через datasource Loki в Grafana. [US2]
- [x] 4.2 Проверить сбор логов нового пода без изменений приложения: запустить
      временный под из образа, уже закреплённого в `images/common/images.list`
      (например `docker.io/library/registry:2.8.3` с `--command -- sh -c 'echo
      otel-log-smoke; sleep 60'`), затем найти `otel-log-smoke` в Loki за его
      namespace; под удалить.
      Проверка (ожидаемо): строка `otel-log-smoke` находится в Loki в течение
      60 с с метками namespace/pod/container/node. [US2]

## 5. Сценарии: трейсы, Grafana, алерты, секреты (P3)

- [x] 5.1 Проверить приём трейсов: port-forward `svc/otel-gateway
      4318:4318`, отправить OTLP JSON на `/v1/traces` с фиксированным
      `trace_id`; затем port-forward `svc/tempo 3200:3200` и запросить
      `curl -s -o /dev/null -w '%{http_code}' localhost:3200/api/traces/<trace_id>`.
      Проверка (ожидаемо): `200`, API Tempo отдаёт спаны; `kubectl -n
      monitoring get svc otel-gateway -o jsonpath='{.spec.type}'` → `ClusterIP`;
      порты 4317/4318 снаружи кластера недоступны. [US3]
- [x] 5.2 Проверить datasources Grafana: с паролем из Secret
      `kubectl -n monitoring get secret grafana-admin` выполнить `curl -sk -u
      admin:<пароль> https://grafana.homelab.lan/api/datasources` и для каждого
      uid — `/api/datasources/uid/<uid>/health`.
      Проверка (ожидаемо): есть datasources типов `prometheus`, `loki`, `tempo`;
      health каждого `status: OK`. [US4]
- [x] 5.3 Проверить закрытость Grafana из WAN: `/ip/firewall/nat/print` на
      MikroTik (нет dst-nat на `.212`) и `curl -m 5 -k https://192.168.88.212/`
      с внешнего адреса/через WAN-IP.
      Проверка (ожидаемо): правила dst-nat на `.212` нет, соединение из WAN не
      устанавливается (timeout/refuse); публичный Gateway `.220` не менялся. [US4]
- [x] 5.4 Проверить правила алертов и Alertmanager: `curl -s
      localhost:9090/api/v1/rules | jq -r '.status, .data.groups[].name'` (port-forward
      Prometheus), затем временно применить тестовый `PrometheusRule` из README
      (алерт, гарантированно `firing`), проверить `curl -s
      localhost:9093/api/v2/alerts | jq -r '.[].labels.alertname'` (port-forward
      Alertmanager), после проверки удалить правило.
      Проверка (ожидаемо): `status: success`, группы правил kube-prometheus-stack
      присутствуют; тестовый `alertname` есть в Alertmanager, после удаления
      правила алерт исчезает. [US5]
- [x] 5.5 Проверить секреты и отсутствие плавающих тегов/чартов в поставке:
      `kubectl -n monitoring get secret grafana-admin grafana-tls`,
      `rg -n ':(latest)\\b' k8s/monitoring images/common/images.list` (пусто),
      `rg -n "kube-prometheus-stack|opentelemetry-operator|loki|tempo"
      images/onprem/build.sh images/cloud/scripts/05-assets.sh docs/versions.md`.
      Проверка (ожидаемо): Secret'ы на месте, реального пароля в git нет, все
      четыре чарта и их образы закреплены и присутствуют в офлайн-поставке. [US6]/[US7]

## 6. Доводка (Definition of Done)

- [x] 6.1 Создать `k8s/monitoring/README.md` по шаблону `.clinerules/IaC.md`:
      «Файлы», «Схема», «Предварительные требования», «Установка» (все команды с
      `--version`, включая закрытый контур `/opt/offline/charts/<чарт>-<V>.tgz`
      и приватный registry), «Проверка» с фактическим выводом команд и
      «Ожидаемо: …», «Как отправить приложению метрики/логи/трейсы (OTLP)»,
      «Полезные параметры», «Диагностика», «Удаление» и риски (TopoLVM без
      репликации, ёмкость `nuc3`, тонкий пул, retention).
      Проверка: `rg -n "^## (Файлы|Предварительные требования|Установка|Проверка|Удаление)"
      k8s/monitoring/README.md` находит все разделы; каждая команда проверки
      содержит ожидаемый результат. [US1]-[US7]
- [x] 6.2 Обновить `docs/plan.md`: Observability в «Ключевых решениях» и «Что
      развёрнуто» (kube-prometheus-stack + OTel + Loki/Tempo, состав, retention),
      IP-план (LB-IP `192.168.88.212` — Grafana, DNS `grafana.homelab.lan`),
      этап 7, структура репозитория (`k8s/monitoring/`); `docs/versions.md`:
      пины чартов/образов с источником и журнал проверки с фактическим выводом
      команд.
      Проверка: `rg -n "192.168.88.212|grafana.homelab.lan|kube-prometheus-stack|opentelemetry|loki|tempo"
      docs/plan.md docs/versions.md` находит все упоминания; в `docs/plan.md`
      «Что развёрнуто» больше нет `lens-metrics` и упомянуто удаление дубля. [US7]
- [x] 6.3 Проверить идемпотентность: повторно выполнить все `helm upgrade
      --install` с теми же values, `kubectl apply -f k8s/monitoring/` и
      `/import mikrotik/dns-static-grafana.rsc` (скрипт должен сообщить
      `already present`).
      Проверка (ожидаемо): повторный прогон завершается без ошибок, поды не
      перезапускаются (кроме неизменных ревизий), в DNS-скрипте нет дублей
      записи. [US1]-[US7]
- [x] 6.4 Проверить откат: удалить тестовое правило/временный под и убедиться в
      очистке; полный откат стека на живом кластере не выполнять (риск потери
      истории новой инсталляции), зафиксировать в README как непроверенный с
      причиной и точным порядком из design.md («Migration Plan», откат:
      helm uninstall в обратном порядке, PVC `Retain` и CRD остаются, DNS/Gateway
      удаляются вручную).
      Проверка (ожидаемо): тестовые объекты удалены, в README есть раздел
      «Откат» с пометкой «полный откат не проверялся» и причиной. [US7]
- [x] 6.5 Закрыть чекбоксы `tasks.md`, выполнить `openspec validate
      centralized-observability --strict` и `openspec validate --all --strict`.
      Проверка (ожидаемо): обе команды завершаются без ошибок и предупреждений;
      все задачи отмечены `[x]`. [US1]-[US7]

## Workflow follow-up

- Заархивировать change после ревью оператора: `openspec archive centralized-observability`
  и проверить `openspec validate --all --strict`.

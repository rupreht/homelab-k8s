# Design

## Context

См. `proposal.md` — Why. Факты на 01.01.2027 (живой кластер и репозиторий):

- `OpenTelemetryCollector` `monitoring/otel-gateway` (contrib 0.165.0,
  дайджест `sha256:e40d61f1…8cea` закреплён в `k8s/monitoring/otel-collectors.yaml`):
  `receivers.otlp.protocols` — только `grpc: 0.0.0.0:4317`; пайплайн `logs`:
  `[memory_limiter, resource, batch]` → `otlp_http/loki`
  (`http://loki.monitoring.svc.cluster.local:3100/otlp`); `transform`-процессора в
  пайплайне `logs` gateway нет (он есть только в `otel-agent`, где проставляет
  `namespace`/`pod`/`container`/`node` из `k8s.*`-атрибутов `file_log`).
- Loki (`k8s/monitoring/loki-values.yaml`, чарт grafana/loki 7.7.0, app 3.6.20):
  `limits_config.otlp_config.resource_attributes.ignore_defaults: true`,
  `index_label` — только `namespace`, `pod`, `container`, `node`; остальные
  resource-атрибуты (`service.name`, `deployment.environment`) уходят в
  structured metadata. Поток без единой метки Loki отклоняет всем запросом
  (`400 at least one label pair is required per stream`).
- Прямые OTLP-отправители в кластере: поды в `dev-raspisatr` (`bot-max`,
  `bot-telegram`, `mail-relay`) с `OTEL_EXPORTER_OTLP_ENDPOINT=
  otel-gateway.monitoring.svc.cluster.local:4317`, `OTEL_SERVICE_NAME`,
  `OTEL_ENVIRONMENT`; `namespace`/`pod`/`container`/`node` они не передают.
- В логах `otel-gateway-collector` — постоянные дропы `otlp_http/loki`
  (`not retryable`, `dropped_items` от 1 до 64) и в Loki —
  `write operation failed … at least one label pair is required per stream`.

## Goals / Non-Goals

**Goals:**
- Любой лог, принятый `otel-gateway` по OTLP gRPC, доходит до Loki: поток
  всегда имеет хотя бы одну индексную метку.
- Логи `otel-agent` не меняют набор и значения меток (`namespace`, `pod`,
  `container`, `node`); конфиг Loki и приложения не меняются.

**Non-Goals:**
- Восстановление реальных `namespace`/`pod`/`node` отправителей (см.
  `proposal.md` — Вне области).
- Изменение ретенции, лимитов Loki, экспортёров метрик/трейсов и состава
  портов/Service.

## Decisions

### 1. `transform`-процессор в пайплайне `logs` шлюза

В `k8s/monitoring/otel-collectors.yaml`, `spec.config.processors` gateway:

```yaml
transform/loki_labels:
  error_mode: ignore
  log_statements:
    - context: resource
      statements:
        - set(attributes["namespace"], "otlp-direct") where attributes["namespace"] == nil or attributes["namespace"] == ""
```

Пайплайн: `processors: [memory_limiter, resource, transform/loki_labels, batch]`.
Почему так:

- условие `== nil or == ""` закрывает и отсутствие атрибута, и пустое значение
  (Loki трактует пустое значение метки как отсутствие — иначе тот же 400);
- `set` с `where` идемпотентен по построению: логи `otel-agent` с реальным
  `namespace` не переписываются, метка `otlp-direct` ставится только там, где
  `namespace` не передан; повторный проход процессора (перезапуск пайплайна)
  значения не меняет;
- `error_mode: ignore` — сбой одного statement не роняет пайплайн;
- процессор стоит после `resource` (`deployment.environment`) и до `batch`:
  группировка батча уже видит итоговый набор меток потока;
- значение `otlp-direct` (а не `external`/`unknown`) прямо обозначает способ
  попадания лога в Loki и не конфликтует с именами namespace кластера.

Альтернативы:

- **Добавить `service.name` (или `deployment.environment`) в `index_label`
  Loki** — меняет контракт меток Loki и канон спеки («метки namespace/pod/
  container/node»), увеличивает число потоков; отклонено по решению оператора.
- **Обогащать реальные метки в gateway через `k8sattributes` + привязка по
  `connection` (IP отправителя)** — шлюз принимает и логи `otel-agent` (тогда
  ассоциация дала бы под `otel-agent` и подменила бы `k8s.*`-атрибуты
  пересылаемых логов), требует RBAC на `pods` для ServiceAccount шлюза; шире
  поверхности доступа, чем нужно для исправления. Отложено в отдельный change.
- **Полагать метку в приложениях (`OTEL_RESOURCE_ATTRIBUTES`)** — другой
  репозиторий, не защищает от других/будущих прямых отправителей; логи без
  меток всё равно нужно принимать.

### 2. Loki, `otel-agent` и экспортёры не меняются

`loki-values.yaml`, `otel-agent` и экспортёры (`prometheus_remote_write`,
`otlp_grpc/tempo`) остаются как есть: исправление локально для места, где
формируется поток в Loki. Новых образов, чартов и пинов нет: образ contrib
0.165.0 уже закреплён дайджестом в `k8s/monitoring/otel-collectors.yaml`
(источник пина — `docs/versions.md`, пин не меняется); сеть и поставка
закрытого контура не затрагиваются.

### 3. Целевая среда и сетевые требования

- Целевая среда: кластер homelab, namespace `monitoring`, под
  `otel-gateway-collector-*` на нодах `nuc1`–`nuc3` (`nodeSelector:
  kubernetes.io/os: linux`), Loki single-binary на `nuc2`.
- Сеть: новых портов и путей нет. `otel-gateway` по-прежнему слушает только
  gRPC `4317` (`ClusterIP`, Service `otel-gateway`), экспорт в Loki —
  `loki.monitoring.svc.cluster.local:3100` (HTTP); `CiliumNetworkPolicy`
  `otel-gateway-ingress`, `NetworkPolicy` Loki и ServiceMonitor не меняются.
- Ёмкость: дополнительный процессор в gateway — только разбор логов, без
  внешних вызовов и состояния; лимит памяти gateway (384Mi, `memory_limiter`
  300Mi) не повышается, `transform` в contrib-коллекторе память не растит.

### 4. Порядок применения и откат

Применение (идемпотентно, повторный `kubectl apply` безопасен):

1. `kubectl apply -f k8s/monitoring/otel-collectors.yaml` — оператор
   перекатывает Deployment `otel-gateway-collector` (1 реплика); короткий
   разрыв приёма OTLP ~10–20 с, `otel-agent` буферизует и повторяет отправку
   по gRPC. Приложения (`dev-raspisatr`) в этот момент могут потерять часть
   логов (отправка без ретрая у SDK), как и при любом рестарте шлюза.
2. `kubectl -n monitoring rollout status deploy/otel-gateway-collector
   --timeout=120s`; `kubectl -n monitoring get opentelemetrycollector
   otel-gateway -o jsonpath='{.spec.config.processors}'` содержит
   `transform/loki_labels`.
3. Проверки из спек: прямой OTLP-лог появляется в `{namespace="otlp-direct"}`,
   ошибок `otlp_http/loki` в логах gateway нет, логи `otel-agent` сохраняют
   реальные метки.

Откат: `git revert` коммита change + `kubectl apply -f
k8s/monitoring/otel-collectors.yaml` (возвращает прежний конфиг gateway,
перекат Deployment; OTLP gRPC `:4317` и остальные пайплайны не затрагиваются).
Что остаётся после отката: записи в Loki, уже сохранённые в потоке
`namespace="otlp-direct"`, продолжают храниться до истечения ретенции 168h;
новых записей в этот поток не поступает, прямые OTLP-логи снова отбрасываются
Loki. PV/Secret/метки не создаются, миграций нет.

### 5. Риски

- **Все прямые OTLP-логи попадают в один поток `{namespace="otlp-direct"}`** →
  запросы разделяют их по structured metadata (`service.name` и др.) и/или по
  тексту; число меток-значений растёт на 1, кардинальность Loki не страдает;
  лимит `ingestion_rate_mb: 10` — общий на тенант (`auth_enabled: false`), а не
  на поток.
- **Слишком широкий ключ `transform`** → затрагивает только пайплайн `logs`
  gateway; метрики/трейсы — отдельные пайплайны.
- **Странность `namespace="otlp-direct"` в запросах дашбордов** → значение
  документируется в `k8s/monitoring/README.md` (таблица меток логов).
- **Ёмкость данных на PVC Loki (10Gi, TopoLVM без репликации)** → объём логов
  растёт на ранее отбрасывавшийся поток; ретенция 168h и `max_streams_per_user:
  5000` ограничивают рост; контроль — алертов/метрик демонов нет, наблюдаем
  `loki_ingester_chunks_stored_total`/свободное место PVC в задаче доводки.
- **Топология/кворум** → изменение применяется перекатом одного Deployment,
  ноды не выводятся из строя; рестарт API-сервера не требуется.

### 6. Проверка принципов проекта

| Принцип / гейт (`.clinerules/SDD.md`) | Проверка | Статус |
| --- | --- | --- |
| 1. Спека раньше реализации | change с proposal → specs → design → tasks до правок манифестов | выполнено |
| 2. Воспроизводимость и пины | пины образа/чартов не меняются (contrib 0.165.0, дайджест в манифесте; `docs/versions.md` без изменений) | выполнено |
| 3. Идемпотентность и обратимость | `kubectl apply` безопасен повторно; `set … where` не переписывает существующую метку; откат — `git revert` + apply (раздел 4) | выполнено |
| 4. Проверяемость | каждый Scenario спеки — команда + ожидаемый вывод; фактические результаты фиксируются в `tasks.md` и README | выполнено |
| 5. Документация на русском | обновляется `k8s/monitoring/README.md` (таблица меток, проверка), комментарии в манифесте | выполнено |
| Ограничение: IP-план | адреса/порты не меняются | не затронуто |
| Ограничение: топология/кворум | перекат одного Deployment, ноды не трогаем | не затронуто |
| Ограничение: TopoLVM без репликации | том Loki не меняется, рост потока ограничен ретенцией — риск зафиксирован | учтено |
| Ограничение: закрытый контур | новых образов/чартов/Python-пакетов нет, только YAML-конфиг | не затронуто |

Учёт сложности не требуется: изменение — один процессор в существующем
пайплайне, без новых компонентов и зависимостей.

## Open Questions

Нет.
# Design

## Context

См. `proposal.md`. Факты на 01.01.2027 (живой кластер и репозиторий):

- `OpenTelemetryCollector` `monitoring/otel-gateway` (contrib 0.165.0):
  `receivers.otlp.protocols` = `grpc` (`0.0.0.0:4317`) и `http` (`0.0.0.0:4318`);
  пайплайны: `metrics` → `prometheus_remote_write`
  (`vminsert-metrics:8480/insert/0/prometheus/api/v1/write`), `logs` →
  `otlp_http/loki` (`loki:3100/otlp`), `traces` → `otlp_grpc/tempo`
  (`tempo:4317`);
- `otel-agent` (DaemonSet ×3): `file_log` (`/var/log/pods`) → `otlp_grpc/gateway`
  (`otel-gateway.monitoring.svc:4317`);
- Service `monitoring/otel-gateway`: `otlp-grpc:4317`, `otlp-http:4318`,
  `metrics:8888`, тип `ClusterIP`;
- потребителей `4318` в кластере нет: поиск по env контейнеров и ConfigMap
  (`jq` по `.env`/`.data`) находит только сам конфиг коллектора и исторические
  упоминания в `monitoring/tempo`.

## Goals / Non-Goals

**Goals:**
- Единственный OTLP-эндпоинт приёма — gRPC `otel-gateway.monitoring.svc:4317`
  (метрики, логи, трейсы по одному протоколу).
- Согласованные с конфигом Service, README, `docs/plan.md` и spec.

**Non-Goals:**
- Экспортёры и их протоколы (Loki OTLP HTTP `/otlp`, Tempo gRPC, VM remote
  write) — не меняются: ограничение касается только `receivers.otlp`.
- TLS/аутентификация OTLP и публикация наружу.

## Decisions

### 1. Удалить протокол `http` у приёмника `otlp`

`k8s/monitoring/otel-collectors.yaml`, `otel-gateway`, `spec.config.receivers.otlp`:
оставить только

```yaml
receivers:
  otlp:
    protocols:
      grpc:
        endpoint: 0.0.0.0:4317
```

Плюсы: один порт/протокол в приёмнике и Service, меньше поверхность и расход
памяти коллектора (HTTP-сервер не поднимается), однозначный контракт для
приложений (`OTEL_EXPORTER_OTLP_PROTOCOL=grpc`,
`OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-gateway.monitoring.svc.cluster.local:4317`).
Альтернатива «оставить `http` выключенным флагом» отклонена: в конфиге
коллектора такого флага нет, а лишний порт в Service всё равно публиковал бы
необслуживаемый endpoint.

### 2. Удалить порт `4318` из Service `otel-gateway`

Service — контракт внутрикластерного доступа; при выключенном HTTP-приёмнике
порт `otlp-http` (`4318`) становится мёртвым. Оставляем `otlp-grpc:4317` и
`metrics:8888`. Оператор генерирует собственный Service
`otel-gateway-collector` — он не используется приложениями (контракт —
`otel-gateway`), но также лишится `4318`, т.к. порты следуют из конфига.

### 3. Экспортёры не трогаем

`otlp_http/loki` — экспортёр в Loki (Loki принимает OTLP по HTTP
`/otlp/v1/logs`, gRPC-вариант в этом контуре не используется); это не
`receivers.otlp`. Метрики → VictoriaMetrics (`prometheus_remote_write`), трейсы
→ Tempo (`otlp_grpc/tempo`) уже настроены. Поэтому изменение — только приёмник,
Service и документация/spec.

### 4. Порядок применения и откат

Применение: `kubectl apply -f k8s/monitoring/otel-collectors.yaml`; оператор
перекатывает Deployment `otel-gateway-collector` (1 реплика) и обновляет
Service; проверить `4317` (gRPC smoke из README), отсутствие `4318` в Service и
живость пайплайнов (логи в Loki, метрика `otel_smoke_metric` в VM, трейс в
Tempo).

Откат: `git revert` коммита change и повторный
`kubectl apply -f k8s/monitoring/otel-collectors.yaml` (возвращает `http` в
`receivers.otlp` и порт `4318` в Service); данные в Loki/Tempo/VM не
затрагиваются, PVC не меняются.
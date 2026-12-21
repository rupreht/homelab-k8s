# Design

## Context

См. proposal.md — Why. Фактическое состояние кластера на 2026-12-20:

- Alertmanager: 2 реплики `alertmanager-monitoring-kube-prometheus-alertmanager-{0,1}`
  (nuc1/nuc2), gossip-кластер `alertmanager-operated` (headless,
  `publishNotReadyAddresses: true`), `cluster.status=ready`, 2 peer'а; gossip
  обменивается `full_state`/`update` (silences, notification log).
- `VMAlert ruler` (2 реплики): аргумент
  `-notifier.url=http://monitoring-kube-prometheus-alertmanager.monitoring.svc:9093`
  (ClusterIP Service). Соединения keep-alive распределяются Cilium между двумя
  подами: сейчас обе реплики VMAlert попали в pod-0.
- Следствие: `/api/v2/alerts` pod-0 — 12 active, pod-1 — 0;
  `alertmanager_alerts_received_total{status="firing"}`: pod-0 — 58444,
  pod-1 — 0. Silences и notification log при этом синхронизированы (gossip).
- Alertmanager v0.35.1 не реплицирует сами алерты через gossip: HA-модель
  Alertmanager предполагает, что каждый экземпляр получает алерты от
  отправителя (Prometheus/VMAlert), а gossip нужен для silences и nflog.

## Goals / Non-Goals

**Goals:**

- каждая реплика Alertmanager получает полный поток алертов от обеих реплик
  VMAlert;
- `/api/v2/alerts` на репликах совпадает; UI через Gateway не «мигает»;
- доставка в Telegram остаётся однократной (дубли гасятся nflog gossip).

**Non-Goals:**

- автообнаружение реплик Alertmanager в VMAlert (SD нет);
- изменение числа реплик, конфигурации Alertmanager, правил и скрейпа;
- разбор текущих firing-алертов control-plane.

## Decisions

### D1. VMAlert `notifiers` — стабильные per-pod DNS-имена Alertmanager

В `VMAlert ruler.spec.notifiers` перечисляем обе реплики:

```yaml
  notifiers:
    - url: http://alertmanager-monitoring-kube-prometheus-alertmanager-0.alertmanager-operated:9093
    - url: http://alertmanager-monitoring-kube-prometheus-alertmanager-1.alertmanager-operated:9093
```

Короткие DNS-имена `<под>.<svc>` работают из ns `monitoring` через search
домены подов (тот же формат использует prometheus-operator для gossip-peer'ов
`alertmanager-...-1.alertmanager-operated:9094`).

VictoriaMetrics vmalert для каждого `-notifier.url` создаёт отдельный notifier
и отправляет каждый алерт во все перечисленные URL (документация vmalert:
«List all Alertmanager URLs if it runs in the cluster mode»), в отличие от
одного ClusterIP-адреса. DNS-имена подов StatefulSet стабильны (индексы 0/1),
headless-сервис `alertmanager-operated` имеет `publishNotReadyAddresses: true`,
поэтому имена резолвятся и при недоступной реплике (vmalert просто логирует
ошибку отправки в мёртвый URL и продолжает слать в живой).

Альтернативы:

- (а) оставить ClusterIP Service — отклонено: алерты попадают в одну реплику
  (текущий дефект);
- (б) headless-сервис `alertmanager-operated:9093` одним URL — отклонено: DNS
  вернёт несколько A-записей, но HTTP-клиент vmalert выберет один адрес на
  соединение; поведение зависит от балансировки, а не гарантирует доставку в
  обе реплики;
- (в) `replicas: 1` у Alertmanager — отклонено: ломает требование
  `alerting-resilience` о переживании потери ноды;
- (г) `dns+srv` — vmalert не поддерживает SRV-обнаружение notifier'ов.

### D2. Однократность уведомлений сохраняется

Каждая из 2 реплик VMAlert шлёт алерт в каждую из 2 реплик Alertmanager
(4 доставки в API), как и в штатной схеме Prometheus HA. Дубли гасятся
notification log'ом Alertmanager через gossip (уже проверено сценарием спеки
«Дубли от реплик VMAlert доставляются однократно»); конфигурация receiver'ов,
шаблонов и релея не меняется. После изменения проверяем, что в Telegram приходит
одно сообщение и `alertmanager_notifications_total{integration="telegram"}`
суммарно растёт на 1.

### D3. `rollingUpdate.maxUnavailable: 1` для VMAlert

У `VMAlert ruler` жёсткий `podAntiAffinity` (реплики на `nuc1`/`nuc2`) и
`nodeAffinity` только на `nuc1`/`nuc2`. При дефолтном `RollingUpdate`
(`maxSurge: 25%` → 1, `maxUnavailable: 25%` → 0 для `replicaCount: 2`) новый
под создаётся, пока обе ноды заняты старыми, и вечно висит в `Pending`
(«2 node(s) didn't match pod anti-affinity rules»), а старые не удаляются до
`Ready` нового — дедлок выката. `spec.rollingUpdate.maxUnavailable: 1`
разрешает удалить один старый под и занять его ноду — выкат проходит без
ручного вмешательства (вторая реплика продолжает оценку правил).

## Риски / Trade-offs

- [Статический список из 2 подов] → при изменении `replicas` Alertmanager нужно
  обновить `notifiers`; при `replicas: 2` (зафиксировано в values) список
  стабилен, имена подов StatefulSet не меняются при пересоздании.
- [Недоступная реплика Alertmanager] → vmalert пишет ошибку отправки в её URL;
  второй notifier продолжает работать, доставка сохраняется (соответствует
  сценарию спеки о потере ноды).
- [Перевыкат VMAlert] → оператор обновит VMAlert и пересоздаст 2 пода vmalert;
  оценка правил на второй реплике продолжается, кратковременного пропуска
  доставки нет (интервал оценки 30s, `for` у правил больше).
- [Закрытый контур] → новых образов/чартов/подов нет.

## Migration Plan

1. Применить обновлённый `k8s/monitoring/victoriametrics.yaml`
   (`kubectl apply -f k8s/monitoring/victoriametrics.yaml`) → оператор
   перевыкатит VMAlert с двумя `-notifier.url`.
2. Проверить: в аргументах подов vmalert два `-notifier.url`; в течение ~1–2
   минут `alertmanager_alerts{state="active"}` и `/api/v2/alerts` на pod-0 и
   pod-1 совпадают; тестовый алерт виден на обеих репликах; в Telegram — одно
   сообщение.

Откат: вернуть в `notifiers` один URL ClusterIP и применить манифест
(`kubectl apply -f k8s/monitoring/victoriametrics.yaml` из прежнего коммита);
Alertmanager не затрагивается.

## Проверка принципов проекта

| Гейт (.clinerules/SDD.md) | Статус |
| --- | --- |
| Идемпотентность | да: `kubectl apply`, декларативный `spec.notifiers` |
| Секреты вне git | да: секреты не затрагиваются |
| Пины версий | новых пинов нет (vmalert v1.158.0, Alertmanager v0.35.1) |
| Закрытый контур | да: новых образов/чартов нет |
| IP-план | да: новых LB-IP/портов нет |
| Ёмкость nuc3 | ок: новых подов нет, только перевыкат существующих vmalert |
| Кворум etcd | ок: control-plane не перезапускается |
| Откат | да: возврат одного ClusterIP-URL в `notifiers` |

## Open Questions

- Нужно ли при масштабировании Alertmanager (`replicas > 2`) автоматизировать
  генерацию списка notifier'ов (например, шаблоном/скриптом) — вне этого change.

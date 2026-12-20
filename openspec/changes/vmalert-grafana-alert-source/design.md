# Design

## Context

См. proposal.md — Why. Текущее состояние из репозитория и кластера:

- `VMAlert ruler` (`k8s/monitoring/victoriametrics.yaml`, ns `monitoring`,
  2 реплики, VictoriaMetrics v1.158.0, оператор v0.76.0) оценивает правила из
  `PrometheusRule` и шлёт алерты в обе реплики Alertmanager через
  `spec.notifiers`. В аргументах подов vmalert нет `-external.url` и
  `-external.alert.source`, поэтому `generatorURL` алертов —
  `http://vmalert-ruler-<hash>:8080/vmalert/alert?group_id=...&alert_id=...`
  (проверено `curl -sk https://alertmanager.homelab.lan/api/v2/alerts`).
- Grafana доступна из LAN: `https://grafana.homelab.lan` (Cilium Gateway
  `monitoring-gateway`, LB-IP `192.168.88.212`, сертификат `homelab-ca`), версия
  Grafana `13.4.0`.
- Datasource Grafana для метрик — `name: Prometheus`, `uid: prometheus`, URL
  `http://vmselect-metrics.monitoring.svc:8481/select/0/prometheus`
  (ConfigMap `monitoring-kube-prometheus-grafana-datasource`).
- vmalert v1.158.0 поддерживает флаги `-external.url` (хост/схема/порт для
  source-ссылки) и `-external.alert.source` (шаблон пути с данными алерта:
  `.Expr`, `.ActiveAt`, `.Labels`, `.Type` и др.), см. документацию vmalert
  «Link to alert source» (`https://docs.victoriametrics.com/victoriametrics/vmalert/`).
- `VMAlert` CRD оператора v0.76.0 имеет `spec.extraArgs` (map флаг→значение,
  превращается в аргументы `-<key>=<value>`); `rollingUpdate.maxUnavailable: 1`
  уже задан (change `alertmanager-ha-alerts-sync`).

## Goals / Non-Goals

**Goals:**

- «Source» (`generatorURL`) любого алерта в Alertmanager ведёт в Grafana
  Explore с выражением этого алерта и временем от его активации;
- изменение только в `VMAlert.spec.extraArgs` и документации; Alertmanager,
  правила алертов, доставка в Telegram не меняются;
- идемпотентное применение `kubectl apply -f k8s/monitoring/victoriametrics.yaml`
  и понятный откат.

**Non-Goals:**

- ссылки на конкретные дашборды/панели Grafana и правка `PrometheusRule`;
- ссылка в Telegram-сообщениях (`telegram.bounded.message`);
- публикация UI vmalert или Grafana в WAN.

## Decisions

### D1. Ссылка на Grafana Explore через `external.url` + `external.alert.source`

В `VMAlert ruler` (`k8s/monitoring/victoriametrics.yaml`) добавляется:

```yaml
spec:
  extraArgs:
    external.url: https://grafana.homelab.lan
    external.alert.source: >-
      explore?left={"datasource":"prometheus","queries":[{"expr":{{ .Expr|jsonEscape|queryEscape }},"refId":"A"}],"range":{"from":"{{ .ActiveAt.UnixMilli }}","to":"now"}}
```

- `external.url` даёт схему и хост (`https://grafana.homelab.lan`), шаблон
  `external.alert.source` — путь `explore?...` (без ведущего `/`, как в
  документации vmalert).
- Шаблон взят из официального примера vmalert «Link to alert source»:
  `{{ .Expr|jsonEscape|queryEscape }}` экранирует выражение правила для JSON и
  URL, `{{ .ActiveAt.UnixMilli }}` открывает диапазон от момента активации
  алерта до `now`.
- Датасорс задаётся по `uid` (`prometheus` — фактический `uid` датасорса
  Grafana, см. Context), а не по отображаемому имени.
- Альтернатива — `external.alert.source` с `vmui` / собственным UI vmalert:
  отклонена, т.к. vmalert в LAN не опубликован, а Grafana уже доступна
  оператору и содержит datasource метрик.

### D2. Ссылка на дашборд/панель — вне области этого изменения

Штатные дашборды kube-prometheus-stack не соответствуют алертам 1:1
(`TargetDown`, `KubeSchedulerDown` и др. не имеют панели), а в правилах нет
привязки «алерт → дашборд». Универсальная Explore-ссылка работает для всех
правил без правки `PrometheusRule`. Точечные ссылки на панели можно добавить
позже через аннотации правил (vmalert умеет добавлять дополнительные ссылки в
`annotations`) — отдельным change.

### D3. Размещение в манифесте и перевыкат

`extraArgs` добавляется в существующий `VMAlert ruler` в
`k8s/monitoring/victoriametrics.yaml`; оператор v0.76.0 сам обновит Deployment
и аргументы подов. Перевыкат rolling (`maxUnavailable: 1`, 2 реплики на
`nuc1`/`nuc2`) — оценка правил не прерывается. `Alertmanager` не перезапускается:
`generatorURL` передаётся в каждом алерте, fingerprint алертов в Alertmanager
считается по меткам, а не по URL, поэтому повторных уведомлений из-за смены
ссылки не будет.

## Risks / Trade-offs

- **Формат `left=` в Grafana 13.4** — пример vmalert использует
  legacy-параметр `explore?left=...`; после применения проверяется, что
  URL из `generatorURL` открывается в Grafana (редирект на логин/страница
  Explore, не 404/ошибка парсинга). Если Grafana 13.4 перестала принимать
  `left=`, заменить шаблон на формат `panes`/`schemaVersion=1` (правка только
  `external.alert.source`) — фиксируется в проверке задачи.
- **Ссылка работает только из LAN** и требует доверия `homelab-ca` в браузере
  оператора (как и сама `https://grafana.homelab.lan`); из WAN ссылка
  недоступна — это согласуется с моделью доступа Grafana.
- **Пробелы/кавычки в URL**: `generatorURL` содержит неэкранированный JSON в
  параметре `left`; браузер кодирует его при переходе. Проверка — фактическим
  открытием ссылки из UI Alertmanager и/или `curl` по URL из API.
- **Откат**: удалить `external.url` и `external.alert.source` из
  `VMAlert.spec.extraArgs` (или `kubectl apply` прежней версии манифеста) —
  vmalert вернётся к локальным `generatorURL`; остаточных объектов нет.

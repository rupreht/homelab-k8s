# Proposal

## Why

В UI Alertmanager у каждого алерта есть ссылка «Source» (поле `generatorURL`),
которая сейчас ведёт на внутренний адрес vmalert
(`http://vmalert-ruler-<hash>:8080/vmalert/alert?...`) — из LAN она
недоступна, и оператор при разборе инцидента не может перейти к данным
алерта. При этом Grafana уже опубликована в LAN
(`https://grafana.homelab.lan`) и имеет datasource `prometheus` (VMSelect),
поэтому ссылку алерта нужно направлять в Grafana.

## What Changes

- `VMAlert ruler` получает переопределение source-ссылки алертов: вместо
  локального адреса vmalert `generatorURL` формируется как абсолютный URL
  Grafana Explore (`https://grafana.homelab.lan`) с выражением алерта и
  временем от начала его активности; Alertmanager не меняется.
- Ссылка на конкретный дашборд/панель Grafana в рамках этого изменения не
  настраивается — базовый вариант покрывает все алерты без правки
  `PrometheusRule` (дашборды kube-prometheus-stack не соответствуют алертам
  1:1 и не имеют привязки к правилам).
- Документация: `k8s/monitoring/README.md` (описание ссылки Source и
  проверки), `docs/versions.md` (журнал проверки).

## Capabilities

### New Capabilities

<!-- нет: меняется существующее требование observability/centralized-telemetry -->

### Modified Capabilities

- `observability/centralized-telemetry`: добавляется требование, что ссылка
  `Source` (`generatorURL`) алертов в Alertmanager ведёт в Grafana (Explore с
  выражением алерта), а не на локальный адрес vmalert.

## Impact

- затрагиваемые пути репозитория: `k8s/monitoring/victoriametrics.yaml`
  (`VMAlert.spec.extraArgs`), `k8s/monitoring/README.md`,
  `docs/versions.md`; OpenSpec-артефакты change.
- внешние эффекты: меняется только поле `generatorURL` у алертов в
  Alertmanager (ссылка «Source» в LAN-UI и в API `/api/v2/alerts`);
  перевыкатываются 2 пода `vmalert` (rolling, `maxUnavailable: 1`), разрыва
  оценки правил и доставки алертов в Telegram нет; новых образов, чартов,
  LB-IP, DNS-записей, портов и секретов нет; Alertmanager и его конфигурация
  не перезапускаются.
- доступ: ссылка ведёт на `https://grafana.homelab.lan/explore` — только из
  LAN (как и сам UI Grafana), сертификат `homelab-ca`.

## Вне области

- Ссылки на конкретные дашборды/панели Grafana и привязка правил к
  `dashboard_uid` (аннотации/метки в `PrometheusRule`) — отдельное изменение
  при необходимости.
- Добавление ссылки в Telegram-шаблон уведомлений
  (`telegram.bounded.message`) — отдельное изменение.
- Изменение конфигурации Alertmanager (receiver'ы, шаблоны, маршруты) и
  правил алертов kube-prometheus-stack.
- Собственный UI vmalert и его публикация в LAN/WAN.

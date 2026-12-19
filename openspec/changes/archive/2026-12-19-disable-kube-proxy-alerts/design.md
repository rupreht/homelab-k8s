# Design

## Context

См. `proposal.md` («Why»). Кластер: 3 ноды, Cilium 1.20.5 с
`kubeProxyReplacement=true` (`k8s/cilium/values.yaml`), `kube-proxy` не
развёрнут. kube-prometheus-stack 96.8.1 (values:
`k8s/monitoring/kube-prometheus-stack-values.yaml`) по умолчанию имеет
`kubeProxy.enabled: true`, из-за чего в `monitoring` созданы PrometheusRule
`monitoring-kube-prometheus-kubernetes-system-kube-proxy` (алерты
`KubeProxyDown`, `KubeProxyInstanceUnreachable`), ServiceMonitor
`monitoring-kube-prometheus-kube-proxy` и дашборд ConfigMap
`monitoring-kube-prometheus-proxy`. Проверено 19.12.2026: `KubeProxyDown`
находится в состоянии `firing` и приходит в Telegram.

## Goals / Non-Goals

**Goals:**

- Убрать ложный алерт `KubeProxyDown` и сопутствующий мониторинг kube-proxy
  штатной настройкой чарта без ручных правок сгенерированных ресурсов.
- Сохранить все остальные правила, ServiceMonitor'ы и дашборды.

**Non-Goals:**

- Разбор других активных алертов (`etcdInsufficientMembers`,
  `KubeSchedulerInstanceUnreachable`, `KubeControllerManagerInstanceUnreachable`,
  `TargetDown` и т. п.).
- Замена правил kube-proxy и изменение Cilium.

## Decisions

### D1. `kubeProxy.enabled: false` в values kube-prometheus-stack

В `k8s/monitoring/kube-prometheus-stack-values.yaml` добавляется
`kubeProxy: enabled: false` с комментарием «в кластере Cilium с
kubeProxyReplacement=true, kube-proxy отсутствует». Чарт перестаёт рендерить
`templates/prometheus/rules-1.14/kubernetes-system-kube-proxy.yaml`,
`templates/exporters/kube-proxy/*` и `templates/grafana/dashboards-1.14/proxy.yaml`,
`helm upgrade` удаляет соответствующие объекты из `monitoring`. Проверено
`helm template` (19.12.2026): при `kubeProxy.enabled=false` `KubeProxyDown` и
ServiceMonitor kube-proxy в рендере отсутствуют.

Альтернативы: (а) silence в Alertmanager — правило остаётся и требует
сопровождения, не убирает мёртвый ServiceMonitor/дашборд; (б) ручное удаление
PrometheusRule/ServiceMonitor — чарт вернёт их при следующем `helm upgrade`;
(в) фильтрация правил по regex — хрупко и не документирует причину. Выбран
штатный переключатель чарта.

## Целевая среда

Кластер v1.36.x (3 ноды), namespace `monitoring`, kube-prometheus-stack 96.8.1 /
Prometheus v3.17.0 / Alertmanager v0.35.1. Меняется только конфигурация чарта
(`helm upgrade --install monitoring ... -f k8s/monitoring/kube-prometheus-stack-values.yaml`):
Prometheus перечитывает правила, объекты kube-proxy удаляются; PVC, ресурсы,
nodeSelector'ы и секреты не меняются.

## Пины и поставка (закрытый контур)

Новых компонентов, образов и чартов нет — меняется только values
kube-prometheus-stack 96.8.1 (уже в `docs/versions.md` и офлайн-наборе
`images/`). Плавающих тегов не добавляется; `docs/versions.md` пополняется
записью журнала проверок.

## Сетевые требования

Изменений нет: новые адреса, порты, LB-IP, правила MikroTik и сетевые политики
не добавляются. ServiceMonitor kube-proxy (скрейп несуществующего kube-proxy)
исчезает.

## Порядок применения и откат

Порядок: добавить `kubeProxy: {enabled: false}` в
`k8s/monitoring/kube-prometheus-stack-values.yaml` → выполнить
`helm upgrade --install monitoring prometheus-community/kube-prometheus-stack
--version 96.8.1 --namespace monitoring -f
k8s/monitoring/kube-prometheus-stack-values.yaml --wait` → проверить отсутствие
PrometheusRule/ServiceMonitor/ConfigMap kube-proxy, правила `KubeProxyDown` в
Prometheus и алерта в Alertmanager/Telegram.

Откат: убрать `kubeProxy.enabled: false` из values (вернуть дефолт `true`) и
повторить `helm upgrade --install monitoring ...` — PrometheusRule,
ServiceMonitor и дашборд kube-proxy вернутся, `KubeProxyDown` снова начнёт
срабатывать. Остаётся: записи в `docs/versions.md` и README (история).

## Риски / Trade-offs

- [В кластере когда-нибудь появится kube-proxy] → тогда вернуть
  `kubeProxy.enabled: true` в values и выполнить `helm upgrade` (откат выше);
  сейчас Cilium kubeProxyReplacement=true зафиксирован в `k8s/cilium/values.yaml`.
- [Пропадёт дашборд kube-proxy] → он и так пустой без kube-proxy.
- [Кворум etcd / TopoLVM / `nuc3`] → не затрагиваются: ноды, control-plane и
  PVC не перезапускаются/не меняются, меняется только конфигурация
  Prometheus/Alertmanager.

## Проверка принципов проекта

| Гейт (`.clinerules/SDD.md`) | Статус | Пояснение |
| --- | --- | --- |
| Spec-first | да | план (proposal → specs → design → tasks) до правки values |
| Воспроизводимость и пины | да | новых пинов нет, чарт 96.8.1 не меняется |
| Идемпотентность и обратимость | да | `helm upgrade --install` идемпотентен; откат — возврат `kubeProxy.enabled` |
| Проверяемость | да | каждый Scenario спеки — команда + ожидаемый вывод |
| Документация на русском, без секретов | да | обновляются README мониторинга и журнал версий |
| IP-план | да | сетевых изменений нет |
| Топология / кворум etcd | да | ноды и control-plane не перезапускаются |
| Хранилище TopoLVM | да | PVC не меняются |
| Закрытый контур | да | новых образов/чартов нет |

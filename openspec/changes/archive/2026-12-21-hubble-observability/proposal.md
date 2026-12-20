# Proposal

## Why

Сейчас Hubble в Cilium включён только как сервер в агентах: relay, UI и метрики
выключены, поэтому оператор не видит L3–L7-потоки (DNS, дропы, TCP, HTTP) в
интерфейсе и не может строить по ним алерты. Контур наблюдаемости уже есть
(VictoriaMetrics, VMAlert, Alertmanager, Grafana, LAN-вход мониторинга на
`192.168.88.212`), и Hubble должен стать его частью: визуализация потоков в LAN,
сбор метрик Hubble через VMAgent и правила алертов в VMAlert.

## What Changes

- Cilium-компоненты Hubble: `hubble-relay` (2 реплики, PDB, ресурсы, размещение
  на `nuc1`/`nuc2`), `hubble-ui` (1 реплика, ресурсы, размещение на
  `nuc1`/`nuc2`), mTLS relay↔agent через автоматически генерируемые сертификаты
  Helm-чарта Cilium.
- Метрики Hubble (`dns`, `drop`, `tcp`, `flow`, `icmp`, `http`) на агентах и
  метрики `hubble-relay`: ServiceMonitor'ы с меткой `release=monitoring`, скрейп
  VMAgent'ом в VictoriaMetrics (retention 15d, без изменений VMCluster).
- Правила алертов Hubble (`PrometheusRule`, `release=monitoring`) в VMAlert:
  недоступность целей/метрик Hubble, доля отказов DNS, интенсивность дропов вне
  `POLICY_DENIED`, доля HTTP 5xx; доставка — существующим маршрутом
  Alertmanager → Telegram.
- LAN-вход Hubble UI: `https://hubble.homelab.lan` на общем LB-IP
  `192.168.88.212` через существующий Gateway `monitoring-gateway` (SNI/Host,
  сертификат `homelab-ca`, редирект HTTP→HTTPS), cross-namespace маршрут в
  `kube-system/hubble-ui` через `ReferenceGrant`, A-запись в LAN DNS на MikroTik;
  в WAN не публикуется.
- Дашборды Hubble в Grafana (ConfigMap'ы с меткой `grafana_dashboard=1`,
  обнаружение штатным sidecar'ом Grafana).
- Пины образов Hubble (`hubble-relay`, `hubble-ui`, `hubble-ui-backend`) в
  `images/common/images.list`, `docs/versions.md`, README компонентов.

## Capabilities

### New Capabilities

<!-- нет: поведение расширяет существующую спеку observability/centralized-telemetry -->

### Modified Capabilities

- `observability/centralized-telemetry`: добавляются требования к Hubble
  (relay/UI, LAN-доступ к UI, сбор метрик Hubble в VictoriaMetrics, правила
  алертов по метрикам Hubble, дашборды Hubble в Grafana, пины и офлайн-поставка
  образов Hubble); существующие требования к метрикам, алертам, LAN-входам и
  пинам сохраняются.

## Impact

- затрагиваемые пути репозитория: `k8s/cilium/values.yaml`,
  `k8s/cilium/README.md`, `k8s/monitoring/monitoring-gateway.yaml`,
  `k8s/monitoring/hubble-ui-route.yaml` (новый HTTPRoute + ReferenceGrant),
  `k8s/monitoring/hubble-alerts.yaml` (новый PrometheusRule),
  `k8s/monitoring/README.md`, `mikrotik/dns-static-hubble.rsc` (новый скрипт),
  `images/common/images.list`, `docs/plan.md`, `docs/versions.md`.
- внешние эффекты: новых LB-IP из пула `.200–240` не занимается (Hubble UI
  вешается на уже занятый `.212`); добавляются listener'ы `hubble.homelab.lan`
  на `:80`/`:443` того же Gateway; A-запись `hubble.homelab.lan → 192.168.88.212`
  в LAN DNS MikroTik; в WAN новых портов/правил нет; новые порты внутри
  кластера — метрики Hubble `9965`/`9966` (ClusterIP/headless, только скрейп
  VMAgent), relay gRPC `80`/`4245` внутри кластера.
- нагрузка: новые поды `hubble-relay` ×2 и `hubble-ui` ×1 на `nuc1`/`nuc2`
  (без PVC), небольшая дополнительная нагрузка на cilium-agent от метрик
  Hubble; control-plane/etcd не перезапускаются.
- закрытый контур: новый чарт не требуется (Cilium 1.20.5 уже в офлайн-наборе),
  но три образа Hubble должны быть добавлены в `images/common/images.list` и
  доставлены на ноды до включения relay/UI.

## Вне области

- Замена Hubble UI на Grafana-дашборды или отказ от Hubble UI.
- Публикация Hubble UI в WAN (dst-nat на MikroTik для `.212`), аутентификация/SSO
  перед Hubble UI (вход только из LAN, как у Grafana/Alertmanager).
- Экспорт потоков Hubble в Tempo/OpenTelemetry (`hubble.export`) и сбор
  произвольных L7-трейсов.
- Изменение retention/репликации VictoriaMetrics, состава `VMAgent`/`VMAlert`,
  конфигурации Alertmanager/Telegram и правил kube-prometheus-stack.
- Мониторинг `cilium-agent`/`cilium-operator`/`cilium-envoy` метрик (отдельный
  предмет, не метрики Hubble).
- Изменение BGP/L2-анонсов, DHCP, ключей `homelab-ca` и TLS-модели Gateway.

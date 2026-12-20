# Design

## Context

См. proposal.md — Why. Текущее состояние и ограничения, которые формируют подход:

- **Целевая среда**: 3× Intel NUC (Debian 13.8, kubeadm v1.36.8, все ноды
  control-plane + worker, etcd-кворум 2/3), `nuc3` — 4 CPU / ~3.9 GiB RAM;
  Cilium **1.20.5** установлен Helm-релизом `cilium` в `kube-system`
  (`k8s/cilium/values.yaml`: `kubeProxyReplacement`, BGP, LB IPAM, L2-анонсы,
  Gateway API); чарт уже в офлайн-наборе
  `images/onprem/assets/offline/charts/cilium-1.20.5.tgz`.
- Hubble в Cilium 1.20.5: `hubble.enabled: true` и `hubble.tls.enabled: true`
  (`auto.method: helm`) — дефолты чарта, но `hubble.relay.enabled`,
  `hubble.ui.enabled`, `hubble.metrics.enabled`, `hubble.metrics.dashboards.enabled`
  — `false`/`~`. Секреты mTLS (`hubble-server-certs`,
  `hubble-relay-client-certs`) чарт создаёт при включённом relay и переиспользует
  через `lookup` (повторный `helm upgrade` сертификаты не ротирует).
- Наблюдаемость: `VMAgent scraper` (2 реплики, `scrapeInterval: 30s`,
  `selectAllByDefault: false`) выбирает `ServiceMonitor`/`PodMonitor` с меткой
  `release=monitoring` во **всех** namespace (`serviceScrapeNamespaceSelector: {}`),
  пишет в `VMCluster metrics` (retention 15d, RF=2); `VMAlert ruler` грузит
  `PrometheusRule` с `release=monitoring` (`ruleNamespaceSelector: {}`) и шлёт
  алерты в обе реплики Alertmanager (`k8s/monitoring/victoriametrics.yaml`).
- LAN-вход мониторинга: Gateway `monitoring-gateway` в `monitoring` на LB-IP
  `192.168.88.212` (`lbipam.cilium.io/ips`, метка `bgp: advertise`,
  `k8s/monitoring/monitoring-gateway.yaml`) с listener'ами `http-*`/`https-*`
  для `grafana.homelab.lan` и `alertmanager.homelab.lan` (`allowedRoutes.from:
  Same`), TLS-сертификаты `homelab-ca` (`k8s/monitoring/tls/issue-cert.sh`,
  ключи вне git в `~/.homelab-ca/<имя>`), DNS — A-записи MikroTik
  (`mikrotik/dns-static-*.rsc`), в WAN `.212` не публикуется.
- Cross-namespace маршрут уже применяется в проекте: HTTPRoute в
  `public-gateway` → Service `keycloak-http` в `keycloak` через `ReferenceGrant`
  в namespace backend'а (`k8s/public-gateway/referencegrant-keycloak.yaml`).
- Grafana (kube-prometheus-stack 96.8.1) имеет включённый sidecar дашбордов
  (`grafana.sidecar.dashboards.enabled: true`, `label: grafana_dashboard`,
  `searchNamespace: ALL` — дефолты чарта).

## Goals / Non-Goals

**Goals:**

- включить полный контур Hubble (relay ×2 + UI ×1, mTLS) в существующем релизе
  Cilium 1.20.5 без нового чарта и без новых PVC;
- собирать метрики Hubble в VictoriaMetrics штатным VMAgent по ServiceMonitor'ам
  с `release=monitoring`;
- правила алертов Hubble в отдельном `PrometheusRule` с доставкой существующим
  маршрутом Alertmanager → Telegram;
- LAN-вход `https://hubble.homelab.lan` на `.212` по образцу Grafana/Alertmanager
  (SNI/Host, `homelab-ca`, 301 с HTTP, LAN DNS, без WAN);
- дашборды Hubble в Grafana без ручного импорта;
- воспроизводимость в закрытом контуре: пины трёх образов Hubble, README,
  `docs/plan.md`, `docs/versions.md`.

**Non-Goals:**

- новые LB-IP (`.213+`) и новый Gateway — используется существующий
  `monitoring-gateway` на `.212`;
- изменение `VMAgent`/`VMAlert`/`VMCluster`/Alertmanager (селекторы и маршруты уже
  подходят; retention/реплики не трогаем);
- сбор метрик `cilium-agent`/`cilium-operator`/`cilium-envoy` (это не Hubble
  metrics: включало бы `prometheus.enabled` и отдельные SM);
- экспорт потоков в Tempo/OTLP (`hubble.export`), L7-трейсинг, замена Hubble UI
  на Grafana;
- аутентификация Hubble UI / SSO и публикация в WAN;
- ротация сертификатов Hubble TLS через CronJob/cert-manager (остаётся
  `method: helm` с переиспользованием секретов).

## Пины и поставка (закрытый контур)

| Компонент | Пин | Источник пина |
| --- | --- | --- |
| Cilium (чарт) | **1.20.5** (`cilium-1.20.5.tgz`) | уже в `docs/versions.md`, `images/onprem/build.sh`, `images/cloud/scripts/05-assets.sh`; локальный чарт `images/onprem/assets/offline/charts/cilium-1.20.5.tgz` |
| `hubble-relay` | `quay.io/cilium/hubble-relay:v1.20.5@sha256:d0b3f5b944adc4a79f82ac51bcdc2d723b734c2c97872d8551626ad48b3c5538` | дефолт чарта Cilium 1.20.5 (`hubble.relay.image`: tag/digest/useDigest: true), проверено в локальном `cilium-1.20.5.tgz` (`cilium/values.yaml`) 21.12.2026 |
| `hubble-ui` (frontend) | `quay.io/cilium/hubble-ui:v0.13.6@sha256:049a80a03585c043d0c3121bdc518c72b0fd42bae07e4bcce0fdb8f1e88041d0` | дефолт чарта Cilium 1.20.5 (`hubble.ui.frontend.image`), `useDigest: true`; тот же локальный чарт |
| `hubble-ui-backend` | `quay.io/cilium/hubble-ui-backend:v0.13.6@sha256:83b3fc763f3d49948c306bf49b08277383e195904b9ca5c0c0022b2112628787` | дефолт чарта Cilium 1.20.5 (`hubble.ui.backend.image`), `useDigest: true`; тот же локальный чарт |

- В `k8s/cilium/values.yaml` образы явно не переопределяются (используются
  digest-дефолты чарта); в `images/common/images.list` добавляются три строки с
  тегом и digest, в `docs/versions.md` — строки пинов и запись журнала проверки.
- Новых Helm-чартов нет: `cilium-1.20.5.tgz` уже скачивается
  `images/onprem/build.sh` и `images/cloud/scripts/05-assets.sh`; правки
  `build.sh` не требуются. Образы Hubble должны быть запечены в golden-образ
  (`images/common/images.list` → `scripts/04-images.sh`) **или** загружены на
  все три ноды вручную (`ctr -n k8s.io images import` / приватный registry
  `192.168.88.210:5000`) до `helm upgrade`: внешние `quay.io` из кластера
  недоступны, иначе поды Hubble уйдут в `ImagePullBackOff`.
- Секреты mTLS Hubble генерирует Helm-чарт Cilium при upgrade (в git не
  попадают). TLS для LAN-входа выпускает `k8s/monitoring/tls/issue-cert.sh
  hubble.homelab.lan` (CA `homelab-ca`, ключи вне git в `~/.homelab-ca/hubble/`),
  в кластере — Secret `monitoring/hubble-tls`.

## Сетевые требования

- **LAN**: `hubble.homelab.lan:443` → `192.168.88.212` (существующий LB-IP,
  новых адресов не занимаем); listener'ы `http-hubble` (80) и `https-hubble`
  (443) добавляются в Gateway `monitoring-gateway` (ns `monitoring`); TLS
  терминирует Envoy сертификатом `hubble-tls` (`homelab-ca`); HTTP → HTTPS 301.
- **Маршрутизация**: HTTPRoute `hubble` в ns `monitoring` → Service
  `kube-system/hubble-ui:80`; ReferenceGrant `hubble-ui-monitoring` в ns
  `kube-system` разрешает только HTTPRoute из `monitoring` ссылаться только на
  Service `hubble-ui`.
- **DNS**: MikroTik LAN DNS A-запись `hubble.homelab.lan → 192.168.88.212`
  (`mikrotik/dns-static-hubble.rsc`, create-if-missing, TTL 1d); в WAN новых
  dst-nat/forward нет.
- **Внутри кластера**: метрики Hubble — Service `kube-system/hubble-metrics`
  (headless, порт `9965`, selector `k8s-app: cilium`) и
  `kube-system/hubble-relay-metrics` (headless, `9966`, selector
  `k8s-app: hubble-relay`); их скрейпит VMAgent (namespaceSelector — все ns).
  `hubble-relay` слушает `:80` (plaintext внутри кластера, TLS сервер relay
  выключен по дефолту), `hubble-ui` — Service `:80` → `8081`.

## Decisions

### D1. Весь контур Hubble включается в существующем релизе Cilium

В `k8s/cilium/values.yaml` добавляется блок `hubble`:

- `hubble.enabled: true` (явно) и mTLS `hubble.tls.enabled: true` с
  `auto.method: helm` (дефолты чарта; секреты `hubble-server-certs`,
  `hubble-relay-client-certs` генерируются чартом и переиспользуются `lookup`);
- `hubble.relay.enabled: true`, `replicas: 2`, PDB `minAvailable: 1`
  (`maxUnavailable: null`), `priorityClassName: system-cluster-critical`,
  `resources` requests `50m/64Mi`, limits `200m/128Mi`, `rollOutPods: true`;
  `affinity`: `nodeAffinity` только `nuc1`/`nuc2` + `podAntiAffinity` между
  репликами relay по `kubernetes.io/hostname` (дефолтный `podAffinity` чарта к
  cilium-agent на той же ноде сохраняется и выполняется на `nuc1`/`nuc2`);
- `hubble.ui.enabled: true`, `replicas: 1`, `resources` frontend/backend requests
  `20m/32Mi`, limits `100m/64Mi`, `affinity.nodeAffinity` только `nuc1`/`nuc2`;
- `hubble.relay.prometheus.enabled: true` (`port: 9966`) и
  `hubble.relay.prometheus.serviceMonitor.enabled: true`,
  `labels: {release: monitoring}`, `interval: 30s`;
- `hubble.metrics.enabled`: `dns:query;ignoreAAAA`, `drop`, `tcp`, `flow`,
  `icmp`, `http` (пример из values чарта 1.20.5), `enableOpenMetrics: true`,
  `port: 9965`, `serviceMonitor.enabled: true`, `labels: {release: monitoring}`,
  `interval: 30s`, `jobLabel: k8s-app`;
- `hubble.metrics.dashboards.enabled: true`, `namespace: monitoring` (ConfigMap'ы
  дашбордов в namespace `monitoring`, где их находит sidecar Grafana).

Почему не отдельный Helm-релиз/чарт Hubble: Hubble поставляется только как часть
чарта Cilium; отдельный релиз дублировал бы CRD/агентов и ломал единый upgrade.

Почему relay ×2 и только `nuc1`/`nuc2`: `nuc3` — 4 CPU / ~3.9 GiB, там уже
`vmstorage` и Tempo; relay/ui — stateless и небольшие, на `nuc1`/`nuc2` есть
запас, а две реплики relay переживают потерю одной ноды и обновление без
недоступности UI (PDB `minAvailable: 1`). UI — 1 реплика, без PVC.

Почему именно эти метрики: `dns`/`drop`/`tcp`/`flow`/`icmp`/`http` — минимальный
набор для алертов DNS/дропов/HTTP и штатных дашбордов Hubble; `port-distribution`
не включаем (высокая кардинальность без алертов).

### D2. Скрейп метрик Hubble — через штатные ServiceMonitor'ы чарта

Cilium 1.20.5 при `hubble.metrics.enabled` создаёт Service
`hubble-metrics` и (при `hubble.metrics.serviceMonitor.enabled`) ServiceMonitor
`kube-system/hubble`; при `hubble.relay.prometheus.enabled` — Service
`hubble-relay-metrics` и ServiceMonitor `kube-system/hubble-relay`.
Метка `release: monitoring` добавляется через `labels` в values, поэтому их
подхватывает существующий `VMAgent scraper` (селектор по `release=monitoring`,
`serviceScrapeNamespaceSelector: {}`), а оператор VictoriaMetrics конвертирует
их в `VMServiceScrape`. Свои ServiceMonitor'ы в `k8s/monitoring/` не пишем —
не дублируем чарт и не ломаем обновление Cilium.

`jobLabel: k8s-app` для Hubble metrics даёт стабильный `job="hubble"` (Service
`hubble-metrics` имеет метку `k8s-app: hubble`); алерты по доступности строятся
по метке `service` (`hubble-metrics`/`hubble-relay-metrics`) и `namespace`,
чтобы не зависеть от `jobLabel` relay.

### D3. Правила алертов — отдельный PrometheusRule `hubble-alerts`

Новый файл `k8s/monitoring/hubble-alerts.yaml`: `PrometheusRule`
`monitoring/hubble-alerts` с меткой `release: monitoring` (его выбирает
существующий `VMAlert ruler`), группа `hubble.rules`, все алерты
`severity: warning` (не критичные, доставляются в Telegram через существующий
receiver `alerts` и `group_by: [namespace]`), метка `component: hubble`:

| Alert | Выражение | For | Смысл |
| --- | --- | --- | --- |
| `HubbleMetricsAbsent` | `absent(up{namespace="kube-system",service="hubble-metrics"})` | 15m | ServiceMonitor/цели Hubble metrics пропали |
| `HubbleMetricsTargetDown` | `up{namespace="kube-system",service=~"hubble-metrics\|hubble-relay-metrics"} == 0` | 10m | агент или relay не отдаёт метрики |
| `HubbleDNSFailureRateHigh` | `sum(rate(hubble_dns_responses_total{rcode=~"SERVFAIL\|REFUSED"}[5m])) / clamp_min(sum(rate(hubble_dns_responses_total[5m])), 0.001) > 0.2` | 10m | >20% ответов DNS — SERVFAIL/REFUSED |
| `HubbleDropRateHigh` | `sum by (node, reason) (rate(hubble_drop_total{reason!="POLICY_DENIED"}[5m])) > 5` | 10m | >5 дропов/с на ноду/причину вне намеренных policy-дропов |
| `HubbleHTTP5xxRateHigh` | `sum(rate(hubble_http_responses_total{status=~"5.."}[5m])) / clamp_min(sum(rate(hubble_http_responses_total[5m])), 0.001) > 0.2` | 10m | >20% HTTP-ответов — 5xx |

Пороги — стартовые для лаборатории (низкий трафик): `POLICY_DENIED` исключён,
чтобы network policy не шумели; `NXDOMAIN` не считается отказом (нормальный ответ);
порог 5/с и 20% выбраны с запасом против единичных ретраев. Уточнение порогов по
факту — правка выражений в том же файле без изменения спек.

Альтернатива «алертить каждый дроп» отклонена: в кластере регулярно есть
ожидаемые дропы (policy, рестарты) — будут ложные срабатывания.

### D4. LAN-вход Hubble UI — на общем Gateway `.212` через ReferenceGrant

В `k8s/monitoring/monitoring-gateway.yaml` добавляются:

- listener `http-hubble` (HTTP/80, `hostname: hubble.homelab.lan`,
  `allowedRoutes.from: Same`);
- listener `https-hubble` (HTTPS/443, `hostname: hubble.homelab.lan`,
  `tls.mode: Terminate`, `certificateRefs: [hubble-tls]`, `allowedRoutes.from:
  Same`).

Новый файл `k8s/monitoring/hubble-ui-route.yaml` (оба ресурса в одном манифесте):

- `HTTPRoute monitoring/hubble-http-redirect` (parent `http-hubble`,
  `RequestRedirect → https 301`);
- `HTTPRoute monitoring/hubble` (parent `https-hubble`, `PathPrefix /` →
  `backendRefs: Service hubble-ui, namespace: kube-system, port 80`);
- `ReferenceGrant kube-system/hubble-ui-monitoring`: `from` HTTPRoute в
  `monitoring`, `to` Service `hubble-ui` (минимальное разрешение, как
  `referencegrant-keycloak.yaml`).

Почему HTTPRoute в `monitoring`, а не в `kube-system`: все маршруты мониторинга
живут в одном namespace и одном манифесте; cross-ns решается ReferenceGrant'ом,
паттерн уже проверен на Keycloak. Почему не менять `allowedRoutes` на `All`:
избыточные права для чужих namespace.

Почему `hubble-ui` не публикуется в WAN: UI показывает L3–L7-потоки и не имеет
аутентификации; доступ только из LAN (как Grafana/Alertmanager), MikroTik
dst-nat на `.212` не добавляется.

Сертификат: `k8s/monitoring/tls/issue-cert.sh hubble.homelab.lan` (скрипт уже
параметризован DNS-именем, каталог ключей `~/.homelab-ca/hubble/`), Secret
`monitoring/hubble-tls` создаётся оператором вручную
(`kubectl -n monitoring create secret tls hubble-tls ... --dry-run=client -o yaml
| kubectl apply -f -`).

DNS: `mikrotik/dns-static-hubble.rsc` по образцу `dns-static-grafana.rsc`
(SETTINGS, sanity-проверки, create-if-missing, `:put`-отчёт).

### D5. Дашборды Hubble — ConfigMap'ы чарта в `monitoring`

`hubble.metrics.dashboards.enabled: true` + `namespace: monitoring` создаёт
ConfigMap'ы `hubble-dashboard`, `hubble-dns-namespace`,
`hubble-l7-http-metrics-by-workload`, `hubble-network-overview-namespace` с
меткой `grafana_dashboard=1` (дефолт чарта); sidecar Grafana уже ищет эту метку
во всех namespace (`searchNamespace: ALL`). Отдельные манифесты дашбордов не
нужны.

### D7. L7 DNS-видимость для метрики `dns` — `CiliumClusterwideNetworkPolicy` `dns-visibility`

В ходе проверки 2.4 выяснилось: плагин `dns` в `hubble.metrics.enabled`
настроен (в логе cilium-agent `Configured metrics plugin name=dns status=query,ignoreAAAA`),
но `hubble_dns_queries_total`/`hubble_dns_responses_total` не эмитятся без
L7-видимости DNS (документация Cilium: «L7 metrics … are only emitted for pods
that enable Layer 7 Protocol Visibility»; для DNS — L7-правило
`rules: dns: matchPattern "*"` в CiliumNetworkPolicy). Без этого метрика DNS
и алерт `HubbleDNSFailureRateHigh` были бы мёртвыми.

Решение: `k8s/cilium/dns-visibility-policy.yaml` —
`CiliumClusterwideNetworkPolicy` `dns-visibility` с `endpointSelector: {}`,
`enableDefaultDeny: {ingress: false, egress: false}` и egress-правилом
`toEndpoints` (`k8s:io.kubernetes.pod.namespace=kube-system`,
`k8s:k8s-app=kube-dns`), `toPorts` 53/UDP+TCP, `rules: dns: matchPattern "*"`.
`enableDefaultDeny: false` гарантирует, что политика **не ограничивает**
доступ (никакого default-deny не включает, остальной трафик идёт как раньше,
существующие политики вроде `keycloak-admin-private-only` действуют
независимо). DNS-трафик всех подов к CoreDNS проходит через L7-прокси Cilium,
даёт метрики `hubble_dns_*` и видимость DNS-потоков в Hubble UI.

Альтернативы: (а) per-namespace политика — не покрывает кластер, DNS-алерт
показывал бы только один namespace; (б) убрать DNS-метрику/алерт — терять
DNS-отказы в алертинге; (в) policy с default-deny — ограничила бы доступ без
согласования (запрещено правилами). Риск: DNS-трафик идёт через L7-прокси
(небольшой overhead cilium-agent) — для лаборатории приемлемо; проверяется
`getent`/`nslookup` из подов и наличием метрик.

### D6. Документация и пины

- `k8s/cilium/README.md`: Hubble в «Файлах», установка/проверка (relay/ui/metrics,
  mTLS-секреты, ServiceMonitor'ы), «Удаление» (отключение блока `hubble`).
- `k8s/monitoring/README.md`: файлы `hubble-alerts.yaml`, `hubble-ui-route.yaml`,
  `monitoring-gateway.yaml` (новые listener'ы), `tls/issue-cert.sh` (пример для
  `hubble.homelab.lan`), схема (Hubble → VMAgent → VMAlert → Alertmanager),
  проверка UI/метрик/алертов, удаление.
- `docs/plan.md`: «Текущее состояние»/LB-IP `.212` — Hubble UI на `.212`,
  фаза 7 — Hubble включён.
- `docs/versions.md`: строки пинов трёх образов Hubble + журнал проверки.
- `images/common/images.list`: три образа Hubble с тегом и digest (секция
  Cilium 1.20.5).

## Risks / Trade-offs

- [Новые образы не доставлены в закрытый контур] → поды Hubble уйдут в
  `ImagePullBackOff`. Митигация: до `helm upgrade` добавить образы в
  `images/common/images.list` и загрузить их на все ноды (`ctr images import`
  или приватный registry), проверить `ctr -n k8s.io images ls | rg hubble-` на
  каждой ноде; в README — явный шаг и проверка.
- [Нагрузка метрик Hubble на cilium-agent] → включение `dns/drop/tcp/flow/http`
  повышает CPU/память агента; текущие limits `500m/512Mi` могут оказаться
  тесными. Митигация: после включения замерить `kubectl -n kube-system top pod -l
  k8s-app=cilium` и `cilium-dbg status`; при троттлинге/OOM поднять requests/limits
  агента в values (фиксируется в README/design при apply). На `nuc3` новых подов
  нет — relay/ui закреплены на `nuc1`/`nuc2` (`nodeAffinity`), PVC не создаются.
- [Helm upgrade Cilium перезапускает cilium-agent на всех нодах] → DaemonSet
  RollingUpdate по одной ноде; etcd-кворум 2/3 не страдает, но во время рестарта
  агента сеть пода на этой ноде кратковременно прерывается. Митигация: применять
  в спокойное окно, не запускать параллельно другие изменения Cilium, проверить
  `cilium status --wait` и `kubectl -n kube-system rollout status ds/cilium`.
- [Сертификаты Hubble mTLS не ротируются автоматически] → `method: helm`
  переиспользует секреты через `lookup`, срок 365 дней. Митигация: зафиксировать
  в README процедуру перевыпуска (удалить Secret `hubble-server-certs` /
  `hubble-relay-client-certs` в `kube-system` и повторить `helm upgrade`,
  агенты/relay перезапустятся). Полная ротация — отдельный change (cert-manager
  или cronJob) — вне области.
- [Hubble UI без аутентификации показывает метаданные потоков] → вход только из
  LAN через Gateway `.212`, WAN закрыт (dst-nat отсутствует), как у
  Grafana/Alertmanager. Митигация: не публиковать `.212` в WAN, проверить
  отсутствие правил dst-nat.
- [Ложные срабатывания алертов дропов/DNS/5xx] → пороги стартовые, `POLICY_DENIED`
  исключён; при шуме корректируются выражения в `hubble-alerts.yaml`. Алерты
  `warning` и не блокируют работу; проверка «в штатной работе алертов Hubble нет»
  входит в приёмку.
- [Общий LB-IP `.212` для Grafana/Alertmanager/Hubble UI] → ошибка Envoy/сертификата
  задевает все три входа; маршрутизация по Host/SNI изолирует сервисы, новый
  listener не меняет существующие. Альтернатива — новый LB-IP — отклонена, чтобы
  не плодить адреса в пуле.
- [TopoLVM] → новых PVC нет (relay/ui stateless, Hubble metrics в памяти
  агентов), риск потери тома не затрагивается.
- [Кворум etcd] → control-plane поды не перезапускаются напрямую; меняется только
  DaemonSet cilium-agent (по одной ноде) и добавляются поды в `kube-system` на
  `nuc1`/`nuc2`.

## Migration Plan

Порядок применения (все шаги идемпотентны):

1. **Образы**: добавить три образа Hubble в `images/common/images.list`,
   доставить на все три ноды (`ctr -n k8s.io images import` из офлайн-архива или
   через приватный registry `192.168.88.210:5000`), проверить
   `ctr -n k8s.io images ls -q | rg hubble-` на каждой ноде.
2. **Cilium**: обновить `k8s/cilium/values.yaml` (блок `hubble`, см. D1),
   выполнить `helm upgrade --install cilium cilium/cilium --version 1.20.5
   --namespace kube-system -f k8s/cilium/values.yaml` (в закрытом контуре —
   `/opt/offline/charts/cilium-1.20.5.tgz`), дождаться
   `kubectl -n kube-system rollout status ds/cilium` и
   `kubectl -n kube-system rollout status deploy/hubble-relay deploy/hubble-ui`,
   проверить `cilium status --wait` (Hubble: OK).
3. **Метрики**: проверить ServiceMonitor'ы `kube-system/hubble`,
   `hubble-relay` с меткой `release=monitoring` и `VMServiceScrape`, цели
   `up=1` в vmselect, наличие `hubble_dns_queries_total`,
   `hubble_flows_processed_total`, `hubble_drop_total`.
4. **Алерты**: применить `kubectl apply -f k8s/monitoring/hubble-alerts.yaml`,
   дождаться загрузки группы `hubble.rules` в VMAlert (`/api/v1/rules`), проверить
   отсутствие активных алертов Hubble; прогнать тестовое правило
   `HubblePipelineTest` (`expr: sum(hubble_flows_processed_total) * 0 + 1`) →
   Alertmanager + Telegram, удалить тестовое правило.
5. **LAN-вход**: выпустить сертификат
   `k8s/monitoring/tls/issue-cert.sh hubble.homelab.lan`, создать Secret
   `monitoring/hubble-tls` (через `--dry-run=client -o yaml | kubectl apply -f -`),
   применить `kubectl apply -f k8s/monitoring/monitoring-gateway.yaml` и
   `kubectl apply -f k8s/monitoring/hubble-ui-route.yaml`, импортировать
   `mikrotik/dns-static-hubble.rsc`, проверить `https://hubble.homelab.lan` из
   LAN (`200`, `homelab-ca`), редирект `301`, DNS `192.168.88.212`.
6. **Дашборды**: проверить 4 ConfigMap'а `hubble-*` с `grafana_dashboard=1` в
   `monitoring` и их наличие в Grafana API.
7. **Документация**: обновить README, `docs/plan.md`, `docs/versions.md`.

Откат (в обратном порядке):

1. `kubectl delete -f k8s/monitoring/hubble-alerts.yaml` — правила и алерты
   Hubble удаляются (тестовое правило удалить, если осталось).
2. `kubectl delete -f k8s/monitoring/hubble-ui-route.yaml`; вернуть
   `k8s/monitoring/monitoring-gateway.yaml` к версии без listener'ов
   `http-hubble`/`https-hubble` (`git checkout <база> --
   k8s/monitoring/monitoring-gateway.yaml` и `kubectl apply -f ...`) — `.212`
   продолжает обслуживать Grafana/Alertmanager.
3. Удалить A-запись `hubble.homelab.lan` на MikroTik
   (`/ip/dns/static/remove [find name="hubble.homelab.lan"]`), удалить Secret
   `monitoring/hubble-tls` и ключи `~/.homelab-ca/hubble/` (по желанию).
4. Вернуть `k8s/cilium/values.yaml` к состоянию без блока `hubble` (или с
   `hubble.relay.enabled: false`, `hubble.ui.enabled: false`,
   `hubble.metrics.enabled: ~`) и выполнить `helm upgrade --install cilium ...`;
   поды `hubble-relay`/`hubble-ui`, Service'ы и ServiceMonitor'ы Hubble удалятся,
   метрики Hubble перестанут собираться. Остаются: образы в containerd на нодах,
   секреты `kube-system/hubble-*-certs` (удалить вручную:
   `kubectl -n kube-system delete secret hubble-server-certs
   hubble-relay-client-certs hubble-relay-server-certs
   hubble-ui-client-certs hubble-metrics-server-certs --ignore-not-found`), при необходимости —
   `VMServiceScrape`/`VMRule`, созданные оператором (удаляются сборщиком мусора
   после исчезновения исходных объектов; проверить
   `kubectl get vmservicescrapes,vmrules -A | rg hubble`).

## Проверка принципов проекта

| Гейт (.clinerules/SDD.md) | Статус |
| --- | --- |
| Идемпотентность | да: `helm upgrade --install`, `kubectl apply`, `create-if-missing` в `.rsc`, секрет через `--dry-run=client -o yaml | kubectl apply -f -` |
| Секреты вне git | да: mTLS-секреты генерирует Helm-чарт Cilium в кластере, TLS-ключи — в `~/.homelab-ca/hubble`, в git только скрипт и команды |
| Пины версий | да: три образа Hubble с тегом и digest из чарта Cilium 1.20.5, без `latest`; источник — локальный `cilium-1.20.5.tgz` |
| Закрытый контур | да: чарт Cilium 1.20.5 уже офлайн, три образа добавляются в `images/common/images.list` и доставляются до включения relay/UI |
| IP-план | да: новый LB-IP не занимается, используется `.212` из пула `.200–240`; новый hostname `hubble.homelab.lan` → `.212` |
| Ёмкость nuc3 | ок: relay ×2 и UI ×1 закреплены на `nuc1`/`nuc2`, PVC не создаются |
| Кворум etcd | ок: control-plane не перезапускается; cilium-agent обновляется DaemonSet'ом по одной ноде |
| Откат | да: удаление правил/маршрутов/listener'ов/DNS + `helm upgrade` без Hubble; остатки (образы, секреты) перечислены и удаляются |
| Документация | да: README Cilium и monitoring, `docs/plan.md`, `docs/versions.md`, `images/common/images.list` |

## Open Questions

Нет: пороги алертов могут уточняться по факту эксплуатации без изменения спек
(правка выражений в `hubble-alerts.yaml`), а способ ротации mTLS-сертификатов
Hubble (cert-manager/cronJob) осознанно вынесен за рамки этого change.

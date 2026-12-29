# Proposal: Grafana Operator — Grafana, datasource'ы и дашборды через CRD

## Why

Сейчас Grafana (`13.4.0-distroless`) целиком приходит из сабчарта
`kube-prometheus-stack` 96.8.1, а её содержимое доставляется четырьмя
разными способами:

- экземпляр, PVC, SSO (`grafana.ini`), datasource'ы — Helm-values
  `k8s/monitoring/kube-prometheus-stack-values.yaml`;
- 28 штатных дашбордов чарта + 4 дашборда Hubble — ConfigMap'ы с меткой
  `grafana_dashboard=1`, которые находит sidecar Grafana (`k8s-sidecar`);
- дашборд raspisatr — такой же ConfigMap, но в namespace `dev-raspisatr`
  (`k8s/raspisatr/monitoring.yaml`), плюс не описанный в git CM
  `raspisatr-webui-dashboard`;
- три кастомных дашборда (BGP, сеть NUC8, железо NUC8) вообще вне Kubernetes:
  `k8s/monitoring/import-dashboard.sh` и `k8s/hw-monitoring/import-dashboard.sh`
  импортируют `*-dashboard.json` через `POST /api/dashboards/db` под
  break-glass admin-паролем и port-forward.

Последствия: состояние Grafana не проверяется `kubectl diff` (sidecar и
импорт-скрипты — императив), дашборды не видны GitOps-контуру Argo CD,
ручные правки в UI молча расходятся с git, импорт требует admin-пароль и
ручной запуск после каждого изменения JSON, а при смене Grafana-чарта или
выключении sidecar'а дашборды пропадают без ошибки.

Grafana Operator (`grafana/grafana-operator`, чарт 5.26.0) даёт CRD
`Grafana`, `GrafanaDatasource`, `GrafanaDashboard`, `GrafanaFolder`: экземпляр
Grafana и всё его содержимое становятся декларативными объектами Kubernetes.
`kube-prometheus-stack` 96.8.1 уже умеет рендерить `GrafanaDashboard` и
`GrafanaDatasource` вместо ConfigMap (`grafana.forceDeployDashboards`,
`grafana.forceDeployDatasources`, `grafana.operator.*`), а в Grafana 13+
оператор 5.26.0 совместим по провижинингу плагинов и API.

## What Changes

- **Новый компонент**: Helm-релиз `grafana-operator` (чарт
  `grafana/grafana-operator` 5.26.0) в namespace `monitoring`, CRD
  `grafana.integreatly.org/v1beta1`; добавлен в офлайн-поставку (чарт, образ
  оператора по дайджесту) и в пины `docs/versions.md`.
- **Экземпляр Grafana** переезжает с сабчарта `kube-prometheus-stack` на
  `Grafana` CR `grafana`: тот же образ `13.4.0-distroless` по дайджесту, тот же
  PVC 1Gi `topolvm-thin-retain` на `nuc2`, те же requests 100m/256Mi, тот же
  вход (Keycloak OIDC с секретом `grafana-oauth` и CA `grafana-oauth-ca`,
  break-glass admin), LAN- и публичный вход через Gateway без изменений.
- **Datasource'ы** (`prometheus` → VMSelect, `loki`, `tempo`) становятся
  `GrafanaDatasource` CR с прежними uid и URL; datasource Alertmanager
  отключается (плагина alertmanager в Grafana 13 нет — сейчас он в состоянии
  `Plugin unavailable`).
- **Дашборды** переходят на `GrafanaDashboard` CR: 28 штатных — рендерит
  `kube-prometheus-stack` (`configMapRef` на свои ConfigMap), 4 Hubble —
  `configMapRef` на ConfigMap'ы чарта `cilium`, кастомные (BGP, сеть, железо,
  raspisatr) — CR с JSON внутри. `import-dashboard.sh` и `*-dashboard.json`
  удаляются, метка `grafana_dashboard=1` больше ничего не доставляет.
- **`kube-prometheus-stack`**: `grafana.enabled: false` (свой экземпляр Grafana,
  sidecar'ы и ConfigMap'ы datasource'ов больше не рендерятся), включены
  `grafana.forceDeployDashboards`, `grafana.forceDeployDatasources` и
  `grafana.operator.*`; блоки `grafana.admin/persistence/resources/nodeSelector/
  grafana.ini/envFromSecret/extraConfigmapMounts` из values переносятся в
  `Grafana` CR.
- **Маршруты**: HTTPRoute `grafana` (LAN) и `grafana-external` (публичный)
  переводятся на Service оператора `grafana-service:3000`.
- **Argo CD**: новый Application `grafana` управляет `Grafana` CR и
  кастомными дашбордами из репозитория (синхронизация ручная, как у всех).

## Capabilities

### New Capabilities

<!-- нет: оператор и CRD — реализация существующих capability -->

### Modified Capabilities

- `observability/centralized-telemetry`: экземпляр Grafana, datasource'ы и
  дашборды (включая Hubble) управляются Grafana Operator через CRD; пины и
  офлайн-поставка оператора.
- `access/grafana-sso`: конфигурация OIDC и break-glass администратор живут в
  `Grafana` CR / ConfigMap `grafana-ini` / Secret `grafana-admin-credentials`
  вместо ConfigMap и Secret'а сабчарта (поведение входа не меняется).

## Impact

- затрагиваемые пути репозитория:
  `k8s/monitoring/grafana.yaml`, `k8s/monitoring/grafana-dashboards/*.yaml`,
  `k8s/monitoring/grafana-operator-values.yaml`,
  `k8s/monitoring/kube-prometheus-stack-values.yaml`,
  `k8s/monitoring/monitoring-gateway.yaml`,
  `k8s/monitoring/grafana-external-route.yaml`,
  `k8s/monitoring/import-dashboard.sh` (удаляется),
  `k8s/hw-monitoring/import-dashboard.sh` и `hw-dashboard.json` (удаляются),
  `k8s/raspisatr/monitoring.yaml` (дашборд переезжает в CR),
  `apps/grafana/application.yaml` (новый Argo CD Application),
  `images/common/images.list`, `images/onprem/build.sh`,
  `images/cloud/scripts/05-assets.sh`, `docs/plan.md`, `docs/versions.md`,
  README компонентов.
- внешние эффекты: DNS (`grafana.homelab.lan`, `grafana.homelab.rupreht.ru`),
  LB-IP `192.168.88.212`/`192.168.88.214`, TLS-секреты и порты не меняются;
  меняется только backend Service Grafana (`grafana:80` → `grafana-service:3000`).
  Grafana недоступна на несколько секунд, пока оператор поднимает новый
  Deployment; метрики, алерты, VMAlert/Alertmanager и доставка в Telegram не
  затрагиваются.
- доступ: не ограничивается — OIDC, break-glass admin, LAN- и публичный вход,
  политика `keycloak-admin-private-only` на `/admin*` сохраняются.

## Вне области

- Grafana-managed alerting (правила, contact points, notification policies,
  silences через CRD) — алерты остаются в VMAlert/Alertmanager.
- Обновление образа Grafana (остаётся `13.4.0-distroless` по текущему
  дайджесту) и переход на Grafana 13.x новее.
- Перенос данных старого PVC `storage-grafana-0` (история дашбордов, звёздочки,
  API-ключи): новый экземпляр стартует с чистого PVC `grafana-pvc`, а
  пользователи пересоздаются при входе через Keycloak; старый PVC не удаляется.
- Grafana plugins, Tempo/Loki/VictoriaMetrics, состав дашбордов и их JSON
  (переносится as is, панели не переписываются).
- Кластерная (не namespace-) область работы оператора: он остаётся в
  `monitoring`, кросс-неймспейсных CR нет.
- Замена Grafana на внешний/облачный инстанс (`Grafana.spec.external`).

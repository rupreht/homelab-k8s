# Proposal: Grafana Operator — Grafana, datasource'ы и дашборды через CRD

## Why

Сейчас Grafana (`13.4.0-distroless`) целиком приходит из сабчарта
`kube-prometheus-stack` 96.8.1, а её содержимое доставляется четырьмя
разными способами:

- экземпляр, PVC, SSO (`grafana.ini`), datasource'ы — Helm-values
  `k8s/monitoring/kube-prometheus-stack-values.yaml`;
- 28 штатных дашбордов чарта + 4 дашборда Hubble — ConfigMap'ы с меткой
  `grafana_dashboard=1`, которые находит sidecar Grafana (`k8s-sidecar`);
- дашборды `dev-raspisatr` (CM `raspisatr-dashboard` и
  `raspisatr-webui-dashboard` с той же меткой `grafana_dashboard=1`) — они
  раскатываются Argo CD-приложением `raspisatr` из **другого** репозитория
  (`git@lab.zaar.be:thefish/raspisatr.git`, путь `deploy/k8s`), а не из этого;
  каталог `k8s/raspisatr/` здесь — устаревший слепок, живым стендом он не
  управляет;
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

Отдельное следствие: sidecar'а Grafana больше нет, поэтому доставка по метке
`grafana_dashboard=1` из **чужих** namespace (`dev-raspisatr`, репозиторий
raspisatr) тоже перестаёт работать. Оператор поэтому смотрит два namespace
(`monitoring` и `dev-raspisatr`), а дашборды raspisatr переводятся на
`GrafanaDashboard` CR в своём namespace (`allowCrossNamespaceImport: true`) —
отдельным изменением в репозитории raspisatr.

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
  `configMapRef` на ConfigMap'ы чарта `cilium`, кастомные (BGP, сеть, железо) —
  CR с JSON внутри. `import-dashboard.sh` и `*-dashboard.json` удаляются, метка
  `grafana_dashboard=1` больше ничего не доставляет. Дашборды из
  `dev-raspisatr` остаются в своём репозитории и переводятся на
  `GrafanaDashboard` CR там (оператор видит этот namespace).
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
  дашборды (включая Hubble и дашборды из `dev-raspisatr`) управляются Grafana
  Operator через CRD; пины и офлайн-поставка оператора.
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
- кросс-репозиторная зависимость: отключение sidecar'а Grafana перестаёт
  доставлять дашборды из `dev-raspisatr` (`grafana_dashboard=1`), поэтому до
  перевода дашбордов raspisatr на `GrafanaDashboard` CR в репозитории
  raspisatr (отдельный PR там) два дашборда raspisatr в Grafana пропадают;
  оператор настраивается на оба namespace заранее, чтобы миграция там была
  без простоя; старый экземпляр Grafana с sidecar'ом (и его PVC
  `storage-grafana-0`) при этом сохраняются до подтверждения.
- доступ: не ограничивается — OIDC, break-glass admin, LAN- и публичный вход,
  политика `keycloak-admin-private-only` на `/admin*` сохраняются.

## Вне области

- Манифесты `dev-raspisatr` (включая его дашборды): они живут в репозитории
  raspisatr (`deploy/k8s`), перевод его дашбордов на `GrafanaDashboard` CR —
  отдельное изменение там; в этом репозитории — только настройка оператора под
  этот namespace и проверка результата.
- Чистка устаревшего слепка `k8s/raspisatr/` и
  `apps/raspisatr/application.yaml` в этом репозитории (живой Argo CD
  Application `raspisatr` смотрит в репозиторий raspisatr) — отдельная задача,
  вне change.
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

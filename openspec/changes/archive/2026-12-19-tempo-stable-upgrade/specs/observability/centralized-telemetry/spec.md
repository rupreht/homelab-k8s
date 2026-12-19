# Spec Delta

## ADDED Requirements

### Requirement: Tempo 3.x из стабильного чарта grafana-community

Релиз `tempo` в namespace `monitoring` SHALL быть установлен из стабильного
чарта `grafana-community/tempo` 3.2.2 (app 3.1.2) с образом
`grafana/tempo:3.1.2` по дайджесту, локальным PVC 10Gi на `nuc3` и retention
168h (в `backend_worker` и `backend_scheduler`); удалённые в Tempo 3.0
параметры (`memBallastSizeMbs`, `compactor`, `ingester`) MUST NOT
использоваться.

#### Scenario: Релиз Tempo обновлён до Tempo 3.1.2

- **WHEN** выполняют `helm -n monitoring list | rg tempo` и `kubectl -n monitoring get sts tempo -o jsonpath='{.spec.template.spec.containers[0].image}'`
- **THEN** в выводе `helm list` чарт `tempo-3.2.2` со статусом `deployed` и app версией `3.1.2`, а образ контейнера — `docker.io/grafana/tempo:3.1.2`

#### Scenario: Tempo готов и читает штатные эндпоинты

- **WHEN** выполняют `kubectl -n monitoring get pod tempo-0 -o jsonpath='{.status.phase}'`, затем `kubectl -n monitoring port-forward svc/tempo 3200:3200` и `curl -s localhost:3200/ready`
- **THEN** под в статусе `Running` (`1/1`), `/ready` возвращает `ready`, а Service `tempo` — `ClusterIP` с портами `3200` и `4317`

#### Scenario: Retention 168h применяется и воркером, и планировщиком

- **WHEN** выполняют `kubectl -n monitoring get cm tempo -o jsonpath='{.data.tempo\.yaml}' | rg -n 'block_retention'` и `helm -n monitoring get values tempo | rg -n 'memBallastSizeMbs'`
- **THEN** в конфигурации две строки `block_retention: 168h` (в `backend_worker` и `backend_scheduler`), а `memBallastSizeMbs` в values релиза отсутствует

#### Scenario: История трейсов сохраняется после обновления

- **WHEN** до обновления фиксируют существующий `trace_id` (или проверяют блоки в `/var/tempo/traces/single-tenant`) и после обновления выполняют `kubectl -n monitoring exec tempo-0 -- ls /var/tempo/traces/single-tenant` и запрос `curl -s -o /dev/null -w '%{http_code}' localhost:3200/api/traces/<trace_id>`
- **THEN** PVC `storage-tempo-0` остаётся `Bound` и смонтирован в под, каталог блоков на месте, а API возвращает `200` (или для старых блоков — успешный поиск по TraceQL/тегам), новые трейсы через `otel-gateway` (OTLP :4317) доходят до Tempo

### Requirement: Пины и офлайн-поставка Tempo 3.1.2

Версии Tempo SHALL быть закреплены без `latest`: чарт `grafana-community/tempo`
3.2.2 в `docs/versions.md` и офлайн-наборе (`tempo-3.2.2.tgz` в `images/`),
образ `grafana/tempo:3.1.2@sha256:...` в `images/common/images.list`, команды
установки — в README и values компонента.

#### Scenario: Пины и офлайн-набор согласованы

- **WHEN** выполняют `rg -n 'grafana-community/tempo|tempo-3\.2\.2\.tgz|grafana/tempo:3\.1\.2@sha256:' docs/versions.md k8s/monitoring images/onprem/build.sh images/cloud/build.sh images/cloud/scripts/05-assets.sh images/common/images.list`
- **THEN** во всех перечисленных файлах встречается версия 3.2.2/3.1.2, имя чарта `tempo-3.2.2.tgz` и образ с дайджестом; строки `grafana/tempo` 1.24.4 / `tempo:2.9.0` отсутствуют, `:(latest)` не используется

#### Scenario: Чарт доступен в закрытом контуре по новому пути

- **WHEN** проверяют `curl -sSI -L https://github.com/grafana-community/helm-charts/releases/download/tempo-3.2.2/tempo-3.2.2.tgz | rg 'HTTP/'` и наличие `tempo-3.2.2.tgz` в списках `images/onprem/build.sh` и `images/cloud/scripts/05-assets.sh`
- **THEN** URL отдаёт `200`, а оба скрипта сборки скачивают и кладут в `/opt/offline/charts/` файл `tempo-3.2.2.tgz`

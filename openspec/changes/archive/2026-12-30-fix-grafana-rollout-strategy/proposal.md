# Proposal: выкат Grafana без второго пода — стратегия Recreate

## Why

Grafana 13.4 хранит состояние (пользователи, сессии, настройки, поисковый
индекс `/var/lib/grafana`) в локальном SQLite на PVC `grafana-pvc`
(`ReadWriteOnce`, `topolvm-thin-retain`). Состояние допускает только одного
писателя: второй процесс Grafana на том же томе падает с
`index is locked by another process` (bleve-индекс) и в принципе рискует
повредить SQLite.

`Grafana` CR `monitoring/grafana` не задаёт стратегию Deployment, поэтому
оператор создаёт `grafana-deployment` со стратегией по умолчанию
`RollingUpdate` (`maxSurge: 25%`). Любое изменение шаблона пода (например,
новая env-переменная после обновления оператора v5.26: `GF_INSTALL_PLUGINS` →
`GF_PLUGINS_PREINSTALL_SYNC`) поднимает второй под на том же PVC: новый под
уходит в `CrashLoopBackOff`, rollout зависает в `ProgressDeadlineExceeded`,
в кластере остаются два пода (`replicas: 2`, готов только старый). Ручных
действий для выхода из этого состояния нет — нужна правка стратегии.

## What Changes

- `Grafana` CR `monitoring/grafana` (`k8s/monitoring/grafana.yaml`): задать
  `spec.deployment.spec.strategy.type: Recreate` — при обновлении старый под
  сначала останавливается (освобождает SQLite и индекс), затем стартует новый.
- Документация: `k8s/monitoring/README.md` (строка `grafana.yaml`) и
  `docs/plan.md` (раздел Grafana под оператором) — описание стратегии и её
  причины, команды проверки.
- Устранение текущего зависшего выката на живом кластере: применение CR и
  проверка, что остался один готовый под Grafana.

## Capabilities

### New Capabilities

<!-- нет -->

### Modified Capabilities

- `observability/centralized-telemetry`: требование к экземпляру Grafana —
  Deployment обновляется по стратегии `Recreate`, одновременно работает не
  более одного пода (single-writer SQLite на PVC).

## Impact

- затрагиваемые пути репозитория: `k8s/monitoring/grafana.yaml`,
  `k8s/monitoring/README.md`, `docs/plan.md`.
- внешние эффекты: применение CR перекатывает Grafana (короткая недоступность
  UI `grafana.homelab.lan`/`grafana.homelab.rupreht.ru` на время пересоздания
  пода — десятки секунд); PVC `grafana-pvc`, пользователи, OIDC-настройки и
  дашборды сохраняются; другие компоненты не затрагиваются. На будущих
  обновлениях Grafana каждое изменение шаблона пода идёт через короткий
  перерыв в доступности UI вместо зависшего rollout.

## Вне области

- Перевод БД Grafana на внешний PostgreSQL и HA (две реплики за балансировщиком)
  — отдельное изменение, не требуется для устранения зависшего выката.
- Grafana Git Sync и любые изменения доставки дашбордов (дашборды и так
  декларативны через `GrafanaDashboard` CR).
- Изменение образа Grafana, оператора, PVC и сетевых маршрутов.

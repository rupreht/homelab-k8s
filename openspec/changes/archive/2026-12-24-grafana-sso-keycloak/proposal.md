# Proposal

## Why

Grafana (`https://grafana.homelab.lan`) сейчас доступна только по локальной
учётной записи администратора из Secret'а `grafana-admin`: общей учётки нет,
персонального входа и журнала «кто смотрел» нет. В лаборатории уже есть IdP
Keycloak (`https://sso.homelab.lan`, realm `homelab`), через который входят в
Kubernetes API и Argo CD; Grafana — последний пользовательский интерфейс
наблюдаемости без SSO. Нужно пустить в Grafana пользователей Keycloak с
ролями по группам IdP, сохранив локального администратора как аварийный вход.

## What Changes

- Вход в Grafana через Keycloak (OIDC, realm `homelab`, отдельный
  confidential-клиент `grafana`): роли Grafana определяются группами Keycloak —
  `k8s-admins` → Admin, новая группа `grafana-users` → Viewer; пользователь
  без этих групп получает отказ входа.
- Учётная запись Grafana создаётся автоматически при первом успешном входе из
  IdP (отдельного списка пользователей в Grafana не ведём); роль
  синхронизируется из групп при каждом входе.
- Клиентский секрет OIDC в git не попадает: Secret создаётся оператором,
  в репозитории — только имя Secret'а и идемпотентная команда создания.
- Доверие TLS IdP — по лабораторному CA `homelab-ca` (без отключения проверки
  сертификата).
- Выход из Grafana завершает и сессию Keycloak.
- Изменения в realm `homelab` (клиент `grafana`, группа `grafana-users`):
  импортируемый realm-файл + идемпотентные команды Admin REST для живого realm.
- Локальный администратор Grafana (`grafana-admin`) остаётся break-glass без
  изменений.
- Документация: README мониторинга и Keycloak, `docs/plan.md`,
  `docs/versions.md`.

## Capabilities

### New Capabilities

- `access/grafana-sso`: вход в Grafana по OIDC через Keycloak, маппинг групп
  Keycloak в роли Grafana, автосоздание учётной записи, запрет доступа без
  групп, воспроизводимость конфигурации (клиент, секрет вне git, CA), выход с
  завершением сессии IdP, сохранение break-glass администратора.

### Modified Capabilities

<!-- нет: требования observability/centralized-telemetry и access/developer-access
     не меняются -->

## Impact

- затрагиваемые пути репозитория: `k8s/monitoring/kube-prometheus-stack-values.yaml`
  (конфигурация Grafana), `k8s/monitoring/README.md`,
  `k8s/keycloak/realm-homelab.json`, `k8s/keycloak/README.md`, `docs/plan.md`,
  `docs/versions.md`; новый change `openspec/changes/grafana-sso-keycloak/`.
- внешние эффекты: Keycloak realm `homelab` — новый клиент `grafana` и группа
  `grafana-users`; в Grafana — новая схема входа; LB-IP, DNS, Gateway,
  TLS-сертификаты и порты не меняются (вход по-прежнему только из LAN через
  `monitoring-gateway` на `192.168.88.212`); новых образов, чартов и пинов нет
  (закрытый контур не затрагивается).
- доступ: локальный вход `grafana-admin` сохраняется (break-glass); доступ
  пользователей Keycloak — только через группы `k8s-admins`/`grafana-users`;
  правила доступа к другим сервисам и кластеру не меняются; в WAN ничего не
  публикуется.

## Вне области

- SSO для Alertmanager UI, Hubble UI и других интерфейсов — отдельные
  изменения.
- Замена локального администратора Grafana на полностью внешний IdP или
  отключение basic auth/локального входа.
- Синхронизация пользователей Grafana с Keycloak скриптом/расписанием и
  удаление учёток Grafana при удалении пользователя из Keycloak.
- Тонкая авторизация внутри Grafana (папки, дашборды, datasource-права по
  группам/командам) — остаются роли организации Admin/Viewer.
- Изменение версий Grafana, чарта `kube-prometheus-stack`, образа или
  офлайн-набора; изменения MikroTik, Gateway, LB-IP и сертификатов.

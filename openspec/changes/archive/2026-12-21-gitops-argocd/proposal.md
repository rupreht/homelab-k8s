# Proposal

## Why

Вся инфраструктура кластера применяется вручную: `kubectl apply -f k8s/<...>`
и `helm upgrade --install` по README компонентов. Состояние живого кластера
никуда не сверяется с репозиторием, поэтому на вопросы «что в кластере
разошлось с git», «кто и когда менял `VMCluster`/`Gateway`/`CNPG Cluster»,
«чем отличается живой `monitoring-gateway` от манифеста» ответа нет — только
ручное сравнение. Порядок применения там, где он важен, зашит в комментарии
манифестов, README и `design.md` прошлых change'ей; после пересборки ноды
подъём пост-bootstrap части снова превращается в ручной проход по README.

Каталог `apps/` зарезервирован под GitOps (`.clinerules/IaC.md`, §6:
«манифесты приложений — в `apps/`, источник истины — git») и пуст: новое
приложение некуда декларативно доставить — каждый раз ручной `kubectl apply`
мимо процесса SDD и мимо аудита.

Нужен GitOps-контур: git — источник истины для пост-bootstrap манифестов,
автоматический drift-детект (живой объект ≠ манифест → `OutOfSync`), единая
декларативная точка доставки будущих приложений, аудит «кто что менял» через
историю git и UI, доступ людей — через существующий IdP (Keycloak), а не по
общему паролю.

## What Changes

- Новый компонент `k8s/argocd/`: Argo CD в namespace `argocd`,
  урезанная комплектация (dex, notifications, redis-ha отключены,
  applicationSet-контроллер урезан по ресурсам — переключателя в чарте нет) —
  values, манифесты LAN-входа и алертов, README.
- Внешний вход только из LAN: `https://argocd.homelab.lan` на LB-IP
  `192.168.88.213` (свободный адрес пула `.200–240`) через Cilium
  Gateway + HTTPRoute, TLS от `homelab-ca`; HTTP `:80` → HTTPS 301; в WAN не
  публикуется (dst-nat на MikroTik не настраивается).
- Вход людей — OIDC через Keycloak: новый клиент `argocd` в realm `homelab`,
  группа `k8s-admins` → администратор Argo CD; локальный admin — только
  break-glass.
- Закрытый контур: образы Argo CD (`argoproj/argocd`, `redis`) — в приватный
  registry `192.168.88.210:5000` с теми же дайджестами и строки в
  `images/common/images.list`; чарт — в офлайн-набор узлов
  (`/opt/offline/charts/argo-cd-*.tgz`).
- GitOps-манифесты в `apps/`: AppProject `homelab` (ограничение источников и
  целевых namespace), root Application (app-of-apps), Applications для первой
  партии пост-bootstrap компонентов, уже описанных raw-YAML манифестами в
  `k8s/` (LAN-gateway'и и HTTPRoute'ы, CR VictoriaMetrics, Keycloak/CNPG,
  registry, правила алертов). Синхронизация — ручная: drift-детект работает,
  авто-исправление (automated/selfHeal/prune) — отдельным решением после
  пилота.
- Доступ Argo CD к приватному репозиторию — через Secret, создаваемый
  оператором вне git (токен с правом чтения содержимого).
- Наблюдаемость: метрики компонентов Argo CD собираются VMAgent'ом по
  существующему контракту `release=monitoring`, правило алерта на
  `OutOfSync`/`Unhealthy`.
- Новый DNS-имя: `argocd.homelab.lan` → `192.168.88.213` (скрипт MikroTik по
  шаблону `dns-static-*.rsc`).
- Новая capability `cluster/gitops-delivery` с каноническими требованиями;
  документация — README компонента, `docs/plan.md`, `docs/versions.md`.

## Capabilities

### New Capabilities

- `cluster/gitops-delivery`: GitOps-доставка пост-bootstrap манифестов из git
  (Argo CD): работа из закрытого контура (образы/чарт), LAN-вход с TLS и
  OIDC-аутентификацией через Keycloak, ограничение источников и целей
  (AppProject), обнаружение расхождений «живой объект ≠ git», безопасная
  политика синхронизации (без автоматического удаления/исправления),
  наблюдаемость самого контроллера и доставка приложений через `apps/`.

### Modified Capabilities

<!-- нет: существующие спеки не меняются -->

## Impact

- затрагиваемые пути репозитория:
  - `k8s/argocd/` — новый каталог: `values.yaml`, `argocd-gateway.yaml`,
    `argocd-alerts.yaml` (если алерты не в `k8s/monitoring/`), `README.md`;
  - `apps/` — AppProject, root Application и Applications пилотной партии
    (каталог до сих пор пуст);
  - `k8s/keycloak/realm-homelab.json` — клиент `argocd` и маппер групп;
  - `images/common/images.list`, `images/onprem/build.sh`,
    `images/cloud/scripts/05-assets.sh` — образы и чарт в закрытом контуре;
  - `mikrotik/dns-static-argocd.rsc` — A-запись `argocd.homelab.lan`;
  - `openspec/specs/cluster/gitops-delivery/spec.md` — через дельту-спеку
    change;
  - `docs/plan.md` (текущее состояние, IP-план: `.213`),
    `docs/versions.md` (пины Argo CD, чарт, дайджесты образов),
    `README.md` (строка компонента).
- внешние эффекты: новый LB-IP `192.168.88.213` и DNS-запись на MikroTik
  (только LAN, WAN не затрагивается); новый клиент `argocd` в Keycloak;
  новые репозитории образов в приватном registry `192.168.88.210:5000`;
  новый namespace `argocd` и поды в нём; исходящее HTTPS-соединение
  `repo-server` с `github.com` (подтверждено оператором, фиксируется как
  внешняя зависимость).
- ресурсы: 4 пода Argo CD (controller, repo-server, redis, server) на `nuc2`
  (наибольший запас: 8 CPU / 16 GiB, занято запросами ≈2 CPU / 2.8 GiB);
  PVC не требуются.

## Вне области

- Helm-релизы существующих компонентов (Cilium, TopoLVM, metrics-server,
  kube-prometheus-stack, Loki, Tempo, OpenTelemetry Operator,
  victoria-metrics-operator, CloudNativePG, Keycloak, cert-manager): остаются на
  `helm upgrade --install`; доставка сторонних чартов для Argo CD в закрытом
  контуре (вендоринг в git или OCI в приватном registry) — отдельный change.
- Bootstrap-слой и всё, что применяется до готового API-сервера:
  `k8s/kube-vip`, `k8s/priority-classes`, `k8s/access` (audit/authentication/
  RBAC), `k8s/private-network`, `images/`, `mikrotik/*.rsc` (кроме новой
  A-записи) — вне Argo CD.
- CR Cilium (`k8s/cilium/*.yaml`: BGP, LB IPAM, L2, Gateway API): сознательно
  не переводятся под Argo CD в этом change — ошибочная синхронизация бьёт по
  сети всего кластера; отдельное решение позже.
- Автоматическая синхронизация, `selfHeal` и `prune`: в этом change
  синхронизация ручная; включение `automated` — отдельное решение после
  проверки пилота.
- Управление секретами (Sealed Secrets, SOPS, External Secrets): Secret'ы
  (TLS, токен репозитория, пароли БД, OIDC-секрет) остаются за оператором.
- Self-management (Argo CD управляет своими же манифестами), ApplicationSet,
  notifications, dex, multi-cluster, RBAC для тенантов `dev-*`.
- Перевод на Argo CD мониторинга самого Argo CD сверх ServiceMonitor +
  одного правила алерта (дашборды, SLO, метрики приложений).

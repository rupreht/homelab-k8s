# Design: Доступ разработчиков в личные namespace через OIDC-вход

**Мотивация и границы** — `proposal.md`. **Требования** — `specs/access/developer-access/spec.md`.

## Context

Кластер: 3 ноды (все control-plane + worker), kubeadm v1.36.8, etcd-кворум 2/3, VIP API-сервера `192.168.88.2` (kube-vip), Cilium 1.20.5 с LB IPAM (пул `192.168.88.200–240`), BGP Control Plane и L2-анонсами, TopoLVM 0.43.0 (StorageClass `topolvm-thin`, локальные тома без репликации), приватный registry `192.168.88.210:5000`, MikroTik RouterOS 7.21.1 (ASN 64512) — DNS, DHCP, BGP, NTP. Доступа по OIDC сейчас нет: администратор и разработчики работают сертификатными kubeconfig, аудит API-сервера не включён.

Ограничения, которые формируют решение:

- Kubernetes 1.36 → structured authentication (`--authentication-config`) и `--audit-policy-file` доступны штатно; legacy `--oidc-*` флаги не используем.
- Закрытый контур: образы и чарты фичи должны быть в `images/common/images.list` и офлайн-наборе до установки.
- Самая маленькая нода `nuc3` — 4 CPU / ~3.9 GiB; суммарные requests компонентов фичи — в пределах ~0.6 CPU / ~1.4 GiB.
- Каталог `openspec/` — OpenSpec root проекта (`docs/sdd.md`); артефакты живут в `openspec/changes/oidc-dev-namespaces/`.

## Goals / Non-Goals

**Goals:**

- Вход разработчика по OIDC без клиентских сертификатов и без общей админской учётки.
- Воспроизводимое из git заведение тенанта и начальной конфигурации IdP.
- Журнал входов в IdP и аудит API-сервера уровня `Metadata` с ротацией.
- Устойчивость к потере одной ноды (кворум etcd 2/3, БД IdP с тремя инстансами).

**Non-Goals:**

- Внешняя IdM (FreeIPA), MFA, самостоятельная регистрация, SSO для приложений — см. «Вне области» в `proposal.md`.
- Высокая доступность самой IdP: одна реплика, окно недоступности входа — единичные минуты.
- Автоматизация заведения пользователей IdP из git (в git только realm, клиент, мапперы, группы).

## Целевая среда

| Что | Значение |
| --- | --- |
| Kubernetes / ноды | v1.36.8, 3× control-plane + worker (kubeadm), Debian 13.8 |
| CNI / LB | Cilium 1.20.5: LB IPAM, BGP (`bgp: advertise`), L2-анонсы |
| Хранилище | TopoLVM 0.43.0, StorageClass `topolvm-thin`; тома локальные, репликации нет |
| Сеть | LAN `192.168.88.0/24`; LB-пул `192.168.88.200–240`; Pod `10.42.0.0/16`; Service `10.96.0.0/12` |
| DNS | MikroTik `192.168.88.1` — статические A-записи |
| Registry | приватный `192.168.88.210:5000` (закрытый контур) |

## Пины и поставка (закрытый контур)

Версии не выбираются «на глаз»: шаг 1.1 `tasks.md` фиксирует их командами, после чего пин записывается в `docs/versions.md` (и только затем — установка).

| Компонент | Откуда берём | Команда фиксации пина (шаг 1.1) |
| --- | --- | --- |
| Оператор БД CloudNativePG | Helm-чарт `cnpg/cloudnative-pg` (или raw-манифест релиза) | `helm repo add cnpg https://cloudnative-pg.github.io/charts && helm search repo cnpg/cloudnative-pg --versions` |
| Образ PostgreSQL | задаётся в `Cluster` (`spec.imageName`) — образ из релиза CNPG | `kubectl get cluster ... -o jsonpath` / релиз CNPG; тег закрепить дайджестом в `k8s/keycloak/db-cluster.yaml` |
| IdP Keycloak (чарт + образ) | Helm-чарт Keycloak с внешней БД | `helm search repo <repo>/keycloak --versions`, `helm show values` — закрепить `--version` и `image.tag`/дайджест |
| Клиентский плагин `kubelogin` | GitHub releases `int128/kubelogin` (клиентская машина, не ноды) | `brew install int128/kubelogin/kubelogin` + версия в `k8s/access/README.md` |

Поставка: чарты и образы фичи заранее заливаются в офлайн-набор и `images/common/images.list` (не в `cache/`); установка на нодах идёт с `imagePullPolicy: IfNotPresent` и локальных чартов (`/opt/offline/charts/*.tgz`), без обращения в интернет. Образы IdP/СУБД/оператора добавляются в golden-образ ноды, чтобы не зависеть от registry при первом подъёме.

## Сетевые требования

- `https://sso.homelab.lan` → A-запись на MikroTik → `192.168.88.211` (свободный адрес пула `192.168.88.200–240`; занят только `.210` — registry).
- Service IdP — `type: LoadBalancer`, метка `bgp: advertise`, аннотация `lbipam.cilium.io/ips: "192.168.88.211"` (тот же приём, что у `k8s/registry/registry.yaml`).
- Порт 443 (TLS) внутри кластера → 8443; 80 — только редирект на 443.
- Порты БД (5432) наружу не публикуются: трафик IdP→БД внутри кластера.
- Браузерный вход: redirect URI `http://localhost:8000` (loopback `kubelogin`), из LAN, без выхода в интернет.

## Решения

### 1. IdP — Keycloak в кластере, Helm-чарт с внешней БД

Keycloak даёт всё, что нужно спеке, «из коробки»: realm import из JSON (клиент, мапперы, группы), журнал событий входа, группы как источник RBAC, настройки времени жизни сессии. Альтернативы: Dex — легче, но нет консоли пользователей/групп и журнала входов; внешняя IdM-машина — отдельной VM/хоста в лаборатории нет (вне области).

Чарт с **внешней** БД (а не встроенной H2): БД должна быть реплицирована (решение 2). IdP — одна реплика; при потере ноды Deployment поднимает под на живой ноде (переезд — за единичные минуты).

### 2. БД IdP — кластер CloudNativePG из трёх инстансов

CloudNativePG (CNPG) даёт декларативный `Cluster` с тремя инстансами, анти-аффинити и автоматическим выбором primary — ровно то, что требует спека (сценарий «потеря пода с primary»). Альтернативы: StatefulSet + ручной `repmgr`/Patroni (лишний runbook), один инстанс на одном томе TopoLVM (нет отказоустойчивости).

- `Cluster` с `instances: 3`, `storage.storageClass: topolvm-thin`, `storage.size: 1Gi`, `affinity.enablePodAntiAffinity: true`, `affinity.topologyKey: kubernetes.io/hostname`.
- Один PVC на инстанс → три тома на трёх нодах (TopoLVM привязывает том к ноде пода). Потеря ноды = потеря этого инстанса; CNPG пересоздаёт его на живой ноде и догоняет из primary.
- Оператор CNPG — в своём namespace `cnpg-system` (`k8s/databases/README.md`), `Cluster` IdP — в namespace `keycloak`.

### 3. TLS IdP — лабораторный CA `homelab-ca`

Скрипт выпуска (`k8s/keycloak/tls/issue-cert.sh`, openssl, срок 365 дней) выпускает серверный сертификат `sso.homelab.lan` от `homelab-ca`; в git — только публичный сертификат CA и скрипт, приватные ключи (CA и серверного) — вне git, на ноде/рабочей машине. Сертификат и ключ кладутся в Secret `keycloak-tls` (`kubectl -n keycloak create secret tls ...`).

Альтернативы: cert-manager — новый компонент и CRD ради одного сертификата (вне области); самоподписанный сертификат — тогда браузер и `kubectl` не доверяют (противоречит требованию доверия `homelab-ca`).

Доверие CA ставится на нодах (`/usr/local/share/ca-certificates/homelab-ca.crt` + `update-ca-certificates`) и на ноутбуках разработчиков (шаги — в `k8s/access/README.md`).

### 4. Аутентификация API-сервера — structured authentication config

Единый файл `k8s/access/authentication-config.yaml` (в репозитории) копируется на каждую control-plane ноду в `/etc/kubernetes/oidc/authentication-config.yaml`; в `/etc/kubernetes/manifests/kube-apiserver.yaml` добавляются аргумент `--authentication-config=/etc/kubernetes/oidc/authentication-config.yaml` и `hostPath`-volume. Тот же аргумент добавляется в `ClusterConfiguration` (`apiServer.extraArgs` + `extraVolumes` в `kubeadm-config`), чтобы он появлялся и при bootstrap новой ноды.

Содержимое: `issuer.url: https://sso.homelab.lan/realms/homelab`, `issuer.audiences: [kubernetes]`, `issuer.certificateAuthority` — публичный CA; `claimMappings.username.claim: preferred_username`, `username.prefix: "oidc:"`; `claimMappings.groups.claim: groups`, `groups.prefix: ""`; `claimValidationRules` — `requiredClaim` audience `kubernetes`.

Альтернативы: legacy `--oidc-issuer-url`/`--oidc-username-prefix` флаги — устаревший путь без claim validation; вебхук-аутентификация — лишний компонент в контуре.

### 5. Аудит API-сервера — `Metadata` в файл на ноде

`k8s/access/audit-policy.yaml`: `level: Metadata`, `omitStages: [RequestReceived]`, правила `None` для `healthz`/`livez`/`readyz` и `Metadata` для остального. Аргументы на каждой ноде: `--audit-policy-file=/etc/kubernetes/audit/policy.yaml`, `--audit-log-path=/var/log/kubernetes/audit/audit.log`, `--audit-log-maxsize=100`, `--audit-log-maxbackup=10`, `--audit-log-maxage=30`. Каталоги создаются `hostPath`-volume с `pathType: DirectoryOrCreate`.

Централизованный сбор логов и уровень `Request`/`RequestResponse` — вне области.

### 6. Тенант — идемпотентный скрипт

`k8s/access/tenant.sh <логин>`: `kubectl apply -f -` (heredoc) для Namespace с метками `pod-security.kubernetes.io/enforce: restricted`, RoleBinding группы `k8s-dev-<логин>` на роль `edit`, ResourceQuota (значения из спеки, включая `services.nodeports: "0"` и запрет `high-priority` по образцу `k8s/priority-classes/resourcequota-deny-high-priority.yaml`), LimitRange. До применения — проверка аргумента (`[a-z0-9-]+`) и доступа к кластеру; повторный запуск — `apply` без изменений.

Альтернативы: Helm-чарт тенанта на каждого разработчика — лишняя сущность; ручные манифесты — расходятся с репозиторием.

### 7. kubeconfig разработчика — шаблон + `kubelogin`

`k8s/access/kubeconfig-dev.template.yaml` без персональных данных: `server: https://192.168.88.2:6443`, `certificate-authority-data` (CA кластера), `exec`-плагин `kubectl oidc-login get-token --oidc-issuer-url=https://sso.homelab.lan/realms/homelab --oidc-client-id=kubernetes --oidc-extra-scope=groups`. Доступ определяется группами IdP, а не файлом: разработчик копирует шаблон и при необходимости меняет только `namespace` контекста.

### 8. DNS — A-запись на MikroTik

`mikrotik/dns-static.rsc` (create-if-missing по образцу `ntp.rsc`): `/ip dns static add name=sso.homelab.lan address=192.168.88.211`, блок `SETTINGS`, sanity-проверка, отчёт через `:put`. Альтернатива — правка `/etc/hosts` на нодах и ноутбуках: не воспроизводимо и не покрывает браузер на ноутбуках.

## Структура файлов

```text
k8s/databases/                     # оператор БД (CloudNativePG) + README
├── cnpg/                          # чарт/манифест оператора (пин — шаг 1.1)
└── README.md

k8s/keycloak/                      # IdP
├── values.yaml                    # чарт IdP: внешняя БД, TLS, Service LB .211, ресурсы
├── db-cluster.yaml                # Cluster CNPG (3 инстанса, topolvm-thin)
├── realm-homelab.json             # импорт realm: клиент kubernetes, мапперы, группы
├── tls/homelab-ca.crt             # публичный CA (в git)
├── tls/issue-cert.sh              # выпуск серверного сертификата (ключи вне git)
└── README.md

k8s/access/                        # доступ разработчиков
├── authentication-config.yaml     # structured authentication для API-сервера
├── audit-policy.yaml              # политика аудита уровня Metadata
├── rbac-admins.yaml               # ClusterRoleBinding k8s-admins → cluster-admin
├── kubeconfig-dev.template.yaml   # шаблон kubeconfig (kubelogin)
├── tenant.sh                      # идемпотентное заведение тенанта
└── README.md

mikrotik/dns-static.rsc            # A-запись sso.homelab.lan
images/common/images.list          # образы Keycloak, PostgreSQL, оператора CNPG
docs/plan.md                       # IP-план (.211) и «Что развёрнуто»
docs/versions.md                   # пины фичи + журнал проверок
```

На нодах (вне git): `/etc/kubernetes/oidc/authentication-config.yaml`, `/etc/kubernetes/audit/policy.yaml`, `/var/log/kubernetes/audit/audit.log`, `/usr/local/share/ca-certificates/homelab-ca.crt`.

## Порядок применения и откат

Порядок важен: DNS и TLS до IdP, БД до IdP, IdP до OIDC на API-сервере, RBAC тенантов после групп IdP.

1. **Пины и контур** — шаг 1.1 (версии чартов/образов → `docs/versions.md`), образы и чарты фичи в `images/common/images.list` и офлайн-наборе.
2. **DNS** — `/import file=dns-static.rsc` на MikroTik; проверить `resolve` с ноды.
3. **CA и сертификат** — выпустить `homelab-ca` (вне git), положить публичный CA в `k8s/keycloak/tls/homelab-ca.crt`, поставить доверие CA на нодах и ноутбуках, выпустить серверный сертификат `sso.homelab.lan` (365 дней) → `kubectl -n keycloak create secret tls keycloak-tls ...`.
4. **БД** — оператор CNPG (`k8s/databases/`), затем `k8s/keycloak/db-cluster.yaml` → три пода БД `Running` на трёх нодах, есть primary.
5. **IdP** — `helm upgrade --install keycloak ... --version <пин> -f k8s/keycloak/values.yaml`, импорт realm `homelab` из `realm-homelab.json` при первом подъёме; Service `LoadBalancer` с `bgp: advertise` и `lbipam.cilium.io/ips: "192.168.88.211"`. Проверка: discovery `200` с ноутбука и с каждой ноды.
6. **Пользователи и группы IdP** — вручную в консоли IdP (`alice` → группа `k8s-dev-alice`, `bob` → `k8s-dev-bob`, администратор → `k8s-admins`); пароли вне git.
7. **Тенанты** — `k8s/access/tenant.sh alice`, `tenant.sh bob`; повторный запуск не меняет состояние.
8. **API-сервер — по одной control-plane ноде** (`nuc2` → `nuc3` → `nuc1`): сохранить копию `/etc/kubernetes/manifests/kube-apiserver.yaml`, добавить `--authentication-config`, аргументы аудита и `hostPath`-volume, дождаться `kubectl get --raw=/readyz` → `ok` и `kubectl get nodes` → 3 `Ready`; затем внести те же `apiServer.extraArgs`/`extraVolumes` в `kubeadm-config` (ClusterConfiguration) — легаси-флаги `--oidc-*` не используются.
9. **Проверки сценариев** — `kubelogin`, `kubectl auth whoami`, `auth can-i`, `Forbidden` на чужой namespace, PSA в тенанте, записи в аудит-логе.
10. **Документация** — README четырёх каталогов (`k8s/keycloak`, `k8s/access`, `k8s/databases`, `mikrotik`), `docs/plan.md` (IP-план: `.211` за IdP; «Что развёрнуто»), `docs/versions.md`.

**Откат:**

- **API-сервер**: вернуть `/etc/kubernetes/manifests/kube-apiserver.yaml` из копии (по одной ноде) и восстановить `kubeadm-config` — OIDC и аудит выключаются, сертификатный доступ остаётся. Файлы в `/var/log/kubernetes/audit/` и `/etc/kubernetes/{oidc,audit}/` остаются — удалить вручную.
- **IdP и БД**: `helm uninstall keycloak -n keycloak`, `kubectl delete -f k8s/keycloak/db-cluster.yaml`, удалить PVC `keycloak-db-*` (данные IdP теряются, пользователей придётся пересоздать); оператор — `helm uninstall cnpg -n cnpg-system` (CRD удалить вручную).
- **Тенанты**: `kubectl delete ns dev-<логин>` — вместе с namespace уходят квоты, RoleBinding и поды; тома TopoLVM удаляются по reclaimPolicy.
- **DNS**: `/ip dns static remove [find name=sso.homelab.lan]`.
- **Что остаётся после отката**: артефакты `openspec/`, образы в `images/common/images.list` и офлайн-наборе (лишние, но безвредные), запись в `docs/versions.md` (история).

**Риск простоя**: рестарт API-сервера — по одной ноде, кворум etcd 2/3 сохраняется; на рестартуемой ноде возможны краткие ошибки API. Включение OIDC не выключает сертификатную аутентификацию — break-glass доступ сохраняется.

## Риски / компромиссы

- **Потеря ноды с подом IdP** → окно недоступности входа — единичные минуты; уже выданные токены живут 5 минут, после переезда пода `kubelogin` обновит токен по сохранённой сессии IdP без повторного ввода пароля.
- **Потеря ноды с primary БД** → выборы нового primary в течение ~5 минут; вход в консоль IdP в это окно может отвечать ошибкой.
- **Потеря ноды с томом TopoLVM** → том живёт на упавшей ноде; инстанс БД пересоздаётся на живой ноде с новым томом и догоняет из primary (нужен живой primary). Для тенантов потеря тома необратима (ограничение хранилища, фиксируется в README).
- **Полная потеря кластера** → пользователи и пароли IdP не восстанавливаются; realm, клиент, мапперы и группы воспроизводятся из git, пользователей пересоздаёт администратор.
- **Адрес `.211` занят** → Service не получает `EXTERNAL-IP`, установка падает на проверке discovery; освободить адрес в пуле или пересмотреть IP-план.
- **Сертификат истёк или не доверяется** → API отвергает токены, `kubectl` не проходит вход; лечится плановым перевыпуском, до этого — break-glass.
- **Ёмкость `nuc3` (4 CPU / ~3.9 GiB)** → requests компонентов фичи ~0.6 CPU / ~1.4 GiB; при нехватке уменьшать лимиты БД, а не выселять системные поды.
- **Закрытый контур** → забытый в офлайн-наборе образ = `ImagePullBackOff` без интернета; поэтому шаг 1.2 — гейт перед установкой.
- **Password grant отключён** → вход только через браузер и loopback `localhost:8000`; на headless-машинах вход не пройдёт (вне области).
- **Изменения realm в консоли** → импорт из git выполняется только при первом подъёме; расхождения фиксируются в README, git — источник истины для начального состояния.

## Проверка принципов проекта

Источник гейтов — `.clinerules/SDD.md` (раздел «Принципы и гейты»); нарушения допустимы только через «Учёт сложности».

| Гейт | Как проверяем | Статус |
| --- | --- | --- |
| Документация на русском, README по шаблону | README у `k8s/keycloak`, `k8s/access`, `k8s/databases`, `mikrotik` по `.clinerules/IaC.md` §5 | ☐ шаги 2.x–8.x |
| Версии пиннятся | пины командой на шаге 1.1, запись в `docs/versions.md`; в манифестах нет `latest` | ☐ шаг 1.1 |
| Идемпотентность | повторный запуск `tenant.sh`, `helm upgrade --install`, `kubectl apply` — без изменений и рестартов | ☐ шаг 8.3 |
| Секретов в git нет | `git grep -lE 'PRIVATE KEY\|KC_BOOTSTRAP_ADMIN_PASSWORD'` → пусто | ☐ шаг 8.2 |
| IP-план соблюдён | `.211` из пула `192.168.88.200–240`, занят только `.210`; `docs/plan.md` обновлён | ☐ шаг 10.1 |
| Проверяемость | у каждого требования спеки — сценарий с командой и ожидаемым выводом | ☑ при написании спеки |
| Кворум etcd 2/3 | рестарт API-сервера по одной ноде, между шагами `kubectl get nodes` → 3 `Ready` | ☐ шаг 8.1 |
| Закрытый контур | образы и чарты фичи в `images/common/images.list` и офлайн-наборе | ☐ шаг 1.2 |
| TopoLVM без репликации | риск зафиксирован; БД реплицируется на уровне CNPG (3 инстанса) | ☑ в этом design |

## Учёт сложности

Нарушений принципов проекта нет. Осознанный компромисс (не нарушение): IdP разворачивается в одной реплике — высокая доступность самого IdP не цель, окно недоступности входа в единичные минуты принято спекой.

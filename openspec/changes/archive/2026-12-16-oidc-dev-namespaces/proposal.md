# Proposal: Доступ разработчиков в личные namespace через OIDC-вход

## Why

Разработчикам нужен самостоятельный доступ к кластеру без выдачи `kubeadm`-сертификатов и общей админской учётной записи. Сейчас права выдаются вручную, расходятся с репозиторием, а журналов входа и аудита запросов нет — инцидент «кто удалил под» разобрать нечем.

## What Changes

- В кластере появляется OIDC-провайдер лаборатории (Keycloak) с адресом `https://sso.homelab.lan` на LB-IP `192.168.88.211` и БД, реплицированной на три ноды.
- Kubernetes API аутентифицирует разработчиков по OIDC-токену (structured authentication, без клиентских сертификатов) и ведёт аудит уровня `Metadata` в файл на каждой control-plane ноде.
- RBAC выдаётся только группам IdP: `k8s-admins` → `cluster-admin`, `k8s-dev-<логин>` → `edit` в собственном namespace `dev-<логин>`; сертификатная админская учётка остаётся как break-glass.
- Тенант разработчика (namespace, RoleBinding, ResourceQuota, LimitRange, метки Pod Security `restricted`) заводится одной идемпотентной командой.
- Разработчик получает один шаблон kubeconfig с exec-плагином `kubelogin`; TLS IdP выпускается лабораторным CA `homelab-ca`.
- В MikroTik добавляется A-запись `sso.homelab.lan`, в офлайн-набор и `images/common/images.list` — образы и чарты фичи.

## Capabilities

### New Capabilities

- `access/developer-access`: вход разработчика в кластер по OIDC-токену, выдача и изоляция его namespace, журналирование доступа и устойчивость идентичности к потере ноды.

### Modified Capabilities

Нет — существующих capability в `openspec/specs/` пока нет.

## Impact

- Новые каталоги: `k8s/keycloak/` (IdP, realm, сертификаты), `k8s/access/` (конфигурация аутентификации и аудита API-сервера, шаблон kubeconfig, скрипт тенанта), `k8s/databases/` (оператор БД).
- `mikrotik/` — A-запись `sso.homelab.lan` + раздел в `mikrotik/README.md`.
- `images/common/images.list` и офлайн-набор — образы и чарты фичи.
- `docs/plan.md` — IP-план (`.211` закрепляется за IdP) и «Что развёрнуто»; `docs/versions.md` — пины фичи.
- API-сервер на всех трёх control-plane нодах: новые аргументы (аутентификация, аудит), конфигурационные файлы на нодах.

## Вне области

- FreeIPA (LDAP, Kerberos KDC, IPA-CA, IPA-DNS) и любая внешняя IdM-машина.
- SSH-доступ разработчиков на ноды, VPN, SSO для Grafana/registry/приложений.
- Бэкап БД IdP во внешнее хранилище: репликация есть, после полной потери кластера пользователей пересоздаёт администратор.
- MFA/TOTP, самостоятельная регистрация, отдельный портал смены пароля.
- Аудит API-сервера уровня `Request`/`RequestResponse` и централизованный сбор аудит-логов.
- NetworkPolicy default-deny в тенантских namespace; PSA `restricted` для системных namespace.
- GitOps/оператор синхронизации групп IdP с RBAC и автоматическое создание групп IdP.
- Публикация IdP в интернет и любой доступ извне LAN.
- Устранение известного дефекта kube-vip на `nuc3` (`vip_interface`).
- Выдача разработчикам Service типа LoadBalancer/NodePort и внешних HTTPRoute.

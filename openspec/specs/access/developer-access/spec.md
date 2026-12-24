# access/developer-access Specification

## Purpose

Даёт разработчикам лаборатории вход в Kubernetes по OIDC-токену IdP и личный изолированный namespace с квотами, а администратору — воспроизводимое из git заведение тенантов и разбор инцидентов по журналам входа и аудита.

## Requirements

### Requirement: Вход разработчика в API по OIDC-токену

Вход в Kubernetes API для разработчиков SHALL выполняться по OIDC-токену IdP лаборатории; клиентские сертификаты разработчикам не выдаются.

#### Scenario: Первый вход браузером

- **WHEN** разработчик `alice` с выданным шаблоном kubeconfig и установленным `kubelogin` выполняет `kubectl get pods -n dev-alice`
- **THEN** открывается браузер с формой входа IdP, после логина команда выполняется, а `kubectl auth whoami -o yaml` показывает `username: oidc:alice`

#### Scenario: Работа в течение дня без повторного входа

- **WHEN** `alice` работает с кластером, пока сессия IdP не истекла по простою 10 часов
- **THEN** повторный ввод пароля не требуется, а после истечения сессии вход снова проходит через браузер

### Requirement: Маппинг claim'ов в username и группы RBAC

API-сервер SHALL брать имя пользователя из claim `preferred_username` с префиксом `oidc:` (например `oidc:alice`), а группы — из claim `groups` без префикса (`k8s-dev-alice`, `k8s-admins`).

#### Scenario: Имя и группы в whoami

- **WHEN** `alice` вошла через браузер и выполняет `kubectl auth whoami -o yaml`
- **THEN** `username` равен `oidc:alice`, а в `groups` есть `k8s-dev-alice` без префикса `oidc:`

### Requirement: Приём токенов только от настроенного issuer

API-сервер SHALL принимать токены только от issuer
`https://sso.homelab.rupreht.ru/realms/homelab` с audience `kubernetes`;
TLS до issuer проверяется по корневому сертификату Let's Encrypt ISRG Root X1
(`k8s/keycloak/tls/letsencrypt-root-x1.crt`), встроенному в structured
authentication; токены с чужим issuer/audience, просроченные или подписанные
неизвестным ключом отклоняются.

#### Scenario: Токен с чужим audience

- **WHEN** к API обращаются с токеном, у которого audience не `kubernetes`
- **THEN** запрос отклоняется с `Unauthorized`, и `kubectl` не получает доступа к кластеру

#### Scenario: Просроченный токен

- **WHEN** срок действия токена истёк
- **THEN** API отвечает `Unauthorized`, и `kubectl` инициирует повторный вход через браузер

#### Scenario: Issuer и CA в конфигурации API-сервера

- **WHEN** выполняют
  `kubectl -n kube-system get pod kube-apiserver-nuc1 -o jsonpath='{.spec.containers[0].command}'`
  и на ноде `rg -n 'url:|BEGIN CERTIFICATE' /etc/kubernetes/oidc/authentication-config.yaml | head -3`
- **THEN** аргументы содержат `--authentication-config`, а конфиг — `url: https://sso.homelab.rupreht.ru/realms/homelab` и PEM ISRG Root X1; `kubectl auth can-i create pods -n dev-alice --as=oidc:alice` работает по группе из токена нового issuer

### Requirement: Конфигурация аутентификации воспроизводима на всех control-plane нодах

Конфигурация OIDC-аутентификации API-сервера SHALL описываться файлом structured authentication и воспроизводиться при добавлении новой control-plane ноды — без ручных правок сверх runbook.

#### Scenario: Флаг на каждой control-plane ноде

- **WHEN** проверяют аргументы API-сервера на `nuc1`, `nuc2` и `nuc3`
- **THEN** `kubectl -n kube-system get pod kube-apiserver-<нода> -o jsonpath='{.spec.containers[0].command}'` содержит `--authentication-config` на всех трёх нодах

### Requirement: Изоляция namespace разработчика

Разработчик SHALL иметь роль `edit` в своём namespace `dev-<логин>` и не иметь прав на объекты в других namespace (включая чтение) и на cluster-scoped ресурсы.

#### Scenario: Свои права разрешены

- **WHEN** `alice` проверяет права в своём namespace
- **THEN** `kubectl auth can-i create pods -n dev-alice` возвращает `yes`

#### Scenario: Чужой namespace запрещён

- **WHEN** `alice` выполняет `kubectl auth can-i get pods -n dev-bob` и `kubectl get pods -n dev-bob`
- **THEN** первая команда возвращает `no`, вторая — `Forbidden` (`cannot list resource "pods" in API group "" in the namespace "dev-bob"`)

#### Scenario: Cluster-scoped ресурсы запрещены

- **WHEN** `alice` выполняет `kubectl auth can-i list nodes`
- **THEN** команда возвращает `no`

#### Scenario: Пользователь без группы IdP

- **WHEN** `bob` аутентифицирован в IdP, но не состоит в группе `k8s-dev-bob`
- **THEN** `kubectl get pods -n dev-bob` возвращает `Forbidden` — RBAC выдаётся только группам

### Requirement: Группа администраторов и аварийный доступ

Группа `k8s-admins` SHALL получать `cluster-admin`, а существующая сертификатная администраторская учётка SHALL сохраняться как аварийный доступ (break-glass).

#### Scenario: Администратор из группы IdP

- **WHEN** пользователь из группы `k8s-admins` вошёл через браузер
- **THEN** `kubectl auth can-i create namespaces` возвращает `yes`, а `kubectl auth whoami` показывает `oidc:<логин>`

#### Scenario: Break-glass доступ сохраняется

- **WHEN** OIDC-провайдер недоступен и администратор использует сертификатный kubeconfig
- **THEN** команды `kubectl get nodes` и `kubectl -n kube-system get pods` выполняются без OIDC

### Requirement: Тенант заводится одной идемпотентной командой

Администратор SHALL заводить тенант одной командой, которая создаёт namespace `dev-<логин>`, RoleBinding группы `k8s-dev-<логин>` на роль `edit`, ResourceQuota (включая запрет `high-priority`), LimitRange и метки Pod Security `restricted`.

#### Scenario: Первый запуск команды тенанта

- **WHEN** администратор заводит `bob` в IdP и запускает команду тенанта для `bob`
- **THEN** `kubectl -n dev-bob get rolebinding,resourcequota,limitrange` показывает объекты, а `kubectl get ns dev-bob -o jsonpath='{.metadata.labels}'` содержит `pod-security.kubernetes.io/enforce: restricted`

#### Scenario: Повторный запуск ничего не меняет

- **WHEN** администратор запускает команду тенанта для `bob` повторно
- **THEN** команда завершается успешно, состояние namespace (метки, права, квоты) не меняется, поды не перезапускаются

### Requirement: Квоты и лимиты тенантского namespace

Тенантский namespace SHALL иметь ResourceQuota (`requests.cpu: 16`, `limits.cpu: 16`, `requests.memory: 16Gi`, `limits.memory: 16Gi`, `pods: 30`, `persistentvolumeclaims: 6`, `requests.storage: 60Gi`, `services.loadbalancers: 3`, `services.nodeports: 0`) и LimitRange с дефолтами запроса `100m/256Mi` и лимита `500m/512Mi`.

#### Scenario: Значения квоты в namespace

- **WHEN** администратор читает квоту тенанта
- **THEN** `kubectl -n dev-alice get resourcequota -o yaml` содержит перечисленные значения `pods: 30`, `services.nodeports: 0`, `requests.storage: 60Gi`

#### Scenario: Под получает дефолты LimitRange

- **WHEN** в `dev-alice` создан под без указания ресурсов
- **THEN** `kubectl -n dev-alice get pod <имя> -o jsonpath='{.spec.containers[0].resources}'` показывает запрос `100m/256Mi` и лимит `500m/512Mi`

### Requirement: Профиль Pod Security restricted в тенантском namespace

В тенантском namespace SHALL действовать профиль Pod Security `restricted` в режиме `enforce`: привилегированные поды отклоняются, а манифест из README тенантов запускается.

#### Scenario: Привилегированный под отклоняется

- **WHEN** в `dev-alice` пытаются создать привилегированный под
- **THEN** API отклоняет его с сообщением `violates PodSecurity "restricted:latest"`

#### Scenario: Пример из README тенантов запускается

- **WHEN** в `dev-alice` применяют пример манифеста из README (не-root, `allowPrivilegeEscalation: false`, `seccompProfile: RuntimeDefault`, `capabilities.drop: [ALL]`)
- **THEN** под переходит в состояние `Running`

### Requirement: Начальная конфигурация IdP воспроизводится из git

Начальная конфигурация IdP (realm `homelab`, клиент `kubernetes`, мапперы, группы `k8s-admins` и `k8s-dev-*`) SHALL воспроизводиться из файла в git при первом подъёме; пользователи и пароли в git не хранятся.

#### Scenario: Realm создаётся из репозитория

- **WHEN** realm `homelab` создаётся в чистом кластере установкой из репозитория
- **THEN** в нём есть клиент `kubernetes` с маппером audience и группы `k8s-admins` и `k8s-dev-*`

#### Scenario: Секретов в репозитории нет

- **WHEN** выполняют `git grep -lE 'PRIVATE KEY|KC_BOOTSTRAP_ADMIN_PASSWORD'`
- **THEN** поиск не находит файлов: пароль bootstrap-администратора и приватный ключ CA хранятся только вне git

### Requirement: Публичный OIDC-клиент с Authorization Code и PKCE

OIDC-клиент SHALL быть публичным (без client secret) с потоком Authorization Code + PKCE, redirect URI `http://localhost:8000` и маппером audience `kubernetes`; вход по логину/паролю в обход браузера (password grant) не включается.

#### Scenario: Password grant недоступен

- **WHEN** к token endpoint IdP отправляют запрос с `grant_type=password`
- **THEN** IdP отвечает ошибкой (`unsupported_grant_type` или `unauthorized_client`), а не выдаёт токен

#### Scenario: Вход через kubelogin проходит

- **WHEN** разработчик выполняет `kubectl oidc-login get-token --oidc-issuer-url=https://sso.homelab.rupreht.ru/realms/homelab --oidc-client-id=kubernetes`
- **THEN** открывается браузер с формой входа IdP, после логина возвращается валидный токен с audience `kubernetes`

### Requirement: Время жизни access-токена и сессии IdP

Access token SHALL жить 5 минут, SSO Session Idle — 10 часов, Max — 12 часов; пока сессия жива, обновление токена происходит без участия пользователя.

#### Scenario: Обновление токена без участия пользователя

- **WHEN** с момента получения токена прошло больше 5 минут, но сессия IdP не истекла, и разработчик выполняет `kubectl get pods -n dev-alice`
- **THEN** команда выполняется без повторного ввода пароля

### Requirement: Один шаблон kubeconfig для разработчиков

Разработчик SHALL получать один копируемый шаблон kubeconfig (без персональных данных), который использует exec-плагин `kubelogin`, CA кластера и issuer `https://sso.homelab.rupreht.ru/realms/homelab`; сервер API остаётся приватным `https://192.168.88.2:6443` (kubectl из WAN недоступен).

#### Scenario: Шаблон работает без правок

- **WHEN** разработчик копирует шаблон kubeconfig из репозитория и выполняет `kubectl get pods -n dev-alice`
- **THEN** команда запускает вход через `kubelogin`, открывается форма IdP по публичному адресу (в LAN резолвится в `192.168.88.214`), и команда выполняется — без ручной правки путей и сертификатов

#### Scenario: Issuer в шаблоне публичный

- **WHEN** выполняют `rg -n 'oidc-issuer-url' k8s/access/kubeconfig-dev.template.yaml`
- **THEN** вывод содержит `--oidc-issuer-url=https://sso.homelab.rupreht.ru/realms/homelab` и не содержит `sso.homelab.lan`

### Requirement: Аудит API-сервера уровня Metadata с ротацией

API-сервер SHALL вести аудит уровня `Metadata` в файл `/var/log/kubernetes/audit/audit.log` на каждой control-plane ноде с автоматической ротацией (`maxsize=100`, `maxbackup=10`, `maxage=30`); тела запросов и содержимое Secret'ов в лог не пишутся.

#### Scenario: Запись о запросе разработчика

- **WHEN** `alice` выполнила `kubectl get pods -n dev-alice`, а администратор ищет её в аудит-логе на ноде
- **THEN** `sudo grep -c 'oidc:alice' /var/log/kubernetes/audit/audit.log` больше 0, запись содержит `verb: list`, `resource: pods`, `namespace: dev-alice` и код `200`

#### Scenario: Тел запросов и данных Secret'ов в логе нет

- **WHEN** `alice` создаёт Secret, а администратор проверяет аудит-лог
- **THEN** `sudo grep -c 'requestObject' /var/log/kubernetes/audit/audit.log` равен 0, в логе есть только факт создания с именем объекта

#### Scenario: Ротация не съедает диск

- **WHEN** аудит-лог достигает `maxsize`
- **THEN** файл ротируется, число архивных файлов не превышает `maxbackup`, файлы старше `maxage` удаляются

### Requirement: Журнал событий входа в IdP

IdP SHALL вести журнал событий входа (успешных и неуспешных), доступный администратору в консоли IdP.

#### Scenario: Успешный и неуспешный вход видны в событиях

- **WHEN** `alice` успешно вошла, затем выполнила вход с неверным паролем, а администратор открывает события IdP
- **THEN** в событиях есть успешная запись входа с её логином и отдельная запись ошибки входа

### Requirement: Поставка в закрытом контуре и пины версий

Все компоненты фичи (оператор БД, СУБД, IdP, чарты, определение кластера БД, клиентский плагин) SHALL иметь путь поставки без интернета (локальные образы и чарты, `/opt/offline`, приватный registry), а версии SHALL быть зафиксированы в design.md и `docs/versions.md`.

#### Scenario: Установка без интернета

- **WHEN** установку выполняют на узле без доступа в интернет
- **THEN** она завершается успешно, а используемые образы и чарты перечислены в `images/common/images.list` и офлайн-наборе

#### Scenario: Плавающих тегов нет

- **WHEN** проверяют манифесты и values фичи на `latest` и незакреплённые версии
- **THEN** в `k8s/keycloak/` и `k8s/access/` нет плавающих тегов, а пины зарегистрированы в `docs/versions.md`

### Requirement: IdP в одной реплике с переездом пода

IdP SHALL быть развёрнут в одной реплике: при потере ноды под переезжает на живую ноду, окно недоступности входа — единичные минуты, уже выданные токены продолжают действовать.

#### Scenario: Потеря ноды с подом IdP

- **WHEN** нода с подом IdP выведена из строя
- **THEN** под переезжает на живую ноду, а после его готовности вход через браузер снова работает

#### Scenario: Выданный токен продолжает действовать

- **WHEN** под IdP переехал, а у разработчика уже есть выданный токен
- **THEN** `kubectl get pods -n dev-alice` продолжает выполняться без повторного входа

### Requirement: Идемпотентность применения и Helm-обновлений

Применение фичи SHALL быть идемпотентным: повторный запуск команды тенанта, `helm upgrade --install` и `kubectl apply` не меняют состояние и не перезапускают поды.

#### Scenario: Повторное применение без изменений

- **WHEN** администратор повторно применяет манифесты фичи и переустанавливает чарты с теми же values
- **THEN** вывод команд не содержит изменений, а `kubectl -n keycloak get pods` показывает те же поды с тем же возрастом (0 рестартов)

### Requirement: Рестарт API-сервера без потери кворума

Включение аутентификации и аудита SHALL не требовать одновременного простоя двух control-plane нод: перезапуск API-сервера выполняется по одной ноде.

#### Scenario: Промежуточное состояние между нодами

- **WHEN** применён шаг runbook на первой ноде и вторая ещё не тронута
- **THEN** `kubectl get nodes` показывает три ноды `Ready`, кворум etcd 2/3 сохранён, API отвечает

### Requirement: Совместимость с Cilium 1.20.5 и Kubernetes 1.36

LB-IP IdP SHALL выдаваться и анонсироваться существующей конфигурацией Cilium (LB IPAM, BGP и L2-анонсы) без её изменений; фича не требует другого минора Kubernetes или Cilium.

#### Scenario: Service получает LB-IP из пула

- **WHEN** применён Service IdP с меткой `bgp: advertise`
- **THEN** `kubectl -n keycloak get svc` показывает `EXTERNAL-IP 192.168.88.211`, адрес доступен из LAN, а поды `cilium` не перезапускались

### Requirement: Ёмкость компонентов на самых маленьких нодах

Компоненты фичи (2 экземпляра СУБД, IdP, оператор) SHALL помещаться в ёмкость
нод `nuc1`/`nuc2`, а инстансы СУБД и под IdP SHALL NOT размещаться на `nuc3`
(4 CPU / ~3.9 GiB): requests компонентов удовлетворены, поды в состоянии
`Running`. Под IdP использует `requests` `250m`/`512Mi` и `limits`
`4 CPU`/`2Gi`, что укладывается в свободную память `nuc1` (12 GiB) и `nuc2`
(16 GiB).

#### Scenario: Запросы компонентов удовлетворены

- **WHEN** фича развёрнута и администратор выполняет `kubectl top nodes` и
  `kubectl -n keycloak describe nodes`
- **THEN** все поды фичи `Running`, нет `Evicted`/`OOMKilled`, инстансы
  `keycloak-db` и под `keycloak` находятся на `nuc1`/`nuc2`, а запросы
  компонентов удовлетворены

### Requirement: Плановый перевыпуск сертификата IdP без перенастройки доверия

Публичный сертификат IdP (`*.homelab.rupreht.ru`) SHALL продлеваться
автоматически cert-manager (ClusterIssuer `letsencrypt-prod`, DNS-01
Cloudflare, `renewBefore: 720h`) без ручных действий и без перенастройки
доверия у клиентов (корень ISRG Root X1 в системных/встроенных trust store);
внутренний сертификат пода Keycloak (`keycloak-tls`) SHALL перевыпускаться тем
же `homelab-ca` (ключ CA вне git).

#### Scenario: Автопродление сертификата настроено

- **WHEN** выполняют
  `kubectl -n gateway-system get certificate raspisatr-tls -o jsonpath='{.spec.duration}{" "}{.spec.renewBefore}{" "}{.status.conditions[?(@.type=="Ready")].status}'`
- **THEN** вывод — `2160h0m0s 720h0m0s True`

#### Scenario: Вход после перевыпуска сертификата

- **WHEN** сертификат перевыпущен cert-manager (Secret `raspisatr-tls` обновлён),
  и выполняют
  `curl -fsS -o /dev/null -w '%{http_code}' https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration`
  и `kubectl auth whoami` после входа через `kubelogin`
- **THEN** discovery — `200` без предупреждений о сертификате, а `whoami`
  показывает `oidc:<логин>`

### Requirement: Консоль администратора IdP недоступна с публичного адреса

Публичный адрес IdP `https://sso.homelab.rupreht.ru` SHALL обслуживать консоль
администратора и Admin REST API по пути `/admin` только для источников из
приватных диапазонов (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`,
`127.0.0.0/8`, `fc00::/7`, `fe80::/10`, `::1/128`); запросы к `/admin` и
`/admin/...` с остальных адресов SHALL получать `403`, а OIDC-пути
`/realms/...` SHALL оставаться доступными всем источникам.

#### Scenario: Консоль и Admin REST API закрыты с публичного адреса

- **WHEN** запрос к `https://sso.homelab.rupreht.ru/admin/` или
  `https://sso.homelab.rupreht.ru/admin/realms/homelab/events` выполняют с
  IP-адреса вне приватных диапазонов (например, публичный адрес клиента)
- **THEN** Gateway отвечает `403` (не `200` и не `302`)

#### Scenario: Доступ к консоли и Admin REST API из приватной сети сохранён

- **WHEN** с ноутбука в LAN (`192.168.88.0/24`) выполняют
  `curl -sk -o /dev/null -w '%{http_code}' https://sso.homelab.lan/admin/` и
  `curl -sk -o /dev/null -w '%{http_code}' https://sso.homelab.lan/admin/realms/homelab/events`
- **THEN** первая команда печатает `302` (редирект Keycloak на вход в консоль),
  вторая — `401` (Admin REST API доступен без токена только как `401`), а не
  `403` и не `404`

#### Scenario: OIDC-вход и discovery не затронуты

- **WHEN** выполняют
  `curl -sS -o /dev/null -w '%{http_code}' https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration`
  и `curl -sS -o /dev/null -w '%{http_code}' https://sso.homelab.rupreht.ru/realms/homelab/account/`
- **THEN** обе команды печатают `200`, а браузер разработчика открывает форму
  входа IdP

#### Scenario: Администратор сохраняет внутренний доступ к Admin REST API

- **WHEN** администратор выполняет `kubectl -n keycloak port-forward svc/keycloak-http 18080:80` и затем `curl -sS -H 'Host: sso.homelab.lan' -o /dev/null -w '%{http_code}' http://127.0.0.1:18080/admin/realms/homelab/events`
- **THEN** команда печатает `401` (Admin REST API доступен, требуется токен), а не `403` и не `404`

### Requirement: БД IdP реплицирована на две ноды с автоматическим primary

IdP SHALL хранить пользователей, группы и клиентов в СУБД, реплицированной на
два экземпляра (по одному на `nuc1` и `nuc2`, принудительное анти-размещение),
с синхронной репликацией (`synchronous.number: 1`, `method: any`) и
автоматическим выбором нового primary при потере ноды.

#### Scenario: Два экземпляра на nuc1 и nuc2

- **WHEN** выполняют
  `kubectl -n keycloak get pods -l cnpg.io/cluster=keycloak-db -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase`
- **THEN** вывод содержит два пода в статусе `Running` на `nuc1` и `nuc2`
  (без `nuc3`)

#### Scenario: Потеря пода с primary

- **WHEN** удаляют под БД, который был primary
- **THEN** в течение 5 минут в кластере БД появляется primary на другой ноде, а `curl` из сценария discovery остаётся `200`

### Requirement: IdP Keycloak стартует в пределах startupProbe с бюджетом ресурсов

Deployment `keycloak` (`k8s/keycloak/deployment.yaml`) SHALL задавать
`resources` (`requests.cpu: 250m`, `requests.memory: 512Mi`,
`limits.cpu: "4"`, `limits.memory: 2Gi`), `startupProbe`
(`initialDelaySeconds: 30`, `periodSeconds: 15`, `timeoutSeconds: 5`,
`failureThreshold: 3` — бюджет 75 с) и `readinessProbe.timeoutSeconds: 5`;
`k8s/keycloak/values.yaml` SHALL содержать те же значения `resources`.

#### Scenario: Параметры проб и ресурсов в манифесте

- **WHEN** выполняют
  `kubectl -n keycloak get deploy keycloak -o jsonpath='{.spec.template.spec.containers[0].resources}'`
  и `kubectl -n keycloak get deploy keycloak -o jsonpath='{.spec.template.spec.containers[0].startupProbe}'`,
  а также `rg -n 'cpu: "4"|memory: 2Gi' k8s/keycloak/values.yaml`
- **THEN** `resources` содержат `requests` `250m`/`512Mi` и `limits`
  `4`/`2Gi`, `startupProbe` — `initialDelaySeconds: 30`,
  `periodSeconds: 15`, `timeoutSeconds: 5`, `failureThreshold: 3`, а
  `values.yaml` содержит `cpu: "4"` и `memory: 2Gi`

#### Scenario: Холодный старт проходит без рестартов

- **WHEN** выполняют `kubectl -n keycloak rollout restart deploy/keycloak`
  и `kubectl -n keycloak rollout status deploy/keycloak --timeout=120s`
- **THEN** вывод содержит `deployment "keycloak" successfully rolled out`,
  `kubectl -n keycloak get pod -l app.kubernetes.io/name=keycloakx -o jsonpath='{.items[0].status.containerStatuses[0].restartCount}'`
  равен `0`, а
  `curl -fsS -o /dev/null -w '%{http_code}' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration`
  возвращает `200`

### Requirement: IdP доступен по https://sso.homelab.rupreht.ru из LAN, с нод и из интернета

IdP SHALL быть доступен по каноническому адресу
`https://sso.homelab.rupreht.ru/realms/homelab` из интернета, из LAN и с нод
кластера через публичный Gateway `.214` с сертификатом Let's Encrypt
(`*.homelab.rupreht.ru`); в LAN имя резолвится в `192.168.88.214` (MikroTik
static DNS); LAN-имя `sso.homelab.lan` (LB-IP `192.168.88.211`, TLS
`homelab-ca`) остаётся доступным алиасом.

#### Scenario: Discovery-документ отвечает из интернета, LAN и с нод

- **WHEN** выполняют
  `curl -fsS -o /dev/null -w '%{http_code}' https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration`
  с внешнего хоста (не LAN), с ноутбука в LAN и с каждой ноды
- **THEN** во всех случаях возвращается `200`, а `jq -r .issuer` discovery —
  `https://sso.homelab.rupreht.ru/realms/homelab`

#### Scenario: Сертификат выдан Let's Encrypt

- **WHEN** выполняют
  `openssl s_client -connect 192.168.88.214:443 -servername sso.homelab.rupreht.ru </dev/null | openssl x509 -noout -issuer -ext subjectAltName`
- **THEN** issuer содержит `Let's Encrypt`, `subjectAltName` — `DNS:*.homelab.rupreht.ru`

#### Scenario: LAN-алиас sso.homelab.lan работает

- **WHEN** с ноутбука в LAN выполняют
  `curl -sk -o /dev/null -w '%{http_code}' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration`
- **THEN** ответ — `200` (редиректы Keycloak ведут на канонический публичный адрес)

### Requirement: Keycloak закрепляет hostname https://sso.homelab.rupreht.ru

Keycloak SHALL запускаться с фиксированным
`--hostname=https://sso.homelab.rupreht.ru` (и MUST NOT использовать
`--hostname-strict=false`); issuer OIDC SHALL быть
`https://sso.homelab.rupreht.ru/realms/homelab` и MUST NOT зависеть от
заголовков Host/Forwarded; Argo CD и Grafana используют этот же issuer.

#### Scenario: Аргументы Deployment фиксируют hostname

- **WHEN** выполняют
  `kubectl -n keycloak get deploy keycloak -o jsonpath='{.spec.template.spec.containers[0].args}'`
- **THEN** вывод содержит `--hostname=https://sso.homelab.rupreht.ru` и не
  содержит `--hostname-strict=false`

#### Scenario: Discovery отдаёт публичный issuer

- **WHEN** выполняют
  `curl -sS https://sso.homelab.rupreht.ru/realms/homelab/.well-known/openid-configuration | jq -r .issuer`
- **THEN** возвращается `https://sso.homelab.rupreht.ru/realms/homelab`

#### Scenario: OIDC-редирект Argo CD ведёт на публичный hostname

- **WHEN** выполняют
  `curl -s -o /dev/null -D - --resolve argocd.homelab.lan:443:192.168.88.213 https://argocd.homelab.lan/auth/login | rg -i '^location'`
- **THEN** возвращается `303` с
  `Location: https://sso.homelab.rupreht.ru/realms/homelab/protocol/openid-connect/auth?...client_id=argocd...`

# cluster/gitops-delivery Specification

## Purpose

GitOps-доставка пост-bootstrap манифестов кластера homelab: Argo CD в
namespace `argocd` читает raw-YAML манифесты из репозитория `homelab-k8s`
(app-of-apps `apps/`), показывает расхождения `Synced`/`OutOfSync` и
синхронизирует их только вручную (без `selfHeal`/`prune`). Вход людей —
LAN-only HTTPS на `192.168.88.213` (`argocd.homelab.lan`) с OIDC через
Keycloak и RBAC по группе `k8s-admins`; контроллер работает из закрытого
контура (образы из `192.168.88.210:5000` с дайджестами, чарт из
`/opt/offline`), ограничен AppProject `homelab` и покрыт метриками
ServiceMonitor'ов и правилами `argocd.rules`.

## Requirements

### Requirement: Argo CD работает из закрытого контура в урезанной комплектации

Argo CD SHALL быть развёрнут в namespace `argocd` образами, доступными без
интернета (дайджесты совпадают с приватным registry `192.168.88.210:5000` и
`images/common/images.list`), и MUST NOT запускать необязательные компоненты
(dex, notifications, redis-ha), пока вход людей идёт через Keycloak, а
кластер один; оставшийся в чарте applicationSet-контроллер (в чарте 10.20.12
нет переключателя) допускается с минимальными ресурсами.

#### Scenario: Поды Argo CD запущены образами из закрытого контура

- **WHEN** выполняют
  `kubectl -n argocd get pods -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[*].image}{"\n"}{end}'`
- **THEN** все поды в `Running`/`Ready`, в выводе нет ссылок на `quay.io`,
  `ghcr.io` и `ecr-public.aws.com` (образы — из `192.168.88.210:5000/...` или
  локального containerd по дайджесту), а `kubectl -n argocd get pods` не
  содержит подов `argocd-dex-server`, `argocd-notifications-controller`

#### Scenario: Поды Argo CD не вытесняются и ограничены ресурсами

- **WHEN** выполняют
  `kubectl -n argocd get deploy,statefulset -o custom-columns='NAME:.metadata.name,REQ:.spec.template.spec.containers[0].resources.requests,LIM:.spec.template.spec.containers[0].resources.limits,PRIO:.spec.template.spec.priorityClassName'`
- **THEN** у каждого пода Argo CD указаны и requests, и limits (не `BestEffort`),
  в колонке `PRIO` — `high-priority` или `medium-priority` (не пусто)

### Requirement: LAN-вход в Argo CD по HTTPS на LB-IP 192.168.88.213

Argo CD UI/API SHALL быть опубликован только из LAN по адресу
`https://argocd.homelab.lan` на LB-IP `192.168.88.213` (пул `.200–240`) с
TLS-сертификатом от лабораторного CA `homelab-ca`; HTTP `:80` MUST
перенаправляться на HTTPS (301), а WAN-публикации (dst-nat) MUST NOT быть.

#### Scenario: Gateway получил адрес и отвечает по HTTPS

- **WHEN** из LAN выполняют
  `kubectl -n argocd get gateway argocd-gateway -o jsonpath='{.status.addresses[0].value}'`
  и
  `curl -s -o /dev/null -w '%{http_code}\n' --resolve argocd.homelab.lan:443:192.168.88.213 https://argocd.homelab.lan/`
- **THEN** Gateway отдаёт `192.168.88.213`, а `curl` возвращает код `200` или
  `302` (редирект на `/applications`)

#### Scenario: HTTP редиректит на HTTPS, сертификат от homelab-ca

- **WHEN** выполняют
  `curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' --resolve argocd.homelab.lan:80:192.168.88.213 http://argocd.homelab.lan/`
  и `echo | openssl s_client -connect 192.168.88.213:443 -servername argocd.homelab.lan 2>/dev/null | openssl x509 -noout -subject -issuer`
- **THEN** HTTP отвечает `301` с `Location` на `https://argocd.homelab.lan/...`,
  а у сертификата `subject` содержит `CN=argocd.homelab.lan`, `issuer` —
  `CN=homelab-ca`

#### Scenario: Адрес Argo CD не опубликован в WAN

- **WHEN** проверяют `mikrotik/close-public-ingress.rsc` и вывод
  `/ip/firewall/nat/print where dst-port=443` на MikroTik
- **THEN** правил dst-nat на порт 443 нет (в том числе на `192.168.88.220` и
  `192.168.88.213`); закрытие WAN-входа — в `mikrotik/close-public-ingress.rsc`,
  а в LAN DNS есть A-запись `argocd.homelab.lan → 192.168.88.213`
  (проверка: `getent hosts argocd.homelab.lan`)

### Requirement: Вход людей через OIDC Keycloak с RBAC по группам

Argo CD SHALL аутентифицировать пользователей через Keycloak (realm
`homelab`, клиент `argocd`), а роль в Argo CD MUST назначаться по членству в
группе Keycloak (`k8s-admins` → `role:admin`); локальный `admin` остаётся
только как аварийный вход и MUST NOT использоваться в штатной работе.

#### Scenario: Клиент argocd зарегистрирован в realm homelab

- **WHEN** выполняют
  `curl -s https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration | jq -r .issuer`
  и смотрят клиентов realm в `k8s/keycloak/realm-homelab.json`
- **THEN** issuer равен `https://sso.homelab.lan/realms/homelab`, в списке
  клиентов realm есть `argocd` (confidential, redirect URI
  `https://argocd.homelab.lan/auth/callback`), а маппер групп отдаёт claim с
  членством `k8s-admins`

#### Scenario: Argo CD настроен на OIDC и маппит группу на роль

- **WHEN** выполняют
  `kubectl -n argocd get cm argocd-cm -o jsonpath='{.data.url}{"\n"}{.data.oidc\.config}'`
  и `kubectl -n argocd get cm argocd-rbac-cm -o jsonpath='{.data.policy\.csv}'`
- **THEN** `url` равен `https://argocd.homelab.lan`, `oidc.config` ссылается на
  issuer `https://sso.homelab.lan/realms/homelab` с `clientID: argocd`, а в
  `policy.csv` есть строка `g, k8s-admins, role:admin`

#### Scenario: Локальный администратор не является основным входом

- **WHEN** выполняют
  `kubectl -n argocd get cm argocd-cm -o jsonpath='{.data.admin\.enabled}'` и
  проверяют наличие OIDC-входа в `argocd-cm`
- **THEN** OIDC-вход настроен (см. сценарий выше), а в README компонента
  описаны смена/хранение локального admin-пароля вне git и порядок входа через
  Keycloak

### Requirement: Источник истины — git, доступ к репозиторию без секретов в git

Argo CD SHALL читать управляемые манифесты только из репозитория
`homelab-k8s` (ветка по умолчанию), а реквизиты доступа MUST храниться в
Secret'е, созданном оператором вне git; AppProject MUST ограничивать
допустимые источники и целевые namespace.

#### Scenario: Репозиторий зарегистрирован в Argo CD

- **WHEN** выполняют
  `kubectl -n argocd get secret -l argocd.argoproj.io/secret-type=repository -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.data.url}{"\n"}{end}' | awk '{print $1, $2}'`
  и `kubectl -n argocd get applications.argoproj.io -o name | head`
- **THEN** в списке есть Secret репозитория `homelab-k8s`
  (`https://github.com/rupreht/homelab-k8s.git`), а Applications существуют;
  при недоступном репозитории `argocd app get` показывает `Repository
  unreachable`/`Unknown` (не пустой `Synced`)

#### Scenario: AppProject ограничивает источники и цели

- **WHEN** выполняют
  `kubectl -n argocd get appproject homelab -o jsonpath='{.spec.sourceRepos}{"\n"}{.spec.destinations}'`
- **THEN** `sourceRepos` содержит только репозиторий `homelab-k8s`, а
  `destinations` — перечень namespace кластера, в которые разрешён деплой
  (без `namespace: '*'` c `server: '*'`)

#### Scenario: В git нет реквизитов доступа и секретов

- **WHEN** выполняют `git grep -nE 'admin.password|sshPrivateKey|password:' -- apps k8s/argocd`
- **THEN** совпадений нет: токен репозитория, OIDC-секрет и пароли в
  репозитории отсутствуют, в README указано, откуда оператор их берёт

### Requirement: Обнаружение расхождений без автоматического исправления

Argo CD SHALL переводить Application в `OutOfSync`, если живой объект
расходится с манифестом в git, и MUST NOT автоматически изменять или удалять
ресурсы: в этом change синхронизация выполняется оператором вручную
(автосинхронизация, `selfHeal` и `prune` не включены).

#### Scenario: Ручное изменение ресурса приводит к OutOfSync

Изменение существующего поля управляемого объекта (или удаление объекта)
приводит к `OutOfSync`; добавление в живой объект лишних полей, которых нет в
манифесте (лишние метки/аннотации), Argo CD расхождением не считает
(normalize predicted-live) — это проверяется отдельно.

- **WHEN** вручную меняют существующее поле управляемого ресурса, например
  `kubectl -n registry label deploy registry app.kubernetes.io/part-of=homelab-drift --overwrite`,
  и ждут не более 5 минут (или делают refresh приложения)
- **THEN** `argocd app get registry` (или
  `kubectl -n argocd get applications.argoproj.io -o custom-columns='NAME:.metadata.name,SYNC:.status.sync.status'`)
  показывает `OutOfSync`, а после `argocd app sync registry` метка снова
  `homelab` и статус возвращается в `Synced`

#### Scenario: Политика синхронизации не автоматическая

- **WHEN** выполняют
  `kubectl -n argocd get applications.argoproj.io -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.syncPolicy.automated}{"\n"}{end}'`
- **THEN** у всех Applications поле `automated` пустое (нет `selfHeal`/`prune`),
  а `kubectl -n argocd get appproject homelab -o jsonpath='{.spec.syncWindows}'`
  не требуется: отсутствие автосинка зафиксировано в README

#### Scenario: Синхронизация идемпотентна

- **WHEN** дважды подряд выполняют `argocd app sync <app>` и после каждого
  запуска смотрят
  `kubectl -n argocd get application <app> -o jsonpath='{.status.sync.status}{" "}{.status.sync.revision}'`
- **THEN** оба раза статус `Synced`, ревизия равна последнему коммиту ветки, а
  повторная синхронизация не меняет `resourceVersion` управляемых объектов
  (кроме собственной аннотации Argo CD)

### Requirement: Пилотные пост-bootstrap компоненты управляются из apps/

Манифесты пост-bootstrap компонентов, ранее применявшиеся вручную, SHALL быть
описаны как Applications в каталоге `apps/` (app-of-apps: root Application
создаёт дочерние), а их живые объекты MUST совпадать с git (`Synced`).

#### Scenario: Root Application создаёт дочерние Applications

- **WHEN** выполняют
  `kubectl -n argocd get application homelab-root -o jsonpath='{.status.sync.status}{"\n"}{.status.health.status}'`
  и `kubectl -n argocd get applications.argoproj.io -l app.kubernetes.io/part-of=homelab -o name`
- **THEN** `homelab-root` в `Synced`/`Healthy`, а дочерние Applications
  (LAN-gateway'и мониторинга и Hubble, `victoriametrics`, `keycloak`, `registry`)
  перечислены и имеют статус `Synced`; Application `public-gateway` отсутствует
  (удалён 23.12.2026, change `retire-public-gateway`)

#### Scenario: Управляемые компоненты живы после перехода на GitOps

- **WHEN** выполняют
  `kubectl -n monitoring get gateway monitoring-gateway -o jsonpath='{.status.addresses[0].value}'`,
  `kubectl -n monitoring get vmcluster metrics -o jsonpath='{.status.clusterStatus}'`,
  `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.status.phase}'` и
  `kubectl -n registry get deploy registry -o jsonpath='{.status.readyReplicas}'`
- **THEN** Gateway отдаёт `192.168.88.212`, `VMCluster` — `operational` (или
  `phase` не пустой), `Cluster keycloak-db` — `Cluster in healthy state` /
  `phase: Healthy`, а `readyReplicas` у registry равно `1`

### Requirement: Наблюдаемость Argo CD

Метрики компонентов Argo CD SHALL собираться существующим VMAgent'ом (селектор
`release=monitoring`), а состояние приложений (`OutOfSync`/`Unhealthy`) MUST
быть покрыто правилом алерта.

#### Scenario: Метрики Argo CD попадают в VictoriaMetrics

- **WHEN** выполняют `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481`
  и запрашивают
  `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=count(argocd_app_info)' | jq -r '.status'`,
  а также `kubectl -n argocd get servicemonitor -o name`
- **THEN** ServiceMonitor'ы Argo CD имеют метку `release=monitoring`, запрос
  возвращает `success`, а `count(argocd_app_info)` — ненулевое число серий
  (по одной на Application)

#### Scenario: Алерт на расхождение и нездоровье приложений

- **WHEN** смотрят правила алертов
  (`kubectl -n monitoring get vmrule -o name | rg argocd`) и активные алерты
  Alertmanager
- **THEN** правило с выражением на `argocd_app_info` (OutOfSync/Unhealthy)
  присутствует, а в `/api/v2/alerts` оно не в состоянии `firing` при здоровом
  состоянии приложений

### Requirement: CLI-доступ к Argo CD через LAN-gateway по gRPC-web

Argo CD CLI SHALL иметь возможность входить в API `https://argocd.homelab.lan`
через Cilium Gateway `argocd-gateway` по gRPC-web (без `kubectl port-forward`),
а `cilium-envoy` MUST NOT транслировать gRPC-web-запросы в gRPC на путях, где
backend не говорит по HTTP/2.

#### Scenario: gRPC-web-запрос доходит до argocd-server и обрабатывается им

- **WHEN** выполняют
  `curl -s -D - -o /dev/null -X POST https://argocd.homelab.lan/session.SessionService/Create -H 'Content-Type: application/grpc-web+proto' --data-binary ''`
  и
  `argocd login argocd.homelab.lan --grpc-web --skip-test-tls --username admin --password invalid`
- **THEN** `curl` возвращает `HTTP/1.1 200 OK` с `content-type:
  application/grpc-web+proto` и `grpc-status` (не `404 page not found`), а
  `argocd login` возвращает `rpc error: code = Unauthenticated desc = Invalid
  username or password` (запрос дошёл до `argocd-server`, а не отклонён с
  `404`)

#### Scenario: GatewayClass использует CiliumGatewayClassConfig без трансляции gRPC-web

- **WHEN** выполняют
  `kubectl -n kube-system get ciliumgatewayclassconfig cilium-homelab -o jsonpath='{.spec.httpOptions.grpcWebTranslation.enabled}'`,
  `kubectl get gatewayclass cilium -o jsonpath='{.spec.parametersRef.name}{"\n"}{.status.conditions[?(@.type=="Accepted")].status}'`
  и
  `kubectl -n argocd get ciliumenvoyconfig cilium-gateway-argocd-gateway -o json | jq -r '[.spec.resources[]|select(.["@type"]|test("Listener"))|.filterChains[].filters[0].typedConfig.httpFilters[].name]|unique|join(",")'`
- **THEN** `Enabled` равен `false`, `parametersRef.name` —
  `cilium-homelab` при `Accepted=True`, а в списке HTTP-фильтров Envoy нет
  `envoy.filters.http.grpc_web`

#### Scenario: Остальные LAN-входы и веб-доступ Argo CD не затронуты

- **WHEN** выполняют
  `curl -s -o /dev/null -w '%{http_code}' https://grafana.homelab.lan/`,
  `curl -s -o /dev/null -w '%{http_code}' https://alertmanager.homelab.lan/`,
  `curl -s -o /dev/null -w '%{http_code}' https://sso.homelab.lan/`,
  `curl -s -o /dev/null -w '%{http_code}' https://argocd.homelab.lan/` и
  `curl -s -X POST https://argocd.homelab.lan/api/v1/session -H 'Content-Type: application/json' -d '{"username":"admin","password":"invalid"}'`
- **THEN** первые три отвечают `302`/`200`/`302`, UI Argo CD — `200`, а REST
  `/api/v1/session` отвечает `Invalid username or password` (не `404`/`502`);
  редирект `/auth/login` ведёт на `sso.homelab.lan` с `client_id=argocd`

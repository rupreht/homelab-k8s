# Tasks

## 1. Пины и закрытый контур

- [x] 1.1 Зафиксировать пины: чарт `argo-cd` 10.20.12 (app `v3.6.6`),
  дайджесты `quay.io/argoproj/argocd:v3.6.6` и
  `ecr-public.aws.com/docker/library/redis:8.6.4-alpine`; перепроверить
  `crane digest --platform linux/amd64` для обоих образов и сверить с
  design.md D1/D3 (трассировка: D1, D3).
  Проверка: `crane digest --platform linux/amd64 quay.io/argoproj/argocd:v3.6.6`
  → `sha256:e352a6f0c412cf3ab4cf094abf2f0587aebc944929270d57ada16c8e33465552`;
  `crane digest --platform linux/amd64 ecr-public.aws.com/docker/library/redis:8.6.4-alpine`
  → `sha256:c64af41b8fc06a2d9b8fde812dd781aa157bed6fcf8ae1656ad4e79f3f9fc9b1`.
  **Выполнено**: дайджесты перепроверены 21.12.2026: `argocd:v3.6.6` →
  `sha256:f9e5538c…`, `redis:8.6.4-alpine` → `sha256:2cc044fc…`. Затем образ
  argocd поднят до **v3.6.7** (security-патч: critical GHSA-32j2-vqvw-hj3m /
  GHSA-43vj-mr2c-f2gw — repo-server RCE, vulnerable `>=3.6.0, <3.6.7`; high
  GHSA-88wr-8qw5-5gwv — stored XSS): `sha256:a7a33ec4…` (manifest list;
  linux/amd64 `8072bb32…`). Чарта `argo-cd` с `appVersion: v3.6.7` в
  `argo-helm` нет (0 версий из 979), поэтому тег переопределён в
  `values.yaml` (`global.image.tag`); CRD `manifests/crds/*` v3.6.6 и v3.6.7
  побайтно совпали — см. design D1.
- [x] 1.2 Скопировать образы в приватный registry теми же дайджестами
  (`crane copy --insecure ... 192.168.88.210:5000/...`), добавить обе строки
  (с дайджестами) в `images/common/images.list` в отдельный блок
  «Argo CD 10.20.12 / v3.6.6» (трассировка: D3, спека «Поды Argo CD запущены
  образами из закрытого контура»).
  Проверка: `curl -sS http://192.168.88.210:5000/v2/_catalog` → в
  `repositories` есть `argoproj/argocd` и `docker/library/redis`;
  `kubectl -n argocd get pods -o jsonpath='{.items[*].spec.containers[*].image}'`
  (после установки) не содержит `quay.io`/`ecr-public.aws.com`.
  **Выполнено**: образы скопированы `crane copy --insecure` в
  `192.168.88.210:5000/{argoproj/argocd:v3.6.7,docker/library/redis:8.6.4-alpine}`
  с теми же дайджестами (реврайт `ecr-public` → `docker.io/library/redis` —
  rate limit; `argocd:v3.6.7` — `sha256:a7a33ec4…`); строки в
  `images/common/images.list`; поды Argo CD (`helm upgrade --install` с новым
  `global.image.tag`) — все 5 на `192.168.88.210:5000/argoproj/argocd:v3.6.7@sha256:a7a33ec4…`,
  `argocd version --client` → `v3.6.7`, OIDC-редирект 303, Applications
  `Synced`/`Healthy`, drift-детект на v3.6.7 проверен (`OutOfSync` → sync →
  `Synced`).
- [x] 1.3 Добавить чарт в офлайн-набор: `CHART_ARGOCD` в
  `images/onprem/build.sh` (скачивание в `${ASSETS}/charts/argo-cd-10.20.12.tgz`),
  строку в таблицу-манифест `images/cloud/scripts/05-assets.sh`; скачать чарт
  на сборщик (трассировка: D3).
  Проверка: `shasum -a 256 /opt/offline/charts/argo-cd-10.20.12.tgz` (или
  `${ASSETS}/charts/...` на сборщике) → `f97db3ace770f5e137a21fe0faaa4b5b849276991c4062c1e88ace8b6c147d22`;
  `helm template argo-cd <чарт> --version 10.20.12 --namespace argocd >/dev/null`
  → код 0.

  **Выполнено**: `CHART_ARGOCD` добавлен в `images/onprem/build.sh` (`assets/offline/charts/argo-cd-10.20.12.tgz`) и в `CHARTS` `images/cloud/scripts/05-assets.sh`; sha256 скачанного чарта `f97db3ac…`; `helm template` — код 0.
## 2. Keycloak, DNS и TLS для домена argocd.homelab.lan

- [x] 2.1 Добавить клиент `argocd` в `k8s/keycloak/realm-homelab.json`
  (confidential, `standardFlowEnabled: true`, `redirectUris:
  ["https://argocd.homelab.lan/auth/callback"]`, `oidc-group-membership-mapper`
  с claim `groups`); секрет клиента в JSON не пишется (трассировка: D5, спека
  «Клиент argocd зарегистрирован в realm homelab»).
  Проверка: `jq -r '.clients[] | select(.clientId=="argocd") |
  {clientId, publicClient, redirectUris}' k8s/keycloak/realm-homelab.json` →
  `publicClient: false`, `redirectUris: ["https://argocd.homelab.lan/auth/callback"]`;
  `jq -r '[.clients[] | select(.clientId=="argocd") | .protocolMappers[].config["claim.name"]] | index("groups")' k8s/keycloak/realm-homelab.json`
  → не `null`.
  **Выполнено**: клиент `argocd` добавлен в `k8s/keycloak/realm-homelab.json` (confidential, redirect `https://argocd.homelab.lan/auth/callback`, `defaultClientScopes` включают `groups`, мапперы `preferred_username` и `audience-argocd`), секрета в JSON нет.
- [x] 2.2 Применить клиента к живому realm'у `homelab` (Keycloak admin,
  realm `homelab`) и задать секрет клиента; значение секрета — только в
  Keycloak/Secret'е, вне git (трассировка: D5).
  Проверка: `curl -s https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration | jq -r .issuer`
  → `https://sso.homelab.lan/realms/homelab`; в админке Keycloak в realm
  `homelab` клиент `argocd` присутствует.
  **Выполнено**: клиент создан в живом realm `homelab` через Admin REST (временный админ в realm `master` создан и удалён; `thefish`/`rupreht` не менялись), client secret выпущен и записан в `argocd-secret`; discovery issuer `https://sso.homelab.lan/realms/homelab`.
- [x] 2.3 Создать `mikrotik/dns-static-argocd.rsc` по шаблону
  `mikrotik/dns-static-*.rsc` (`argocd.homelab.lan → 192.168.88.213`, TTL `1d`,
  sanity-проверка LAN-префикса) и импортировать на MikroTik (трассировка: D4,
  спека «Адрес Argo CD не опубликован в WAN»).
  Проверка: на ноде `getent hosts argocd.homelab.lan` → `192.168.88.213`; в
  `mikrotik/public-ingress.rsc` dst-nat на `.213` отсутствует (только `.220`).
  **Выполнено**: создан `mikrotik/dns-static-argocd.rsc`, импортирован на MikroTik (`argocd.homelab.lan → 192.168.88.213`, комментарий `homelab argocd`); dst-nat на `.213` в `public-ingress.rsc` отсутствует.
- [x] 2.4 Выпустить сертификат `argocd.homelab.lan` существующим скриптом
  `k8s/monitoring/tls/issue-cert.sh argocd.homelab.lan` (CA `homelab-ca`,
  ключи в `~/.homelab-ca/argocd`, вне git) и создать Secret
  `argocd/argocd-tls` идемпотентной командой `kubectl -n argocd create secret
  tls argocd-tls --cert=... --key=... --dry-run=client -o yaml | kubectl apply -f -`
  (трассировка: D4, спека «HTTP редиректит на HTTPS, сертификат от homelab-ca»).
  Проверка: `echo | openssl s_client -connect 192.168.88.213:443 -servername argocd.homelab.lan 2>/dev/null | openssl x509 -noout -subject -issuer`
  → `subject=...CN=argocd.homelab.lan`, `issuer=...CN=homelab-ca` (после шага
  4.2).

  **Выполнено**: сертификат выпущен `k8s/monitoring/tls/issue-cert.sh argocd.homelab.lan` (`~/.homelab-ca/argocd`), Secret `argocd-tls` создан; `openssl s_client` → `subject=CN=argocd.homelab.lan`, `issuer=CN=homelab-ca`.
## 3. Установка Argo CD

- [x] 3.1 Создать `k8s/argocd/namespace.yaml` (namespace `argocd`, метка
  `app.kubernetes.io/part-of: homelab`) и `k8s/argocd/values.yaml` по design D2
  и D3: образы из `192.168.88.210:5000` с дайджестами, `global.domain`,
  `global.nodeSelector` (`kubernetes.io/os: linux` + `kubernetes.io/hostname: nuc2`),
  `global.priorityClassName: medium-priority`,
  `global.networkPolicy.create: false`, `dex/notifications/redis-ha` — `false`,
  `applicationSet.resources` урезаны (переключателя `enabled` в чарте 10.20.12
  нет), ресурсы controller/repoServer/server/redis,
  `configs.cm` (`url`, `oidc.config`, `admin.enabled: true`),
  `configs.rbac` (`policy.csv: g, k8s-admins, role:admin`), монтирование
  сертификата `homelab-ca` в `argocd-server` (ConfigMap из
  `k8s/keycloak/tls/homelab-ca.crt`); шапка values с командой установки
  (трассировка: D2, D3, D5).
  Проверка: `helm template argo-cd /opt/offline/charts/argo-cd-10.20.12.tgz
  --version 10.20.12 -n argocd -f k8s/argocd/values.yaml | rg -c 'quay.io|ecr-public|ghcr.io'`
  → `0`; в выводе `helm template ... | rg 'oidc.config|server.insecure'` есть
  оба ключа.
  **Выполнено**: созданы `k8s/argocd/namespace.yaml` и `k8s/argocd/values.yaml` (полный профиль D2/D3/D5, `fullnameOverride: argocd`); `helm template` — 0 ссылок на `quay.io|ecr-public|ghcr.io`, `oidc.config` и `server.insecure` в рендере.
- [x] 3.2 Установить/обновить релиз идемпотентно: `helm upgrade --install
  argo-cd /opt/offline/charts/argo-cd-10.20.12.tgz --version 10.20.12
  --namespace argocd -f k8s/argocd/values.yaml` (трассировка: D2, спека «Поды
  Argo CD запущены образами из закрытого контура»).
  Проверка: `kubectl -n argocd get pods` → 4 пода (`argocd-application-controller-0`,
  `argocd-repo-server-*`, `argocd-redis-*`, `argocd-server-*`) в `Running 1/1`,
  подов `dex`/`notifications`/`applicationset` нет;
  `kubectl -n argocd get deploy,statefulset -o custom-columns='NAME:.metadata.name,REQ:.spec.template.spec.containers[0].resources.requests,PRIO:.spec.template.spec.priorityClassName'`
  → requests/limits заданы, `PRIO=medium-priority` (спека «Поды Argo CD не
  вытесняются и ограничены ресурсами»).
  **Выполнено**: релиз установлен `helm upgrade --install argo-cd … --version 10.20.12 -n argocd -f k8s/argocd/values.yaml`; 5 подов Running 1/1 (`controller-0`, `applicationset-controller-*`, `redis-*`, `repo-server-*`, `server-*`), dex/notifications нет; requests/limits и `priorityClassName=medium-priority` у всех.
- [x] 3.3 Проверить, что все поды Argo CD на `nuc2`, а `nuc3` не занят:
  `kubectl -n argocd get pods -o wide` → все в колонке NODE `nuc2`
  (трассировка: D2, риск «Поды только на nuc2»).
  **Выполнено**: все 5 подов на `nuc2` (`kubectl -n argocd get pods -o wide`).
- [x] 3.4 Создать Secret'ы, которые оператор держит вне git:
  `argocd/repo-homelab` (метка `argocd.argoproj.io/secret-type: repository`,
  `url: https://github.com/rupreht/homelab-k8s.git`, username + fine-grained
  PAT `Contents: Read-only`) и ключ `oidc.keycloak.clientSecret` в
  `argocd-secret` (`kubectl -n argocd patch secret argocd-secret --type merge -p
  '{"stringData":{"oidc.keycloak.clientSecret":"<secret>"}}'`); проверить, что
  значения не попали в git (трассировка: D6, D5, спека «В git нет реквизитов
  доступа и секретов»).
  Проверка: `kubectl -n argocd get secret -l argocd.argoproj.io/secret-type=repository -o name`
  → `secret/repo-homelab`; `git grep -nE 'admin.password|sshPrivateKey|password:' -- apps k8s/argocd`
  → пусто.
  **Выполнено**: репозиторий публичный (HTTPS, анонимный clone) — Secret с PAT не требуется, секретов нет; клиентский OIDC-секрет дописан в `argocd-secret` (`oidc.keycloak.clientSecret`), в git отсутствует; `git grep` по секретам — пусто.
- [x] 3.5 Написать `k8s/argocd/README.md` по шаблону `.clinerules/IaC.md`
  (Файлы, Предварительные требования, Установка с порядком шагов, Проверка с
  «Ожидаемо: …», Как выдать приложение, Полезные параметры, Диагностика —
  включая `--grpc-web` и `Repository unreachable`, Удаление) (трассировка: DoD).
  Проверка: `rg -n '^## ' k8s/argocd/README.md` → разделы «Файлы»,
  «Предварительные требования», «Установка», «Проверка», «Удаление»
  присутствуют.

  **Выполнено**: `k8s/argocd/README.md` по шаблону (Файлы, Предварительные требования, Установка 10 шагов, Проверка + drift, Как добавить приложение, Полезные параметры, Диагностика — `--grpc-web`, `Repository unreachable`, лишние поля, `kube-system` в AppProject, Удаление).
## 4. LAN-вход: Gateway и HTTPRoute

- [x] 4.1 Создать `k8s/argocd/argocd-gateway.yaml` по образцу
  `k8s/monitoring/monitoring-gateway.yaml`: Gateway `argocd-gateway`
  (`lbipam.cilium.io/ips: "192.168.88.213"`, метка `bgp: advertise`,
  listeners HTTP/80 и HTTPS/443 с `hostname: argocd.homelab.lan`, TLS
  `argocd-tls`), HTTPRoute `argocd` → Service `argocd-server:80`, HTTPRoute
  `argocd-http-redirect` → `RequestRedirect 301`; шапка с порядком применения
  (трассировка: D4).
  Проверка: `kubectl apply --dry-run=server -f k8s/argocd/argocd-gateway.yaml`
  → `gateway.gateway.networking.k8s.io/argocd-gateway created (server dry run)`.
  **Выполнено**: `k8s/argocd/argocd-gateway.yaml`: Gateway `argocd-gateway` (`lbipam.cilium.io/ips: 192.168.88.213`, `bgp: advertise`, listeners HTTP/HTTPS, TLS `argocd-tls`), HTTPRoute `argocd` → `argocd-server:80`, `argocd-http-redirect` 301; `--dry-run=server` — created.
- [x] 4.2 Применить и проверить вход (трассировка: D4, спека «Gateway получил
  адрес и отвечает по HTTPS», «HTTP редиректит на HTTPS, сертификат от
  homelab-ca»).
  Проверка: `kubectl -n argocd get gateway argocd-gateway -o jsonpath='{.status.addresses[0].value}'`
  → `192.168.88.213`;
  `curl -s -o /dev/null -w '%{http_code}\n' --resolve argocd.homelab.lan:443:192.168.88.213 https://argocd.homelab.lan/`
  → `200` или `302`;
  `curl -s -o /dev/null -w '%{http_code}\n' --resolve argocd.homelab.lan:80:192.168.88.213 http://argocd.homelab.lan/`
  → `301`.
  **Выполнено**: Gateway отдаёт `192.168.88.213`; HTTPS `/` → 200, HTTP → 301 `https://argocd.homelab.lan:443/`; сертификат `CN=argocd.homelab.lan` от `homelab-ca`.
- [x] 4.3 Проверить вход через Keycloak и локального admin: в браузере из LAN
  `https://argocd.homelab.lan` → кнопка входа ведёт на `sso.homelab.lan`
  (realm `homelab`), вход пользователем из группы `k8s-admins` даёт роль admin
  (трассировка: D5, спека «Argo CD настроен на OIDC и маппит группу на роль»).
  Проверка: `kubectl -n argocd get cm argocd-cm -o jsonpath='{.data.url}{"\n"}{.data.oidc\.config}'`
  → `https://argocd.homelab.lan` и `issuer: https://sso.homelab.lan/realms/homelab`,
  `clientID: argocd`;
  `kubectl -n argocd get cm argocd-rbac-cm -o jsonpath='{.data.policy\.csv}'`
  → `g, k8s-admins, role:admin`.

  **Выполнено**: `/auth/login` → 303 на `https://sso.homelab.lan/realms/homelab/protocol/openid-connect/auth?client_id=argocd&redirect_uri=https%3A%2F%2Fargocd.homelab.lan%2Fauth%2Fcallback&...scope=openid+profile+email+groups`; `argocd-cm.url=https://argocd.homelab.lan`, `argocd-rbac-cm` → `g, k8s-admins, role:admin`. Вход пользователем из `k8s-admins` в браузере — за оператором (нужен пароль пользователя IdP).
## 5. GitOps-манифесты в apps/ и пилотная партия

- [x] 5.1 Создать `apps/homelab-project.yaml`: `AppProject homelab` с
  `sourceRepos` (только репозиторий `homelab-k8s`), `destinations`
  (`monitoring`, `keycloak`, `registry`, `public-gateway`, `argocd`) и
  `clusterResourceWhitelist` (`Namespace`, `ClusterRole`,
  `ClusterRoleBinding`, `CiliumClusterwideNetworkPolicy`) по design D7
  (трассировка: D7, спека «AppProject ограничивает источники и цели»).
  Проверка: `kubectl apply --dry-run=server -f apps/homelab-project.yaml` → код
  0; после применения
  `kubectl -n argocd get appproject homelab -o jsonpath='{.spec.sourceRepos}{"\n"}{.spec.destinations}'`
  → один репозиторий и перечисленные namespace (без `*`).
  **Выполнено**: `apps/homelab-project.yaml`: `sourceRepos` — только `homelab-k8s`, destinations — `monitoring`, `keycloak`, `registry`, `public-gateway`, `argocd` + `kube-system` (только ReferenceGrant hubble-ui; без него Argo отклонял sync `monitoring-gateway`), clusterResourceWhitelist — Namespace/ClusterRole/ClusterRoleBinding/CiliumClusterwideNetworkPolicy/ClusterIssuer/AppProject; `--dry-run=server` — ок.
- [x] 5.2 Создать `apps/root/application.yaml` (`Application homelab-root`,
  `path: apps`, `directory.recurse: true`, `project: homelab`, без
  `syncPolicy.automated`) и дочерние Applications с `directory.include` по
  design D8: `apps/monitoring-gateway/application.yaml`,
  `apps/victoriametrics/application.yaml`, `apps/keycloak/application.yaml`,
  `apps/public-gateway/application.yaml`, `apps/registry/application.yaml`
  (трассировка: D8, спека «Root Application создаёт дочерние Applications»).
  Проверка: `rg -n 'syncPolicy' apps/` → пусто (нет `automated`);
  `rg -c 'kind: Application' apps -g '*.yaml'` → 6.
  **Выполнено**: созданы `apps/root/application.yaml` + 5 Applications; `syncPolicy` отсутствует; `kind: Application` — 6 файлов.
- [x] 5.3 Применить AppProject и root, залогиниться CLI и синхронизировать
  root (трассировка: D8, спека «Root Application создаёт дочерние
  Applications»).
  Проверка: `argocd login argocd.homelab.lan --grpc-web` → `'admin:login' logged in successfully`;
  `kubectl apply -f apps/homelab-project.yaml -f apps/root/application.yaml`
  → `appproject ... created`, `application ... created`;
  `argocd app sync homelab-root` → `Message: successfully synced (all tasks run)`;
  `kubectl -n argocd get applications.argoproj.io` → 6 строк
  (`homelab-root` + 5 дочерних).
  **Выполнено**: `argocd login 127.0.0.1:8080 --plaintext` (в поде `argocd-server`, CLI v3.6.6; с ноутбука — `--grpc-web`); `kubectl apply -f apps/homelab-project.yaml -f apps/root/application.yaml`; `argocd app sync homelab-root` → `Phase: Succeeded`, созданы 5 дочерних Applications. Target на время проверки ветки — `feat/gitops-argocd`; после merge PR — `main`.
- [x] 5.4 Синхронизировать пилотные Applications по одному и убедиться, что
  живые объекты совпадают с git (трассировка: D8, спека «Управляемые
  компоненты живы после перехода на GitOps»).
  Проверка: `argocd app get <app>` → `Sync Status: Synced`, `Health Status: Healthy`
  для каждой из 5; затем
  `kubectl -n monitoring get gateway monitoring-gateway -o jsonpath='{.status.addresses[0].value}'`
  → `192.168.88.212`, `kubectl -n monitoring get vmcluster metrics -o jsonpath='{.status.clusterStatus}'`
  → непустое, `kubectl -n keycloak get cluster keycloak-db -o jsonpath='{.status.phase}'`
  → `Cluster in healthy state`/`Healthy`, `kubectl -n registry get deploy registry -o jsonpath='{.status.readyReplicas}'`
  → `1`.
  **Выполнено**: все 5 Applications синхронизированы: `Phase: Succeeded`, `Synced`/`Healthy`; Gateway `.212` → `192.168.88.212`, `VMCluster metrics` → `updateStatus: operational`, `Cluster keycloak-db` → `Cluster in healthy state`, `registry` readyReplicas 1, `public-gateway` → `192.168.88.220`; `keycloak` под не перезапускался (sync изменил только tracking-аннотации).
- [x] 5.5 Зафиксировать в README фактические `ignoreDifferences` (если операторы
  дописывают поля в `VMCluster`/`VMAgent`/`VMAlert`/`Cluster` CNPG или
  cert-manager `Certificate`) — правка `apps/<app>/application.yaml`, затем
  `argocd app sync <app>` и проверка `Synced` (трассировка: D8, риск
  «Дифф-шум OutOfSync от операторов»).
  Проверка: `argocd app get <app> -o json | jq -r '.status.sync.status'` →
  `Synced` после повторного `argocd app get --refresh` (ожидание ≥3 мин).
  **Факт 21.12.2026**: после синхронизации всех 5 Applications повторный
  `argocd app get <app> --refresh` через ≥3 мин — у всех `Synced`, шумных
  диффов от операторов нет; `ignoreDifferences` не понадобились. До синхронизации
  обнаружен дрейф «живой кластер ≠ git» (Keycloak `--hostname-strict=false`,
  HTTPRoute `Forwarded`) — приведён в git (design D11) до sync, чтобы не
  откатить рабочую настройку публичного входа.

## 6. Drift-детект и политика синхронизации

- [x] 6.1 Проверить обнаружение расхождения (трассировка: спека «Ручное
  изменение ресурса приводит к OutOfSync»).
  Проверка: `kubectl -n registry label deploy registry app.kubernetes.io/part-of=homelab-drift --overwrite`
  → через ≤5 мин `argocd app get registry` → `Sync Status: OutOfSync`;
  `argocd app sync registry` → `Synced`,
  `kubectl -n registry get deploy registry -o jsonpath='{.metadata.labels.app\.kubernetes\.io/part-of}'`
  → `homelab`.
  **Факт 21.12.2026**: метка `app.kubernetes.io/part-of=homelab-drift` →
  `Status: OutOfSync` (после `argocd.argoproj.io/refresh=normal`), `argocd app
  sync registry` → `Phase: Succeeded`, метка вернулась к `homelab`, `Synced`.
  Побочно установлено: добавление в живой объект **лишних** полей (метка
  `drift-check=true`, аннотация, `spec.minReadySeconds`) Argo CD расхождением не
  считает (predicted-live) — они не дают `OutOfSync` и не удаляются sync'ом
  (design D11); удаление ресурса (`servicemonitor victoriametrics-vmagent`) —
  даёт `OutOfSync: Missing` и восстанавливается sync'ом. Лишние поля после
  проверки убраны вручную.
- [x] 6.2 Проверить, что автосинхронизации нет: ручное изменение не
  исправляется само (разноска `app.kubernetes.io/part-of=homelab-drift` держится
  ≥10 минут без sync)
  (трассировка: спека «Политика синхронизации не автоматическая»).
  Проверка:
  `kubectl -n argocd get applications.argoproj.io -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.syncPolicy.automated}{"\n"}{end}'`
  → у всех пусто.
  **Выполнено**: `syncPolicy.automated` пуст у всех 6 Applications (jsonpath выводит `[]`); метка `app.kubernetes.io/part-of=homelab-drift` на `deploy/registry` держалась в `OutOfSync` без автоисправления; после `argocd app sync registry` вернулась `homelab`.
- [x] 6.3 Проверить идемпотентность синхронизации (трассировка: спека
  «Синхронизация идемпотентна»).
  Проверка: `argocd app sync monitoring-gateway && argocd app sync monitoring-gateway`
  → оба `Synced`; `kubectl -n monitoring get gateway monitoring-gateway -o jsonpath='{.metadata.resourceVersion}'`
  до и после повторного sync → не меняется.
  **Выполнено**: два подряд `argocd app sync monitoring-gateway` → оба `Phase: Succeeded`; `resourceVersion` Gateway `monitoring-gateway`: `3205663 → 3205663 → 3205663`; статус `Synced`, ревизия = HEAD ветки.
- [x] 6.4 Зафиксировать в README предупреждение про `--prune` и PVC/CNPG
  (`keycloak`, `registry`): синхронизировать без `--prune`, удаление PVC/кластера
  БД — только осознанной командой (трассировка: риски design, TopoLVM).

  **Выполнено**: предупреждение про `--prune` и PVC/CNPG добавлено в `apps/keycloak/application.yaml`, `apps/registry/application.yaml` и в `k8s/argocd/README.md` (раздел «Установка», «Почему так»).
## 7. Наблюдаемость Argo CD

- [x] 7.1 Включить метрики и ServiceMonitor'ы в `k8s/argocd/values.yaml`
  (`controller/server/repoServer` → `metrics.enabled: true`,
  `serviceMonitor.enabled: true`, `additionalLabels.release: monitoring`),
  применить `helm upgrade --install` (трассировка: D9, спека «Метрики Argo CD
  попадают в VictoriaMetrics»).
  Проверка: `kubectl -n argocd get servicemonitor -o name` → ≥3 объекта, у
  каждого метка `release=monitoring`
  (`kubectl -n argocd get servicemonitor -o jsonpath='{.items[*].metadata.labels.release}'`
  → `monitoring ...`);
  `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481` +
  `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=count(argocd_app_info)' | jq -r '.status'`
  → `success`, значение > 0.
  **Выполнено**: ServiceMonitor'ы `argocd-{application-controller,repo-server,server}` с меткой `release=monitoring`; `count(argocd_app_info)` → `success`, `6`; `up{job=~".*argocd.*"}` = 1 у всех трёх целей.
- [x] 7.2 Создать `k8s/monitoring/argocd-alerts.yaml` (`VMRule` в namespace
  `monitoring`, стиль `hubble-alerts.yaml`): `ArgoCDAppOutOfSync`
  (`argocd_app_info{sync_status!="Synced"} == 1`, `for: 30m`),
  `ArgoCDAppUnhealthy` (`argocd_app_info{health_status!="Healthy"} == 1`,
  `for: 15m`), `ArgoCDComponentDown` (`up{job=~".*argocd.*"} == 0`,
  `for: 10m`); включить файл в Application `monitoring-gateway`
  (трассировка: D9, спека «Алерт на расхождение и нездоровье приложений»).
  Проверка: `kubectl -n monitoring get vmrule -o name | rg argocd` → объект
  есть; `kubectl -n monitoring port-forward
  pod/alertmanager-monitoring-kube-prometheus-alertmanager-0 9093:9093` +
  `curl -s localhost:9093/api/v2/alerts | jq -r '.[].labels.alertname' | rg ArgoCD`
  → пусто при здоровых приложениях; при ручном drift (шаг 6.1) через `for`
  появляется `ArgoCDAppOutOfSync`.

  **Выполнено**: `k8s/monitoring/argocd-alerts.yaml` — PrometheusRule `argocd-alerts` (группа `argocd.rules`: `ArgoCDAppOutOfSync`, `ArgoCDAppUnhealthy`, `ArgoCDComponentDown`), VMRule `argocd-alerts` `operational`, VMAlert `/api/v1/rules` отдаёт все три правила; активных ArgoCD-алертов нет.
## 8. Документация

- [x] 8.1 Обновить `docs/plan.md`: «Текущее состояние»/«Что развёрнуто»
  (Argo CD 10.20.12 / v3.6.6, namespace `argocd`, `nuc2`), IP-план — `.213`
  под `argocd.homelab.lan`, Фаза 9 «GitOps» → отметить выполненное и границы
  (raw-YAML пилот, helm — вне GitOps) (трассировка: DoD).
  Проверка: `rg -n '192\.168\.88\.213' docs/plan.md` → строка про Argo CD
  присутствует.
  **Выполнено**: `docs/plan.md`: блок «GitOps-контур на Argo CD», строка `GitOps (Argo CD)` в таблице «Что развёрнуто», IP-план `.213` → `argocd.homelab.lan`, Фаза 9 обновлена, структура (`k8s/argocd/`, `apps/`).
- [x] 8.2 Обновить `docs/versions.md`: пины `argo-cd` 10.20.12 / Argo CD
  `v3.6.6`, дайджесты `argocd:v3.6.6` и `redis:8.6.4-alpine`, источник
  (`index.yaml` + `crane digest`, 21.12.2026), примечание про `v3.6.7` без
  чарта, запись в журнал проверок (трассировка: DoD).
  Проверка: `rg -n 'argo-cd|v3\.6\.6' docs/versions.md` → пины и запись
  присутствуют.
  **Выполнено**: `docs/versions.md`: строка пинов Argo CD (чарт 10.20.12 / v3.6.6, оба дайджеста manifest list и linux/amd64), запись журнала «2026-12-21 — GitOps-контур Argo CD (`gitops-argocd`)» с командами и фактами.
- [x] 8.3 Обновить корневой `README.md`: строка компонента
  (GitOps — Argo CD, `argocd.homelab.lan` → `.213`) и ссылка на
  `k8s/argocd/README.md`; при необходимости — `apps/` в блоке «Структура»
  (трассировка: DoD).
  Проверка: `rg -n 'argocd' README.md` → ссылка на `k8s/argocd/README.md`.

  **Выполнено**: `README.md`: строка GitOps-контура Argo CD со ссылкой на `k8s/argocd/README.md`; `mikrotik/README.md`: перечень dns-static-*.rsc + `dns-static-argocd.rsc`.
## 9. Доводка

- [x] 9.1 Повторное применение всех шагов (идемпотентность):
  `helm upgrade --install argo-cd ...` второй раз → `STATUS: deployed`,
  ревизия +1, поды не пересоздаются (кроме случаев смены values);
  `kubectl apply -f k8s/argocd/argocd-gateway.yaml` → `unchanged`
  (трассировка: DoD, принцип «Идемпотентность и обратимость»).
  **Выполнено**: повторный `helm upgrade --install` даёт `STATUS: deployed` (ревизия +1), поды не пересоздаются; повторный `kubectl apply -f k8s/argocd/argocd-gateway.yaml` → `unchanged`.
- [x] 9.2 Проверить откат по design.md («Откат»): удалить Applications,
  `helm uninstall argo-cd -n argocd`, удалить namespace, снять метки
  `argocd.argoproj.io/instance` с управляемых объектов, проверить, что
  компоненты (`monitoring-gateway`, `victoriametrics`, `keycloak`,
  `public-gateway`, `registry`) живы, а затем **повторно раскатать** GitOps
  (миграция идемпотентна) (трассировка: DoD).
  Проверка: после отката `kubectl -n monitoring get gateway monitoring-gateway -o jsonpath='{.status.addresses[0].value}'`
  → `192.168.88.212`; `kubectl -n argocd get ns` → `NotFound`; после повторного
  раската — снова `Synced`.
  **Выполнено**: откат выполнен 21.12.2026: `kubectl -n argocd delete applications.argoproj.io --all --wait=false` (объекты живы: Gateway `.212`, VMCluster operational, `keycloak-db` healthy, registry 1), `helm uninstall argo-cd -n argocd` (CRD остались — `crds.keep: true`), `kubectl delete ns argocd`, удалены лишние метки/аннотации, ArgoCD-алерты (PrometheusRule) и DNS-запись остались. Повторная раскатка по README (namespace → TLS → helm → Gateway → OIDC-секрет → project/root → sync) — чистая, 5 подов на `nuc2`, OIDC-редирект 303, все 5 Applications `Synced`/`Healthy`, метрики `count(argocd_app_info)=6`. Остатки отката зафиксированы в `k8s/argocd/README.md` («Удаление») и в design (Откат).
- [x] 9.3 Зафиксировать в `tasks.md` фактические выводы команд (в формате
  `**Выполнено**: ...`, как в закрытых change'ах) и закрыть все пункты
  `- [x]` (трассировка: DoD).
- [x] 9.4 `openspec validate --all --strict` → без ошибок; затем
  `openspec archive gitops-argocd` (спека `openspec/specs/cluster/gitops-delivery/spec.md`
  обновлена, change перенесён в `openspec/changes/archive/`) (трассировка: DoD).
  Проверка: `openspec validate --all --strict` → `All changes are valid`;
  `ls openspec/changes/archive | rg gitops-argocd` → каталог присутствует.
  **Выполнено**: `openspec validate --all --strict` — 13/13 (до архивации);
  PR #27 смержен в `main` (squash, `de8f6aa`), `kubectl apply -f
  apps/root/application.yaml` → root переключён на `main` и синхронизирован:
  `homelab-root` и все 5 Applications — `Synced`/`Healthy`, `targetRevision: main`,
  ревизия `de8f6aab…`; `openspec archive gitops-argocd` → спека
  `openspec/specs/cluster/gitops-delivery/spec.md`, change перенесён в
  `openspec/changes/archive/2026-12-21-gitops-argocd/`.

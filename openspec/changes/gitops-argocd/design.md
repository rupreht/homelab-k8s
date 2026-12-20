# Design

## Context

См. proposal.md — Why. Фактическое состояние (сверено 21.12.2026):

- Кластер: 3 ноды (все control-plane + worker), kubeadm v1.36.8, etcd-кворум
  2/3, Cilium 1.20.5 (LB IPAM пул `192.168.88.200–240`, BGP Control Plane,
  Gateway API v1.6.3), TopoLVM 0.43.0 (локальные тома, репликации нет),
  приватный registry `192.168.88.210:5000` (`registry:2.8.3`, PVC 20Gi на
  `nuc3`).
- Занятые LB-IP (`kubectl get svc -A`): `.210` registry, `.211` keycloak
  (`keycloak-gateway`), `.212` monitoring (`monitoring-gateway`), `.220`
  public-gateway. **`192.168.88.213` свободен** — берём под Argo CD.
- Namespace `argocd` отсутствует; `apps/` пуст (каталог зарезервирован
  `.clinerules/IaC.md`, §6).
- Ёмкость и размещение (запросы подов, `kubectl get pods -A -o json`):
  `nuc1` 8 CPU / 12.0 GiB, requests 2.42 CPU / 3.41 GiB; `nuc2` 8 CPU /
  16.1 GiB, requests 2.01 CPU / 2.80 GiB (живое потребление ≈33%);
  `nuc3` 4 CPU / 3.9 GiB, requests 1.60 CPU / 1.67 GiB (65%). Свободный запас
  — `nuc2`.
- Keycloak: realm `homelab`, issuer `https://sso.homelab.lan/realms/homelab`,
  клиенты — только `kubernetes` (public); группы `k8s-admins`,
  `k8s-postgresql-cnpg-clients` (`k8s/keycloak/realm-homelab.json`). TLS IdP —
  от лабораторного CA `homelab-ca` (публичный сертификат в git —
  `k8s/keycloak/tls/homelab-ca.crt`, доверие CA установлено на нодах и
  ноутбуках; в подах — нет).
- Внешний вход в кластер: `https://argocd.homelab.lan` должен работать только
  из LAN (как Grafana/Alertmanager/Hubble на `.212`), WAN-публикация — только
  `.220` (public-gateway).
- Сеть из кластера: `quay.io`/`ghcr.io` недоступны (см.
  `k8s/monitoring/README.md`, «Диагностика»), поэтому новые образы доставляются
  через приватный registry `192.168.88.210:5000` (`crane copy --insecure`, те
  же дайджесты) и/или `images/common/images.list`; `github.com` по HTTPS из
  кластера доступен (подтверждено оператором 21.12.2026) — это и есть канал
  доставки git-репозитория в `repo-server`.
- Helm-релизы применяются вручную (`helm upgrade --install -f values.yaml`),
  raw-YAML манифесты — `kubectl apply -f k8s/<...>`; секреты (TLS, пароли,
  токены) создаёт оператор вне git.

## Goals / Non-Goals

**Goals:**

- GitOps-контур для пост-bootstrap raw-YAML манифестов: git — источник истины,
  Argo CD показывает `Synced`/`OutOfSync` и разницу по каждому полю;
- контроллер работает из закрытого контура (образы — приватный registry /
  локальный containerd, чарт — офлайн-набор узлов);
- вход людей через Keycloak OIDC (группа `k8s-admins` → `role:admin`), LAN-only
  HTTPS на свободном LB-IP `.213` с сертификатом `homelab-ca`;
- первая партия компонентов приведена под управление Argo CD без изменения их
  живого состояния (Synced = «как есть сейчас»);
- задел для доставки будущих приложений: контракт `apps/<app>/` и AppProject.

**Non-Goals:**

- helm-релизы существующих компонентов и доставка сторонних чартов для Argo CD
  (вендоринг/OCI) — отдельный change;
- автосинхронизация, `selfHeal`, `prune` — только вручную, отдельным решением
  после пилота;
- bootstrap-слой (kube-vip, priority-classes, k8s/access, images, mikrotik),
  CR Cilium (BGP/LB IPAM/L2) — не под Argo CD;
- управление секретами (Sealed Secrets/SOPS/External Secrets);
- self-management Argo CD, ApplicationSet, notifications, dex, multi-cluster,
  RBAC для тенантов `dev-*`.

## Decisions

### D1. Пины версий: чарт `argo-cd` 10.20.12 / образ Argo CD `v3.6.7`

Источник (проверено 21.12.2026):

- `curl -s https://api.github.com/repos/argoproj/argo-cd/releases/latest` →
  `tag_name: v3.6.7`, `published_at: 2026-12-15T17:59:32Z`,
  `prerelease: false`;
- `curl -s https://argoproj.github.io/argo-helm/index.yaml` → 979 версий
  чарта `argo-cd`, последняя — **10.20.12** (`created 2026-12-14`), её
  `appVersion` — **v3.6.6**; версии чарта с `appVersion: v3.6.7` в индексе
  нет;
- чарт `argo-cd-10.20.12.tgz`:
  `https://github.com/argoproj/argo-helm/releases/download/argo-cd-10.20.12/argo-cd-10.20.12.tgz`,
  sha256 `f97db3ace770f5e137a21fe0faaa4b5b849276991c4062c1e88ace8b6c147d22`
  (из `index.yaml`), размер 253 205 байт; `Chart.yaml`:
  `kubeVersion: '>=1.25.0-0'` (кластер 1.36.8 — совместимо),
  `dependencies: redis-ha 4.38.0` (condition `redis-ha.enabled`).

Образ — **v3.6.7** (`crane digest quay.io/argoproj/argocd:v3.6.7` →
`sha256:a7a33ec4006a976e962585ba7333777e5c065ba92e7860b4d5f8a91f6e826910`,
linux/amd64 `sha256:8072bb32c65a4a95321c0fbb987924acdfe5ac7b5c4f00895e7ab7bd200e00f2`),
тег переопределён явно в `values.yaml` (`global.image.tag`), потому что
**v3.6.7 — security-релиз** (15.12.2026): закрывает critical
GHSA-32j2-vqvw-hj3m («Symlinks into .git let a repository run commands on the
repo-server») и GHSA-43vj-mr2c-f2gw («A Kustomize Helm release name can run
commands in the repo-server»), vulnerable `>=3.6.0, <3.6.7`, плюс high
GHSA-88wr-8qw5-5gwv (stored XSS в status badge) — в 3.6.6 (appVersion чарта)
все они открыты.

Почему переопределение тега под чартом 10.20.12 безопасно (проверено
21.12.2026):
- CRD `manifests/crds/{application,appproject,applicationset}-crd.yaml` между
  v3.6.6 и v3.6.7 побайтно совпадают (sha256 `9fd0da3e…`, `084150a2…`,
  `98012884…`) — чартовые CRD менять не нужно;
- патч-релиз 3.6.7 меняет поведение кода (repo-server/GPG/helm/status-badge),
  а не контракт деплоя; шаблоны чарта 10.20.12 используют `appVersion` только
  как дефолтный тег образа (`argo-cd.defaultTag`), при заданном
  `global.image.tag` он не применяется; метка `app.kubernetes.io/version`
  получает v3.6.7;
- `helm template` с values рендерит 6 образов
  `192.168.88.210:5000/argoproj/argocd:v3.6.7@sha256:a7a33ec4…`, после
  `helm upgrade --install` все 5 подов работают на этом дайджесте,
  `argocd version --client` → `v3.6.7`, OIDC-редирект и Applications живы.

Когда чарт `argo-helm` выпустит версию с `appVersion: v3.6.7` — обновить
чарт по обычному патч-change (чарт + дайджест, `docs/versions.md`); до этого
действует пин «чарт 10.20.12 + образ v3.6.7».

### D2. Профиль: без dex, notifications, redis-ha (applicationSet — урезан)

Значения (в `k8s/argocd/values.yaml`, имена из `values.yaml` чарта 10.20.12):

| Параметр | Значение | Почему |
| --- | --- | --- |
| `dex.enabled` | `false` | вход через Keycloak OIDC напрямую (`configs.cm.oidc.config`), dex — лишний IdP-прокси и под |
| `notifications.enabled` | `false` | уведомления не нужны (алерты идут через VMAlert → Alertmanager) |
| `applicationSet.resources` | requests `50m`/`64Mi`, limits `200m`/`128Mi` | в чарте 10.20.12 у подового шаблона applicationSet **нет** переключателя `enabled` (проверено: `rg 'applicationSet\.enabled'` по чарту — пусто, под рендерится всегда); ApplicationSet'ы не используются, контроллер просто работает с минимальными ресурсами |
| `redis-ha.enabled` | `false` | один кластер → single redis Deployment (дефолт чарта) |
| `commitServer.enabled` | `false` (дефолт) | не используется |
| `controller.replicas` | `1` | один кластер, шардирования нет; второй под только съест память `nuc3`-класса |
| `repoServer.replicas` | `1` | один репозиторий, 2 приложения-пилота |
| `server.replicas` | `1` | LAN-only, один оператор |
| `controller.resources` | requests `200m`/`256Mi`, limits `500m`/`512Mi` | по факту потребления Argo CD в малом кластере; лимит защищает ноды |
| `repoServer.resources` | requests `200m`/`256Mi`, limits `500m`/`512Mi` | `helm template`/kustomize + клон репозитория |
| `server.resources` | requests `100m`/`128Mi`, limits `300m`/`256Mi` | UI/API |
| `redis.resources` | requests `50m`/`64Mi`, limits `200m`/`128Mi` | кэш ревизий |
| `global.nodeSelector` | `kubernetes.io/os: linux` + `kubernetes.io/hostname: nuc2` | дефолт чарта — `kubernetes.io/os: linux`, поэтому метка ОС сохраняется; `nuc2` — наибольший запас памяти (16 GiB, запросы 2.8 GiB); `nuc3` не трогаем (4 CPU/3.9 GiB) |
| `global.domain` | `argocd.homelab.lan` | согласовано с `url` в `argocd-cm` (используется чартом для ingress/SSO-ссылок) |
| `global.networkPolicy.create` | `false` | NetworkPolicy чарта разрешают трафик только из своего namespace и metrics-namespace, а к `argocd-server:80` идёт Envoy Gateway Cilium из `kube-system` — есть риск перекрыть LAN-вход; доступ и так ограничен LAN-гейтвеем (GW `.213`, WAN нет) |
| `global.priorityClassName` / у компонентов | `medium-priority` | Argo CD не обслуживает трафик: при нехватке памяти его можно вытеснить без деградации кластера; `high-priority` оставлен Cilium/monitoring (`k8s/priority-classes/`) |
| `configs.cm.admin.enabled` | `true` | break-glass, если Keycloak/сеть недоступны; штатный вход — OIDC |
| `configs.params."server.insecure"` | `true` | TLS терминируется на Cilium Gateway, до `argocd-server:80` идёт plaintext внутри кластера (как у Grafana/Alertmanager на `.212`) |

Суммарные requests Argo CD ≈ `550m` CPU / `704Mi` памяти — `nuc2` выдерживает с
большим запасом.

CRD `Application`, `AppProject`, `ApplicationSet` чарт ставит из
`templates/crds/crd-*.yaml` под условием `crds.install: true`; `crds.keep: true`
(дефолт чарта) навешивает `helm.sh/resource-policy: keep`, поэтому `helm
uninstall` CRD **не** удаляет — они остаются после отката (см. «Откат»).
Имена ресурсов — канонические `argocd-*` (`argocd-server`, `argocd-repo-server`,
`argocd-application-controller-0`, `argocd-redis`): `fullnameOverride: argocd`
(без него релиз `argo-cd` дал бы `argo-cd-server`).

### D3. Закрытый контур: образы через приватный registry, чарт — в офлайн-набор

Образы (дайджесты — `crane digest --platform linux/amd64`, 21.12.2026):

| Образ | Дайджест (manifest list, `crane digest <tag>`) | linux/amd64 child (`crane digest --platform linux/amd64`) | Откуда в чарте |
| --- | --- | --- | --- |
| `quay.io/argoproj/argocd:v3.6.7` (security-патч) | `sha256:a7a33ec4006a976e962585ba7333777e5c065ba92e7860b4d5f8a91f6e826910` | `sha256:8072bb32c65a4a95321c0fbb987924acdfe5ac7b5c4f00895e7ab7bd200e00f2` | `global.image` — тег переопределён явно (appVersion чарта 10.20.12 = v3.6.6) |
| `ecr-public.aws.com/docker/library/redis:8.6.4-alpine` | `sha256:2cc044fc5a07c9b701f8f1255a309ae9ad7856e694ac03513bf3648c01e40763` | `sha256:c64af41b8fc06a2d9b8fde812dd781aa157bed6fcf8ae1656ad4e79f3f9fc9b1` | `redis.image` (дефолт чарта) |

Пин в `values.yaml` — дайджест **manifest list** (тот, что отдаёт `crane digest`
по тегу и что виден в registry после `crane copy`: `crane digest --insecure
192.168.88.210:5000/argoproj/argocd:v3.6.6` → `sha256:f9e5538c…`, дайджест при
копировании сохраняется). Дайджест linux/amd64-манифеста (`e352a6f0…` /
`c64af41b…`) — дочерний, тоже адресуем в registry; приведён для сверки.

Доставка (паттерн `k8s/monitoring/README.md`, «Закрытый контур»):

```bash
# с машины оператора (есть интернет и crane), дайджесты сохраняются
crane copy --insecure quay.io/argoproj/argocd:v3.6.7 \
  192.168.88.210:5000/argoproj/argocd:v3.6.7
crane copy --insecure ecr-public.aws.com/docker/library/redis:8.6.4-alpine \
  192.168.88.210:5000/docker/library/redis:8.6.4-alpine
```

В `values.yaml` — приватный registry и дайджест в теге (чарт подставляет
`{{ repository }}:{{ tag }}`):

```yaml
global:
  domain: argocd.homelab.lan
  image:
    repository: 192.168.88.210:5000/argoproj/argocd
    tag: v3.6.7@sha256:a7a33ec4006a976e962585ba7333777e5c065ba92e7860b4d5f8a91f6e826910
    imagePullPolicy: IfNotPresent
redis:
  image:
    repository: 192.168.88.210:5000/docker/library/redis
    tag: 8.6.4-alpine@sha256:2cc044fc5a07c9b701f8f1255a309ae9ad7856e694ac03513bf3648c01e40763
```

Плюс строки в `images/common/images.list` (те же дайджесты) — чтобы golden-образ
ноды содержал образы на случай, если registry ещё не поднят (как Hubble).

Чарт — в офлайн-набор: `CHART_ARGOCD` в `images/onprem/build.sh` (скачивание в
`/opt/offline/charts/argo-cd-10.20.12.tgz`) и строка в таблице
`images/cloud/scripts/05-assets.sh`. `helm repo add argo ...` не требуется:
установка — из локального файла
`helm upgrade --install argo-cd /opt/offline/charts/argo-cd-10.20.12.tgz --version 10.20.12`.

Альтернативы: (а) `helm repo add argo` + сеть для чарта — отклонено (чарт
должен иметь офлайн-путь); (б) вендоринг чарта в git — отклонено (бинарный
`.tgz` в git-репозитории; в офлайн-наборе чарт уже живёт).

### D4. LAN-вход: Gateway `argocd-gateway` на `192.168.88.213`, TLS от `homelab-ca`

По образцу `monitoring-gateway` (`k8s/monitoring/monitoring-gateway.yaml`):

- namespace `argocd` (отдельный, как у остальных стеков) + метка
  `app.kubernetes.io/part-of: homelab`;
- Gateway `argocd-gateway` (namespace `argocd`), `gatewayClassName: cilium`,
  `infrastructure.annotations.lbipam.cilium.io/ips: "192.168.88.213"`,
  `infrastructure.labels: {bgp: advertise}` (анонс `/32` в MikroTik);
  listeners: `http-argocd` (80) и `https-argocd` (443, `TLS mode: Terminate`,
  `certificateRefs: argocd-tls`), оба с `hostname: argocd.homelab.lan`,
  `allowedRoutes.namespaces.from: Same`;
- HTTPRoute `argocd` → Service `argocd-server:80` (HTTPS listener), HTTPRoute
  `argocd-http-redirect` → `RequestRedirect 301` на HTTPS (HTTP listener);
- TLS: Secret `argocd/argocd-tls` создаёт оператор вне git — сертификат
  выпускается существующим скриптом
  `k8s/monitoring/tls/issue-cert.sh argocd.homelab.lan` (тот же `homelab-ca`,
  каталог `~/.homelab-ca/argocd`), ключи в git не попадают;
- DNS: `mikrotik/dns-static-argocd.rsc` (шаблон `dns-static-*.rsc`) —
  `argocd.homelab.lan → 192.168.88.213`, TTL `1d`;
- WAN: dst-nat на `.213` не настраивается (`mikrotik/public-ingress.rsc`
  ведёт только на `.220`).

gRPC: `argocd-server` за HTTP-маршрутом (HTTP/1.1) gRPC не проксирует, поэтому
CLI работает с `--grpc-web`:

```bash
argocd login argocd.homelab.lan --grpc-web
```

UI работает по HTTP без ограничений. Альтернатива — отдельный `GRPCRoute`
(listener с `protocol: TLS`/`appProtocol: kubernetes.io/h2c`) — отложена: CLI
с `--grpc-web` достаточно, лишний listener — лишний риск. Второй путь для CLI —
`kubectl -n argocd port-forward svc/argocd-server 8080:80` (без гейтвея).

### D5. OIDC через Keycloak: клиент `argocd`, группа `k8s-admins` → `role:admin`

1. Keycloak (realm `homelab`): добавить в `k8s/keycloak/realm-homelab.json`
   клиент `argocd`:
   - `protocol: openid-connect`, `publicClient: false` (confidential),
     `standardFlowEnabled: true`, `redirectUris:
     ["https://argocd.homelab.lan/auth/callback"]`;
   - `protocolMappers`: `oidc-group-membership-mapper` (claim `groups`,
     `full.path: false`, `id.token.claim: true`, `access.token.claim: true`,
     `userinfo.token.claim: true`) — чтобы Argo CD видел группы;
   - секрет клиента в JSON не пишется (в git — только структура клиента);
     оператор задаёт секрет в Keycloak и дописывает его в Secret
     `argocd/argocd-secret` (`kubectl patch secret argocd-secret --type merge -p
     '{"stringData":{"oidc.keycloak.clientSecret":"<secret>"}}'`), откуда его
     читает `argocd-cm` по ссылке `$oidc.keycloak.clientSecret`; чарт
     `argocd-secret` создаёт без `data`-секции и при `helm upgrade` его `data`
     не затирает (проверено шаблоном `templates/argocd-configs/argocd-secret.yaml`).
2. Argo CD (`k8s/argocd/values.yaml`, `configs.cm`):

```yaml
url: https://argocd.homelab.lan
oidc.config: |
  name: Keycloak
  issuer: https://sso.homelab.lan/realms/homelab
  clientID: argocd
  clientSecret: $oidc.keycloak.clientSecret
  requestedScopes: ["openid", "profile", "email", "groups"]
```

   Секрет `$oidc.keycloak.clientSecret` приходит из `argocd-secret` (ключ
   `oidc.keycloak.clientSecret`, дописывает оператор через `kubectl patch`); в
   git значения нет.
3. RBAC (`configs.rbac` → `argocd-rbac-cm`): `policy.csv`:

```csv
g, k8s-admins, role:admin
```

   `scopes: '[groups]'` (по умолчанию Argo CD читает claim `groups`).
4. Доверие TLS к `sso.homelab.lan`: публичный сертификат CA
   `k8s/keycloak/tls/homelab-ca.crt` (в git) монтируется в `argocd-server`
   (ConfigMap из файла → `server.volumes`/`server.volumeMounts`) и указывается
   в `oidc.config` как `rootCA`; на шаге проверки задачи 6.x фиксируется
   фактический способ (если поле `rootCA` в oidc.config не применится —
   `SSL_CERT_FILE` через `server.env`). Пока доверие не подтверждено, вход
   через OIDC не считается рабочим.
5. Локальный `admin` (`configs.cm.admin.enabled: true`) — break-glass:
   начальный пароль в `argocd-initial-admin-secret` (создаёт чарт), оператор
   меняет его и хранит вне git; в README — порядок входа через Keycloak и
   смены пароля.

### D6. Доступ к git: HTTPS + токен в Secret, созданном оператором

- Репозиторий: `https://github.com/rupreht/homelab-k8s.git`, ветка `main`
  (`git remote -v`).
- Регистрация репозитория — Secret в namespace `argocd` (создаёт оператор, в
  git не хранится):

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: repo-homelab
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: repository
stringData:
  type: git
  url: https://github.com/rupreht/homelab-k8s.git
  username: <github-username>        # placeholder
  password: <fine-grained PAT>       # placeholder: Contents = Read-only
```

  Токен — fine-grained PAT с единственным правом `Contents: Read-only` на
  репозиторий `homelab-k8s`; при компрометации отзывается в GitHub, Argo CD
  получает `Repository unreachable`.
- Альтернатива (deploy key по SSH) отклонена: подтверждён только HTTPS-egress к
  `github.com`; SSH-канал (22/443 `ssh.github.com`) не проверялся.
- Аргумент «git = источник истины»: `repoURL` в Applications и
  `AppProject.spec.sourceRepos` — только этот репозиторий, ветка `main`.

### D7. AppProject `homelab`: белый список источников и целей

`apps/homelab-project.yaml`:

- `sourceRepos: ["https://github.com/rupreht/homelab-k8s.git"]`;
- `destinations`: перечень namespace, куда разрешён деплой — `monitoring`,
  `keycloak`, `registry`, `public-gateway`, `argocd`, **`kube-system`** (только
  ради `ReferenceGrant hubble-ui-monitoring`: Gateway API требует его в
  namespace backend-Service'а `hubble-ui`; других манифестов Argo CD в
  `kube-system` не несёт — проверено синхронизацией: без `kube-system` Argo CD
  отклоняет sync `monitoring-gateway` с «namespace kube-system is not permitted
  in project 'homelab'»); для будущих приложений namespace добавляется правкой
  AppProject — «второй ключ»;
  `server: https://kubernetes.default.svc`;
- `clusterResourceWhitelist`: только то, что реально создают пилотные
  манифесты (иначе Argo CD откажет синхронизации):
  - `Namespace` (registry.yaml, public-gateway/namespace.yaml),
  - `rbac.authorization.k8s.io/ClusterRole`,
  - `rbac.authorization.k8s.io/ClusterRoleBinding` (SA `victoriametrics-scrape`),
  - `cilium.io/CiliumClusterwideNetworkPolicy`
    (`keycloak-admin-private-only`).
- `namespaceResourceWhitelist`: `['*']` для перечисленных namespace;
  `orphanedResources` не включаем.
- Синхронизация без автосинка (см. D8) — `syncPolicy` у AppProject не задаётся.

### D8. `apps/`: app-of-apps и ручная синхронизация

Структура (контракт для будущих приложений):

```text
apps/
├── homelab-project.yaml            # AppProject homelab
├── root/application.yaml           # Application homelab-root (app-of-apps, path: apps)
├── monitoring-gateway/application.yaml
├── victoriametrics/application.yaml
├── keycloak/application.yaml
├── public-gateway/application.yaml
└── registry/application.yaml
```

Root Application `homelab-root` (namespace `argocd`): `source.path: apps`,
`source.directory.recurse: true`, `destination: {server:
https://kubernetes.default.svc, namespace: argocd}`, `project: homelab`,
без `syncPolicy.automated`. Синхронизация root создаёт дочерние Applications
(они — обычные объекты `Application.argoproj.io` в `argocd`), но не запускает
их синхронизацию: каждое приложение синхронизируется оператором вручную.

Дочерние Applications (первая партия — только raw-YAML, уже применяемые
вручную; пути с `directory.include`, потому что в каталогах лежат ещё
`values.yaml`, README и скрипты):

| Application | Источник (`source.path` + `include`) | Namespace | Замечание |
| --- | --- | --- | --- |
| `monitoring-gateway` | `k8s/monitoring`: `monitoring-gateway.yaml`, `hubble-ui-route.yaml`, `hubble-alerts.yaml`, `argocd-alerts.yaml` | `monitoring` | Gateway `.212` + HTTPRoute/ReferenceGrant + VMRule'ы; Gateway уже в живом кластере |
| `victoriametrics` | `k8s/monitoring`: `victoriametrics.yaml` | `monitoring` | `VMCluster`/`VMAgent`/`VMAlert`/ServiceMonitor'ы/SA+RBAC `victoriametrics-scrape` |
| `keycloak` | `k8s/keycloak`: `db-cluster.yaml`, `deployment.yaml`, `ciliumnetworkpolicy-admin-private.yaml` | `keycloak` | CNPG `Cluster` (PVC на TopoLVM!) + Deployment IdP + policy |
| `public-gateway` | `k8s/public-gateway`: `namespace.yaml`, `gateway.yaml`, `httproute-keycloak.yaml`, `referencegrant-keycloak.yaml`, `cert-issuer.yaml` | `public-gateway` | Certificate/Issuer от cert-manager; Secret'ы TLS — вне git |
| `registry` | `k8s/registry`: `registry.yaml` | `registry` | namespace + PVC + Deployment + Service `.210` |

Почему именно эти: они уже описаны raw-YAML в `k8s/` (не требуют чартов),
дают покрытие всех классов ресурсов пилота (Gateway/HTTPRoute, CR операторов
VictoriaMetrics и CNPG, Deployment/PVC, RBAC, Cilium CR) и не трогают
bootstrap-слой.

Синхронизация — **только ручная** (`syncPolicy` без `automated`, без
`selfHeal`/`prune`). Обоснование: (а) `prune` без автосинка всё равно удаляет
отсутствующие в git объекты только при явном `sync --prune`, но и этого на
пилоте достаточно, чтобы случайно снести PVC/CNPG; (б) у проекта идут
параллельные change'и (`keycloak-db-backup-s3`, `alertmanager-*`), и
авто-исправление конфликтовало бы с их `kubectl apply`; (в) сначала надо
убедиться, что diff-шум от операторов управляем (см. риски). Автосинк —
отдельное решение после пилота.

`ignoreDifferences`/`syncOptions` (минимально, чтобы `Synced` не был шумным):

- `syncOptions: [CreateNamespace=false]` — namespace'ы создаются манифестами
  (registry, public-gateway) и не должны управляться `argocd` молча;
- для CR операторов (`VMCluster`, `VMAgent`, `VMAlert`, `Cluster` CNPG)
  Argo CD может показывать дефолты, которые дописывает оператор; если diff
  окажется шумным — `ignoreDifferences` на конкретные `jqPathExpressions` (или
  `ServerSideApply=true` — согласовать владельца полей), решение фиксируется
  по факту проверки в README.

### D9. Наблюдаемость: ServiceMonitor'ы Argo CD + VMRule

- В `values.yaml`: `controller.metrics.enabled: true`,
  `controller.metrics.serviceMonitor.enabled: true`,
  `controller.metrics.serviceMonitor.additionalLabels.release: monitoring`
  (аналогично `server.metrics.*`, `repoServer.metrics.*`) — селектор VMAgent
  `release=monitoring` (`k8s/monitoring/README.md`, «Схема»);
- `k8s/monitoring/argocd-alerts.yaml` — `VMRule` в namespace `monitoring`
  (стиль `hubble-alerts.yaml`):
  - `ArgoCDAppOutOfSync`: `argocd_app_info{sync_status!="Synced"} == 1` (warning,
    `for: 30m`) — «вручную синхронизируется» не должно быть нормой;
  - `ArgoCDAppUnhealthy`: `argocd_app_info{health_status!="Healthy"} == 1`
    (`for: 15m`);
  - `ArgoCDRepoServerDown`/`ArgoCDControllerDown`:
    `up{job=~".*argocd.*"} == 0` (`for: 10m`).
- Дашборд Grafana — вне области (существующие дашборды не трогаем).

### D10. Внешние зависимости и деградация без автосинка

- `github.com` (HTTPS) из кластера: при недоступности `repo-server` не может
  обновить ревизию — Applications переходят в `Unknown`/`ComparisonError`,
  управляемые объекты **не меняются** (нет автосинка). Такое состояние
  задокументировано в README («Диагностика»).
- Keycloak (`sso.homelab.lan`) недоступен → OIDC-вход не работает; остаётся
  локальный `admin` (break-glass, пароль вне git).
- `.213` не анонсируется BGP (нода с Gateway недоступна) → UI/CLI недоступны,
  кластер работает; CLI-путь через `kubectl port-forward` сохраняется.

### D11. Дрейф живого кластера, обнаруженный при переходе (факты 21.12.2026)

Первое сравнение Argo CD (`argocd app diff` до синхронизации) выявило два
расхождения «живой объект ≠ git», не задокументированных в репозитории
(правки внесены в кластер вручную 16–17.12.2026):

1. `k8s/keycloak/deployment.yaml`: живой Deployment (revision 2) запущен с
   `--hostname-strict=false` вместо `--hostname=https://sso.homelab.lan` —
   Keycloak строит issuer/redirect по `Forwarded`/`Host`, что нужно для двух
   входов (LAN `sso.homelab.lan` и публичный `sso.homelab.rupreht.ru`);
2. `k8s/public-gateway/httproute-keycloak.yaml`: в HTTPRoute добавлен фильтр
   `RequestHeaderModifier` (`Forwarded: host=sso.homelab.rupreht.ru;proto=https`),
   парный к п.1.

Решение: привести git к живому состоянию (backfill дрейфа, коммит в ветке
change'а) — иначе первая же синхронизация откатила бы рабочую настройку
публичного входа. Комментарии в обоих файлах объясняют «почему»; это и есть
первый практический эффект drift-детекта Argo CD.

Наблюдение о механике сравнения Argo CD v3.6.6/v3.6.7: расхождением считаются
изменённые/удалённые поля из манифеста (например, метка
`app.kubernetes.io/part-of`), а **лишние** поля, добавленные в живой объект и
отсутствующие в манифесте (лишние метки/аннотации, `minReadySeconds`), —
нет (`predicted live = live + desired`): они не дают `OutOfSync` и не удаляются
синхронизацией. Поэтому drift-проверка в спеке/README меняет существующее поле.

## Риски / Trade-offs

- [Дифф-шум `OutOfSync` от операторов] → CR операторов дописывают дефолты
  в `spec`; лечится `ignoreDifferences` по конкретным полям (решение по факту
  проверки пилота); до этого Application может показывать `OutOfSync` при
  фактически неизменённом состоянии.
- [`prune`/ручная синхронизация] → без `prune` синхронизация не удаляет
  объекты, отсутствующие в git, но **удаляет** их при `argocd app sync --prune`;
  в README — предупреждение: для `keycloak` (CNPG `Cluster`, PVC TopoLVM!) и
  `registry` (PVC) синхронизировать без `--prune`, а удаление PVC/кластера
  БД — только осознанной командой.
- [TopoLVM без репликации] → Argo CD хранит состояние в etcd (нет PVC), но
  управляет манифестами PVC (`registry`, `keycloak-db`): потеря тома = потеря
  данных приложения, не Argo CD; риск фиксируется в README компонентов
  (`keycloak`, `registry`) и не усугубляется этим change'ем (нет автосинка).
- [Поды только на `nuc2`] → потеря `nuc2` = Argo CD недоступен (поды в
  `Pending` из-за жёсткого `nodeSelector`) до возврата ноды; на трафик и
  мониторинг это не влияет (Argo CD — не data plane). Смягчение: `nuc2`
  выбран как самая свободная нода; при необходимости `nodeSelector`
  снимается одной правкой values.
- [Чарт 10.20.12 несёт appVersion `v3.6.6`, образ — `v3.6.7`] → до выхода
  чарта с v3.6.7 держим переопределённый тег (без него открыты critical GHSA
  repo-server RCE); безопасность подтверждена сравнением CRD v3.6.6/v3.6.7
  (идентичны) и живым прогоном. Когда чарт обновится — патч-change на пару
  «чарт + дайджест».
- [Секреты] → токен репозитория (fine-grained PAT, read-only), OIDC-секрет,
  admin-пароль — вне git, в Secret'ах, создаваемых оператором; ротация/отзыв
  описаны в README. PAT привязан к аккаунту (а не к deploy key) — компромисс
  ради подтверждённого HTTPS-egress.
- [gRPC через Gateway] → CLI требует `--grpc-web`; без него `argocd login`
  зависает на gRPC-соединении (в README — «Частые проблемы»).
- [`ignoreDifferences` не настроен с первого раза] → шумные `OutOfSync` не
  ломают кластер, но требуют внимания; закрывается задачей проверки пилота.

## Migration Plan

Порядок важен (каждый шаг идемпотентен):

1. Keycloak: клиент `argocd` (правка `k8s/keycloak/realm-homelab.json` +
   применение к живому realm'у), секрет клиента — оператором.
2. DNS: импорт `mikrotik/dns-static-argocd.rsc` (`argocd.homelab.lan →
   192.168.88.213`).
3. TLS: `k8s/monitoring/tls/issue-cert.sh argocd.homelab.lan` → Secret
   `argocd/argocd-tls` (`kubectl -n argocd create secret tls ... --dry-run=client -o yaml | kubectl apply -f -`).
4. Образы: `crane copy --insecure` в `192.168.88.210:5000` (2 образа) + строки
   в `images/common/images.list`; чарт — в офлайн-набор (`images/onprem/build.sh`,
   `images/cloud/scripts/05-assets.sh`).
5. Namespace `argocd` + `helm upgrade --install argo-cd
   /opt/offline/charts/argo-cd-10.20.12.tgz --version 10.20.12 --namespace
   argocd -f k8s/argocd/values.yaml`.
6. `kubectl apply -f k8s/argocd/argocd-gateway.yaml` → Gateway получает `.213`.
7. Secret'ы оператора: `repo-homelab` (PAT read-only) и ключ
   `oidc.keycloak.clientSecret` в `argocd-secret` (client secret из Keycloak).
8. `kubectl apply -f apps/homelab-project.yaml -f apps/root/application.yaml`;
   `argocd login argocd.homelab.lan --grpc-web`; `argocd app sync homelab-root`
   → появились дочерние Applications.
9. По очереди `argocd app sync <app>` для `monitoring-gateway`,
   `victoriametrics`, `public-gateway`, `registry`, `keycloak`; после каждого —
   `Synced`/`Healthy` и проверки компонента (Gateway `.212`, `VMCluster`,
   `Cluster keycloak-db`, `svc registry`).
10. Проверка drift: ручная метка на `deploy/registry` → `OutOfSync` → `sync`
    → `Synced` и метки нет.
11. `kubectl apply -f k8s/monitoring/argocd-alerts.yaml` (или синхронизация
    Application `monitoring-gateway`).

### Откат

Что делаем (порядок обратный):

1. `kubectl -n argocd delete applications.argoproj.io --all` (без каскадного
   удаления приложений: **не** использовать `--cascade` у Argo CD; удаление
   объекта `Application` не удаляет управляемые ресурсы).
2. `helm uninstall argo-cd --namespace argocd` — удаляет Deployment/StatefulSet/
   Service/RBAC/ConfigMap'ы/Secret `argocd-secret`; CRD
   `Application`/`AppProject`/`ApplicationSet` **остаются** (`crds.keep: true` →
   `helm.sh/resource-policy: keep`), поэтому Applications удаляются раньше
   (шаг 1); CRD при желании сносятся вручную
   (`kubectl delete crd applications.argoproj.io appprojects.argoproj.io applicationsets.argoproj.io`).
3. `kubectl delete namespace argocd --ignore-not-found` — удаляются Secret'ы
   `argocd-tls`, `repo-homelab`, `argocd-secret`, ConfigMap'ы.
4. `kubectl delete -f k8s/argocd/argocd-gateway.yaml --ignore-not-found` (если
   namespace удалён — Gateway удалился вместе с ним; LB-IP `.213` освобождён).

Что остаётся после отката (фиксируется в README и в отчёте change'а):

- метки/аннотации `argocd.argoproj.io/instance` на объектах, которые успели
  синхронизироваться, — снимаются вручную:
  `kubectl -n <ns> label <kind>/<name> argocd.argoproj.io/instance-`;
- A-запись `argocd.homelab.lan → 192.168.88.213` на MikroTik (удалить вручную,
  `/ip/dns/static/remove`);
- клиент `argocd` в realm `homelab` и его секрет в Keycloak;
- PAT в GitHub (отозвать), Secret'ы `argocd-tls`/`repo-homelab`
  удаляются вместе с namespace;
- образы в `192.168.88.210:5000` (`argoproj/argocd`, `docker/library/redis`) и
  строки в `images/common/images.list` — остаются (безвредны, но чистятся
  отдельно);
- пилотные компоненты (`monitoring-gateway`, `victoriametrics`, `keycloak`,
  `public-gateway`, `registry`) продолжают работать и применяются вручную
  `kubectl apply`, как до change'а; их манифесты в git не меняются.

## Проверка принципов проекта

1. **Spec-First** — change `gitops-argocd`: proposal → дельта спеки
   `cluster/gitops-delivery` → design → tasks; код появляется на шаге apply.
2. **Воспроизводимость и пины** — чарт `argo-cd` 10.20.12, образ
   `argocd:v3.6.7` (security-патч, тег переопределён явно) и
   `redis:8.6.4-alpine`, источник каждого пина
   указан с командой и датой (D1, D3); `latest` не используется.
3. **Идемпотентность и обратимость** — `helm upgrade --install`,
   `kubectl apply`, `crane copy`; порядок применения и откат описаны (D3,
   Migration Plan, Откат) с перечнем остающегося (метки, DNS, клиент IdP, PAT).
4. **Проверяемость** — каждый Scenario спеки содержит команду и ожидаемый
   вывод; фактические выводы фиксируются в README компонента и `tasks.md`.
5. **Документация на русском, без секретов** — README по шаблону
   `.clinerules/IaC.md`, значения токенов/паролей — placeholders и указание,
   где взять.
6. **Ограничения проекта** — IP-план: `.213` из пула `.200–240` (D4, план
   обновляется); топология: Argo CD на одной ноде (`nuc2`), кворум etcd не
   затрагивается; TopoLVM: у Argo CD нет PVC, `prune` не включён (риск
   зафиксирован); закрытый контур: образы через registry/images.list, чарт — в
   `/opt/offline/charts`; секреты — вне git.

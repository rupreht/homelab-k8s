# Argo CD — GitOps-контур лаборатории (пост-bootstrap манифесты)

Argo CD (чарт `argo-cd` 10.20.12, образ Argo CD `v3.6.7` — security-патч, namespace `argocd`)
сверяет живой кластер с манифестами репозитория `homelab-k8s` и показывает
расхождения (`Synced`/`OutOfSync`). Синхронизация — **вручную** (без
`selfHeal`/`prune`): Argo CD — «глаза» GitOps, а не автоматический «мозг».

| Файл | Назначение |
|---|---|
| `namespace.yaml` | Namespace `argocd` (метка `app.kubernetes.io/part-of: homelab`) |
| `values.yaml` | Helm-values Argo CD: образы из приватного registry с дайджестами, урезанная комплектация, ресурсы, nodeSelector `nuc2`, `priorityClassName: medium-priority`, OIDC Keycloak, RBAC, метрики/ServiceMonitor'ы |
| `argocd-gateway.yaml` | LAN-вход: Cilium Gateway `argocd-gateway` на LB-IP `192.168.88.213` (TLS `argocd-tls` от `homelab-ca`), HTTPRoute `argocd` и редирект HTTP→HTTPS 301 |
| `README.md` | этот файл |

Связанные файлы (вне каталога):

- `apps/` — GitOps-манифесты: `homelab-project.yaml` (AppProject), `root/application.yaml` (app-of-apps), `<app>/application.yaml` для `monitoring-gateway`, `victoriametrics`, `keycloak`, `registry` (`public-gateway` удалён 23.12.2026, change `retire-public-gateway`);
- `k8s/monitoring/argocd-alerts.yaml` — `PrometheusRule` (VMRule) алертов Argo CD;
- `mikrotik/dns-static-argocd.rsc` — A-запись `argocd.homelab.lan → 192.168.88.213`;
- `images/common/images.list` — образы `argoproj/argocd:v3.6.7` и `docker/library/redis:8.6.4-alpine` (те же дайджесты).

## Схема

```
 LAN (только LAN, в WAN не публикуется)
   https://argocd.homelab.lan ──▶ 192.168.88.213 (Cilium Gateway argocd-gateway)
                                       │ HTTPRoute argocd → argocd-server:80
                                       ▼
                        namespace argocd (все поды на nuc2, priority medium)
   ┌───────────────┐  ┌────────────────┐  ┌──────────────┐  ┌─────────────────┐
   │ argocd-server │  │ argocd-repo-   │  │ argocd-appli-│  │ argocd-redis    │
   │ UI/API/OIDC   │  │ server         │  │ cation-ctrl  │  │ кэш ревизий     │
   └───────┬───────┘  └───────┬────────┘  └───────┬──────┘  └─────────────────┘
           │ OIDC             │ git clone        │ compare/sync
           ▼                  ▼                  ▼
   sso.homelab.lan     github.com/rupreht/    Kubernetes API
   (Keycloak, realm    homelab-k8s.git         (kubectl apply вручную:
    homelab, client     (публичный, HTTPS)      argocd app sync <app>)
    argocd)
```

Пилотная партия Applications (`apps/`):

| Application | Источник (`k8s/...`) | Namespace | Что управляет |
| --- | --- | --- | --- |
| `monitoring-gateway` | `monitoring/{monitoring-gateway.yaml, hubble-ui-route.yaml, hubble-alerts.yaml, argocd-alerts.yaml}` | `monitoring` | Gateway `.212`, HTTPRoute'ы Grafana/Alertmanager/Hubble, правила алертов |
| `victoriametrics` | `monitoring/victoriametrics.yaml` | `monitoring` | `VMCluster metrics`, `VMAgent scraper`, `VMAlert ruler`, ServiceMonitor'ы, RBAC `victoriametrics-scrape` |
| `keycloak` | `keycloak/{db-cluster,deployment,ciliumnetworkpolicy-admin-private}.yaml` | `keycloak` | CNPG `Cluster keycloak-db`, Deployment IdP, политика `/admin` |
| `registry` | `registry/registry.yaml` | `registry` | namespace, PVC, Deployment, Service `.210:5000` |

`public-gateway` (Gateway `.220`, ClusterIssuer/Certificate Let's Encrypt, HTTPRoute Keycloak) удалён 23.12.2026 (change `retire-public-gateway`); cert-manager и его Secret'ы остаются установленными.

Вне GitOps (намеренно): Helm-релизы (Cilium, TopoLVM, monitoring-стек, CNPG,
Keycloak, cert-manager), bootstrap-слой (`kube-vip`, `priority-classes`,
`access`), CR Cilium (BGP/LB IPAM/L2), MikroTik и образы нод.

## Предварительные требования

1. Кластер поднят, Cilium 1.20.5 с Gateway API v1.6.3 и LB IPAM (пул
   `192.168.88.200–240`), приватный registry `192.168.88.210:5000`
   запущен — [`../cilium/README.md`](../cilium/README.md),
   [`../registry/README.md`](../registry/README.md).
2. Keycloak 26.8.1 (`sso.homelab.lan`, realm `homelab`) — клиент `argocd`
   в realm (confidential, redirect URI `https://argocd.homelab.lan/auth/callback`,
   `defaultClientScopes` включают `groups`) — [`../keycloak/README.md`](../keycloak/README.md).
   Клиент есть в `k8s/keycloak/realm-homelab.json`; для живого realm'а (он
   импортируется только при первом подъёме) клиент добавляется через Admin REST
   или консоль администратора Keycloak.
3. DNS: A-запись `argocd.homelab.lan → 192.168.88.213` в LAN DNS (MikroTik,
   `mikrotik/dns-static-argocd.rsc`).
4. TLS: сертификат `argocd.homelab.lan` от `homelab-ca` в Secret
   `argocd/argocd-tls` (ключи вне git, выпуск — `k8s/monitoring/tls/issue-cert.sh`).
5. Образы Argo CD и redis в приватном registry (те же дайджесты, что в
   `images/common/images.list`) и чарт `argo-cd-10.20.12.tgz` в
   `/opt/offline/charts/` (или локально на машине оператора).
6. Egress из кластера на `github.com:443` (репозиторий публичный — клонируется
   по HTTPS без credentials). Если репозиторий станет приватным — Secret
   `repo-homelab` с PAT (`Contents: Read-only`), см. «Диагностика».

## Установка

Порядок важен: namespace → TLS-секрет → DNS → helm → Gateway → OIDC-секрет →
AppProject/root → синхронизация приложений.

```bash
# 1. Namespace
kubectl apply -f k8s/argocd/namespace.yaml

# 2. TLS: выпуск сертификата и Secret argocd-tls (идемпотентно)
k8s/monitoring/tls/issue-cert.sh argocd.homelab.lan
kubectl -n argocd create secret tls argocd-tls \
  --cert="$HOME/.homelab-ca/argocd/tls.crt" \
  --key="$HOME/.homelab-ca/argocd/tls.key" \
  --dry-run=client -o yaml | kubectl apply -f -

# 3. DNS на MikroTik (файл скопировать на роутер и импортировать)
scp -O mikrotik/dns-static-argocd.rsc 192.168.88.1:/dns-static-argocd.rsc
ssh 192.168.88.1 '/import file=dns-static-argocd.rsc'

# 4. Образы в приватном registry (если ещё не залиты; дайджесты сохраняются)
crane copy --insecure quay.io/argoproj/argocd:v3.6.7 \
  192.168.88.210:5000/argoproj/argocd:v3.6.7
crane copy --insecure docker.io/library/redis:8.6.4-alpine \
  192.168.88.210:5000/docker/library/redis:8.6.4-alpine

# 5. Релиз Argo CD (чарт из офлайн-набора; --version пиннит версию)
helm upgrade --install argo-cd /opt/offline/charts/argo-cd-10.20.12.tgz \
  --version 10.20.12 --namespace argocd -f k8s/argocd/values.yaml

# 6. LAN-вход
kubectl apply -f k8s/argocd/argocd-gateway.yaml

# 7. Клиентский секрет OIDC: его нет в git — дописать в argocd-secret
#    (значение из Keycloak: Clients → argocd → Credentials → Client secret)
kubectl -n argocd patch secret argocd-secret --type merge \
  -p '{"stringData":{"oidc.keycloak.clientSecret":"<client-secret>"}}'
kubectl -n argocd rollout restart deploy/argocd-server

# 8. AppProject и root Application (app-of-apps)
kubectl apply -f apps/homelab-project.yaml -f apps/root/application.yaml

# 9. CLI и синхронизация root → дочерних Applications
#    (--skip-test-tls: TLS-проба CLI не проходит, TLS-листенер Cilium без ALPN h2,
#     см. «Почему так»; --plaintext не использовать — снаружи HTTPS на Gateway)
argocd login argocd.homelab.lan --grpc-web --skip-test-tls
argocd app sync homelab-root
argocd app sync monitoring-gateway
argocd app sync victoriametrics
argocd app sync registry
argocd app sync keycloak

# 10. Правила алертов Argo CD (входят в Application monitoring-gateway;
#     если он уже синхронизирован — просто применить файл)
kubectl apply -f k8s/monitoring/argocd-alerts.yaml
```

Почему так:

- **Образы из приватного registry с дайджестами** (`values.yaml` → `global.image`,
  `redis.image`; дайджесты manifest list совпадают с `images/common/images.list`):
  `quay.io`/`ecr-public.aws.com` из кластера недоступны, пины — как у
  остальных компонентов.
- **Урезанная комплектация**: `dex.enabled=false` (вход через Keycloak OIDC
  напрямую), `notifications.enabled=false`, `redis-ha.enabled=false`;
  applicationSet-контроллер чарт 10.20.12 ставит всегда (переключателя
  `enabled` нет) — он оставлен с минимальными ресурсами (`50m/64Mi`).
  Все поды — на `nuc2` (самая свободная нода), `priorityClassName:
  medium-priority` (Argo CD не обслуживает трафик и не должен вытеснять
  Cilium/monitoring).
- **TLS на Gateway** (`configs.params."server.insecure": true`): до
  `argocd-server:80` внутри кластера идёт plaintext, сертификат — на
  Cilium Gateway (`argocd-tls`).
- **CLI через gateway по gRPC-web**: `cilium-envoy` по умолчанию транслирует
  gRPC-web в gRPC поверх HTTP/1.1, и `argocd-server` отвечал `404 page not
  found`. Вход CLI — `argocd login argocd.homelab.lan --grpc-web
  --skip-test-tls`; работает благодаря отключённой трансляции в
  `CiliumGatewayClassConfig cilium-homelab`
  ([`../cilium/cilium-gateway-class-config.yaml`](../cilium/cilium-gateway-class-config.yaml),
  [`../cilium/README.md`](../cilium/README.md) → «gRPC-web через Gateway»).
  `--skip-test-tls` обязателен: TLS-проба CLI не проходит (Cilium-листенер не
  согласует ALPN `h2`), а `--insecure` не нужен — сертификат `homelab-ca`
  проверяется штатно. Альтернатива без gateway: `kubectl -n argocd
  port-forward svc/argocd-server 8080:80` + `argocd login localhost:8080
  --plaintext --skip-test-tls`.
- **OIDC**: `argocd-cm` → `oidc.config` (issuer `https://sso.homelab.rupreht.ru/realms/homelab`
  с change `open-external-grafana-sso`, `clientID: argocd`,
  `clientSecret: $oidc.keycloak.clientSecret`, `rootCA` — публичный корневой
  сертификат Let's Encrypt ISRG Root X1, копия
  `k8s/keycloak/tls/letsencrypt-root-x1.crt`).
  Секрет клиента берётся из `argocd-secret` (ключ `oidc.keycloak.clientSecret`),
  в git его нет.
- **RBAC**: `argocd-rbac-cm` → `g, k8s-admins, role:admin` (claim `groups`).
  Локальный `admin` (`admin.enabled: "true"`) — только break-glass.
- **`directory.include`** в Applications: в каталогах `k8s/*/` лежат ещё
  `values.yaml`, README и скрипты — их нельзя применять как манифесты.
- **Синхронизация вручную** (`syncPolicy` не задаётся): `prune`/`selfHeal`
  отключены. Особенно важно для `keycloak` (CNPG `Cluster` + PVC TopoLVM) и
  `registry` (PVC `registry-data`) — **синхронизировать без `--prune`**;
  удаление PVC/кластера БД — только осознанной командой.

## Проверка

```bash
# Поды Argo CD (5 подов, все на nuc2, образы из 192.168.88.210:5000)
kubectl -n argocd get pods -o wide
kubectl -n argocd get pods -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[*].image}{"\n"}{end}' | rg 'quay.io|ecr-public|ghcr.io' || echo "registry ok"

# Ресурсы и приоритет
kubectl -n argocd get deploy,statefulset -o custom-columns='NAME:.metadata.name,REQ:.spec.template.spec.containers[0].resources.requests,LIM:.spec.template.spec.containers[0].resources.limits,PRIO:.spec.template.spec.priorityClassName'

# LAN-вход (только LAN)
kubectl -n argocd get gateway argocd-gateway -o jsonpath='{.status.addresses[0].value}{"\n"}'   # 192.168.88.213
curl -s -o /dev/null -w '%{http_code}\n' --resolve argocd.homelab.lan:443:192.168.88.213 https://argocd.homelab.lan/          # 200/302
curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' --resolve argocd.homelab.lan:80:192.168.88.213 http://argocd.homelab.lan/  # 301 https://...
echo | openssl s_client -connect 192.168.88.213:443 -servername argocd.homelab.lan 2>/dev/null | openssl x509 -noout -subject -issuer
#   subject=CN=argocd.homelab.lan, issuer=CN=homelab-ca

# OIDC-редирект на Keycloak (кнопка LOGIN IN VIA KEYCLOAK / /auth/login)
curl -s -o /dev/null -D - --resolve argocd.homelab.lan:443:192.168.88.213 "https://argocd.homelab.lan/auth/login" | rg -i '^location'
#   location: https://sso.homelab.rupreht.ru/realms/homelab/protocol/openid-connect/auth?client_id=argocd&...

# Конфигурация OIDC и RBAC
kubectl -n argocd get cm argocd-cm -o jsonpath='{.data.url}{"\n"}{.data.oidc\.config}'
kubectl -n argocd get cm argocd-rbac-cm -o jsonpath='{.data.policy\.csv}'   # g, k8s-admins, role:admin

# Репозиторий и Applications
kubectl -n argocd get applications.argoproj.io
kubectl -n argocd get appproject homelab -o jsonpath='{.spec.sourceRepos}{"\n"}{.spec.destinations}'
argocd app list

# CLI через LAN-gateway (без kubectl port-forward)
argocd login argocd.homelab.lan --grpc-web --skip-test-tls
argocd app list
curl -s -D - -o /dev/null -X POST https://argocd.homelab.lan/session.SessionService/Create \
  -H 'Content-Type: application/grpc-web+proto' --data-binary '' | rg -iE '^HTTP|^grpc'
#   HTTP/1.1 200 OK, grpc-status: 13 (не 404 page not found)

# Метрики Argo CD в VictoriaMetrics
kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481 &
curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=count(argocd_app_info)' | jq -r '.status'
kubectl -n argocd get servicemonitor -o jsonpath='{.items[*].metadata.labels.release}'   # monitoring ...
```

Ожидаемо: 5 подов Argo CD `Running 1/1` на `nuc2` (`argocd-application-controller-0`,
`argocd-server-*`, `argocd-repo-server-*`, `argocd-redis-*`,
`argocd-applicationset-controller-*`), подов `argocd-dex-server` и
`argocd-notifications-controller` нет; Gateway отдаёт `192.168.88.213`,
HTTPS отвечает `200`/`302`, HTTP — `301` на HTTPS, сертификат от
`homelab-ca`; `/auth/login` редиректит на `sso.homelab.rupreht.ru` с `client_id=argocd`;
с change `open-external-grafana-sso` issuer/rootCA — публичный IdP и ISRG Root X1,
`argocd-server` конфиг перечитывает после rollout restart;
`argocd app list` показывает `homelab-root` + 5 дочерних Applications в
`Synced`/`Healthy`; `argocd login argocd.homelab.lan --grpc-web
--skip-test-tls` проходит через gateway, а `POST
/session.SessionService/Create` с `Content-Type: application/grpc-web+proto`
отвечает `200` с `grpc-status` (не `404 page not found`); `count(argocd_app_info)` возвращает ненулевое число
серий при `status: success`.

### Проверка drift-детекта (ручное изменение)

Менять надо **существующее** поле манифеста (или удалить объект): добавление в
живой объект лишних полей, которых нет в git (лишние метки/аннотации,
`minReadySeconds`), Argo CD расхождением не считает (predicted-live: live +
desired) — такие поля не дают `OutOfSync` и не удаляются sync'ом.

```bash
kubectl -n registry label deploy registry app.kubernetes.io/part-of=homelab-drift --overwrite
# подождать ≤5 мин (timeout.reconciliation 120s) или argocd app get registry --refresh
argocd app get registry        # Sync Status: OutOfSync
argocd app sync registry       # Sync Status: Synced
kubectl -n registry get deploy registry -o jsonpath='{.metadata.labels.app\.kubernetes\.io/part-of}'   # homelab
```

Автосинхронизации нет: метка `homelab-drift` сама не исчезнет (см. «Полезные
параметры» — `syncPolicy` не задан). Удаление объекта (например,
`kubectl -n monitoring delete servicemonitor victoriametrics-vmagent`) даёт
`OutOfSync` (`Missing`) и восстанавливается `argocd app sync victoriametrics`.

## Как добавить приложение

1. Каталог `apps/<имя>/application.yaml` (по образцу `apps/registry/application.yaml`):
   `project: homelab`, `repoURL: https://github.com/rupreht/homelab-k8s.git`,
   `targetRevision: main`, `path: k8s/<компонент>`,
   `directory.include: '{...}'`, `destination` — namespace из списка
   `AppProject.spec.destinations`; `syncPolicy` не задаётся.
2. Если namespace новый — добавить его в `apps/homelab-project.yaml`
   (`destinations`); если нужен новый кластерный вид — в
   `clusterResourceWhitelist` (иначе Argo CD отклонит синхронизацию).
3. Коммит в `main` → `argocd app sync homelab-root` (создаст новый объект
   `Application`) → `argocd app sync <имя>`.

Примеры: `apps/monitoring-gateway` (несколько файлов по `include`) и
`apps/registry`.

## Полезные параметры

| Параметр | Значение | Комментарий |
| --- | --- | --- |
| Версия | чарт `argo-cd` 10.20.12 (appVersion `v3.6.6`), образ Argo CD `v3.6.7` (`global.image.tag`) | `--version 10.20.12`, образы с дайджестами — `values.yaml`; тег v3.6.7 переопределён явно: security-релиз (critical GHSA-32j2-vqvw-hj3m / GHSA-43vj-mr2c-f2gw, repo-server RCE, vulnerable 3.6.0–3.6.6), чарта с 3.6.7 ещё нет, CRD 3.6.6 == 3.6.7 |
| Namespace | `argocd` | отдельный, метка `app.kubernetes.io/part-of: homelab` |
| LB-IP / домен | `192.168.88.213` / `argocd.homelab.lan` | пул `.200–240`; only LAN, WAN dst-nat не настраивается |
| Размещение | все поды на `nuc2` | `global.nodeSelector` (`kubernetes.io/os: linux` + `kubernetes.io/hostname: nuc2`) |
| Приоритет | `medium-priority` | `global.priorityClassName`; не вытесняет Cilium/monitoring |
| Синхронизация | ручная | `syncPolicy` не задан → нет `selfHeal`/`prune` |
| Приложение репозитория | публичный, HTTPS, без credentials | репозиторий `rupreht/homelab-k8s` public; при privatisation — Secret `repo-homelab` (PAT `Contents: Read-only`) |
| OIDC | Keycloak, realm `homelab`, клиент `argocd` | `oidc.config` в `argocd-cm`, секрет — `argocd-secret` (`oidc.keycloak.clientSecret`) |
| RBAC | `g, k8s-admins, role:admin` | claim `groups`; `policy.default` пуст — прочие видят ничего |
| Локальный admin | `admin.enabled: "true"` | break-glass; пароль в `argocd-initial-admin-secret`, сменить и удалить Secret |
| Метрики | ServiceMonitor'ы `argocd-{application-controller,repo-server,server}` | метка `release=monitoring` (VMAgent) |
| Алерты | `k8s/monitoring/argocd-alerts.yaml` (`argocd.rules`) | `ArgoCDAppOutOfSync` (30m), `ArgoCDAppUnhealthy` (15m), `ArgoCDComponentDown` (10m) |
| Ресурисы (requests/limits) | controller `200m/256Mi`–`500m/512Mi`, repoServer `200m/256Mi`–`500m/512Mi`, server `100m/128Mi`–`300m/256Mi`, redis `50m/64Mi`–`200m/128Mi`, appsSet `50m/64Mi`–`200m/128Mi` | суммарно ≈ `600m`/`768Mi` requests |
| CRD | `Application`, `AppProject`, `ApplicationSet` | `crds.install: true`, `crds.keep: true` (helm uninstall их не удаляет) |

## Диагностика

| Симптом | Причина и решение |
| --- | --- |
| `argocd login` зависает / `context deadline exceeded` | CLI по умолчанию использует gRPC (HTTP/2), а TLS-листенер Cilium Gateway не согласует ALPN `h2` → использовать `argocd login argocd.homelab.lan --grpc-web --skip-test-tls`; либо `kubectl -n argocd port-forward svc/argocd-server 8080:80` + `argocd login localhost:8080 --plaintext --skip-test-tls` |
| `WARNING: server is not configured with TLS. Proceed (y/n)?` при `argocd login` | штатное поведение CLI при `server.insecure: true`: TLS-проба CLI не проходит (листенер Cilium без ALPN `h2`), ответ `y` уводит CLI на `http://` (через Gateway — `404`). Добавить `--skip-test-tls` (сертификат при этом всё равно проверяется) |
| `404 page not found` на `/session.SessionService/Create` (`argocd login --grpc-web`) | `cilium-envoy` транслирует gRPC-web в gRPC поверх HTTP/1.1 (бэкенд отвечает `404 page not found`). Фикс: `CiliumGatewayClassConfig cilium-homelab` (`httpOptions.grpcWebTranslation.enabled: false`) + `GatewayClass cilium.spec.parametersRef` — [`../cilium/cilium-gateway-class-config.yaml`](../cilium/cilium-gateway-class-config.yaml), [`../cilium/README.md`](../cilium/README.md) → «gRPC-web через Gateway»; проверка: `kubectl -n argocd get ciliumenvoyconfig cilium-gateway-argocd-gateway -o json` без `envoy.filters.http.grpc_web` |
| `Repository unreachable` / `ComparisonError` | `repo-server` не может доступиться до `github.com:443`: проверьте `kubectl -n argocd logs deploy/argocd-repo-server`; для приватного репозитория — Secret `repo-homelab` с PAT (`argocd.argoproj.io/secret-type: repository`, `type: git`, `url`, `username`, `password`) |
| OIDC-кнопка не ведёт на Keycloak / `oidc: invalid client secret` | секрет клиента в `argocd-secret` не совпадает с Keycloak (Clients → argocd → Credentials) → поправить `oidc.keycloak.clientSecret` и `kubectl -n argocd rollout restart deploy/argocd-server`; проверить `oidc.config` в `argocd-cm` |
| `x509: certificate signed by unknown authority` при OIDC | в `oidc.config.rootCA` устаревший/неверный CA: перенести `k8s/keycloak/tls/letsencrypt-root-x1.crt` (публичный IdP) в `values.yaml` (`oidc.config.rootCA`) и обновить релиз |
| Вход по Keycloak прошёл, но «нет приложений» | пользователь не в группе `k8s-admins` (claim `groups`) или `argocd-rbac-cm` без строки `g, k8s-admins, role:admin`; проверить группы в Keycloak |
| Application `OutOfSync` сразу после sync | операторы дописывают поля в CR (`VMCluster`/`VMAgent`/`VMAlert`, CNPG `Cluster`) — шумные поля закрываются `spec.ignoreDifferences` в `apps/<app>/application.yaml`; до этого — `argocd app diff <app>` показывает конкретные пути. Факт 21.12.2026: после sync шумных диффов нет, `ignoreDifferences` не понадобились |
| Лишняя метка/аннотация в живом объекте не даёт `OutOfSync` | штатное поведение Argo CD: сравнение идёт по полям манифеста (predicted-live); лишние поля live не считаются расхождением и не удаляются sync'ом — убрать вручную или добавить в манифест |
| Sync падает: `namespace kube-system is not permitted in project 'homelab'` | `AppProject homelab` → `spec.destinations` не содержит namespace объекта (например, `ReferenceGrant` для `hubble-ui` живёт в `kube-system`); добавить namespace в `apps/homelab-project.yaml` и `kubectl apply -f apps/homelab-project.yaml` |
| Под `argocd-*` в `Pending` | `nodeSelector` жёстко на `nuc2`, а на ноде не хватает ресурсов/она NotReady (`kubectl -n argocd describe pod ...`); при уходе `nuc2` Argo CD недоступен до её возврата — это осознанный компромисс (control plane, не data plane): можно снять `global.nodeSelector` в `values.yaml` и выполнить `helm upgrade --install` |
| `ImagePullBackOff` | образы не залиты в `192.168.88.210:5000` (см. шаг 4 «Установки», дайджесты — `values.yaml`) или registry недоступен |
| 503/404 на `https://argocd.homelab.lan` | Gateway не запрограммирован (`kubectl -n argocd get gateway argocd-gateway -o yaml` → `status.listeners`), Secret `argocd-tls` отсутствует/неверное имя, или A-запись DNS не на `.213` |
| `Application` показывает `SharedResourceWarning`/owned by другой app | объект уже принадлежит другому Application (метка `argocd.argoproj.io/instance`) — снять метку или удалить прежний Application |

## Удаление

Удаление Argo CD **не удаляет** управляемые объекты — пилотные компоненты
продолжают работать и применяются вручную (`kubectl apply -f k8s/...`).
CRD `Application`/`AppProject`/`ApplicationSet` остаются (`crds.keep: true`) —
при необходимости их удаляют отдельно.

```bash
# 1. Удалить Applications (БЕЗ каскадного удаления ресурсов: без --cascade)
argocd app delete homelab-root --cascade=false --yes
argocd app delete monitoring-gateway victoriametrics keycloak registry --cascade=false --yes

# 2. Снять метки/аннотации Argo CD с управлявшихся объектов
kubectl -n monitoring label gateway,httproute,vmcluster,vmalert,vmagent,servicemonitor,prometheusrule \
  -l app.kubernetes.io/part-of=homelab argocd.argoproj.io/instance- 2>/dev/null || true
kubectl -n keycloak label cluster,deployment -l app.kubernetes.io/part-of=homelab argocd.argoproj.io/instance- 2>/dev/null || true
kubectl -n registry label deploy,svc,pvc -l app.kubernetes.io/part-of=homelab argocd.argoproj.io/instance- 2>/dev/null || true

# 3. Удалить релиз Argo CD (CRD остаются из-за crds.keep: true)
helm uninstall argo-cd --namespace argocd

# 4. Удалить namespace (Secret'ы argocd-tls, argocd-secret и прочие уходят с ним)
kubectl delete namespace argocd --ignore-not-found

# 5. Gateway/HTTPRoute (если namespace ещё не удалён — удалить манифестом)
kubectl delete -f k8s/argocd/argocd-gateway.yaml --ignore-not-found

# 6. CRD (только если Argo CD больше не нужен совсем)
kubectl delete crd applications.argoproj.io appprojects.argoproj.io applicationsets.argoproj.io --ignore-not-found

# 7. Остаётся вне кластера (чистится отдельно): A-запись argocd.homelab.lan
#    на MikroTik (/ip/dns/static/remove), клиент argocd в Keycloak, образы
#    argoproj/argocd и docker/library/redis в приватном registry, строки в
#    images/common/images.list и чарт argo-cd в офлайн-наборе.
# 8. Правила алертов: kubectl delete -f k8s/monitoring/argocd-alerts.yaml --ignore-not-found
```

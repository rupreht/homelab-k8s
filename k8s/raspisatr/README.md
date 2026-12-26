# TopTimer в кластере — dev-стенд (namespace `dev-raspisatr`)

Манифесты Stage 1 продукта TopTimer в homelab-кластере:
панельная часть сценария (владелец, локации, расписание, брони) без
мессенджеров (мессенджеры отложены до Stage 2 — см.
`raspisatr/openspec/changes/k8s-deploy/design.md`, D-5/Q4).
GitOps: это репозиторий `homelab-k8s`, приложение Argo CD `raspisatr`
(`apps/raspisatr/application.yaml`), синк **ручной** — как у остальных
приложений; без `--prune` (TopoLVM без репликации: prune удалил бы
CNPG/Valkey → PVC → данные).

## Файлы

| Файл | Назначение |
| --- | --- |
| `kustomization.yaml` | сборка набора; `images` — тег один на все образы raspisatr (`v0.9.0-29-g9ae3535`, ветка `raspisatr` `feat/webui-static-delivery`: change `webui-static-delivery` — статика без Bulma, `auth.css` инлайном, gzip/ETag/`Cache-Control` в `webui`; попутно фикс теста `dialog`) + sidecar nginx-unprivileged по дайджесту (только для `webui`) |
| `db-cluster.yaml` | CNPG `Cluster raspisatr-db` (2 инстанса, nuc1/nuc2, `topolvm-thin-retain`) + `Database` CR `raspisatr` и `raspisatrcrm` (pgcrypto) |
| `valkey.yaml` | Valkey (hyperspike.io/v1): `standalone: true` + `replicas: 1`, hard anti-affinity по hostname + `topologySpreadConstraints` (`maxSkew: 1`, `DoNotSchedule`) — primary и реплика не на одной ноде с первого старта, nodeAffinity `nuc1`/`nuc2` — HA без шардирования и без прокси (1 primary + 1 реплика, operator-driven failover: метки `hyperspike.io/role=primary|replica`, `Service valkey:6379` селектит primary, `valkey-replicas:6379` — чтение с реплики; Sentinel/HAProxy не запускаются), `anonymousAuth`, PVC 1Gi retain на под (`valkey-data-valkey-0/-1`, `topolvm-thin-retain`), Cilium networkPolicy, ServiceMonitor `release: monitoring`; экспортёр `metrics`: requests 50m/32Mi, limits 1000m/64Mi на обоих подах (CPU-лимит 1000m — чтобы скрейп-всплеск экспортёра не троттлился: при 100m ~90% периодов CFS throttled, при 300m ~50%, change `fix-valkey-exporter-throttling-and-alert-pod`); change `valkey-ha-standalone-replicas` (пересоздание CR `delete valkey` + `apply` 24.12.2026: PVC-0 с Retain сохранён) |
| `configmaps.yaml` | несекретный env юнитов (`api`, `ops`, `dialog`, `webui`) + конфиг sidecar-прокси `webui` (`webui.conf`: `/etc/nginx/conf.d/default.conf`; gzip для `text/html` документов; `Cache-Control`/`ETag` статики отдаёт сам `webui` — change `raspisatr-webui-own-static-headers`, design D-2) |
| `api.yaml` | Deployment api (1 контейнер, 2 реплики: pod-IP :8080 + внутренние контуры на pod-IP :8085, без sidecar; hard anti-affinity по hostname + nodeAffinity `nuc1`/`nuc2`, `maxUnavailable: 1`, пробы `/healthz`/`/livez`) + Service `api` (8080 `http-metrics`, 8085 internal) |
| `dialog-service.yaml` | Deployment dialog-service (1 контейнер, 2 реплики: pod-IP :8086, без sidecar; hard anti-affinity по hostname + nodeAffinity `nuc1`/`nuc2`, `maxUnavailable: 1`, пробы `/healthz`/`/livez`) + Service `dialog-service:8086` |
| `webui.yaml` | Deployment webui (1 реплика: петля 8091 через sidecar 18091 — остаётся до app-change в `raspisatr`, design D-4 вариант A; sidecar ставит `X-Real-IP` клиента из XFF Gateway) + Service `webui:8091` |
| `ops.yaml` | Deployment ops (1 реплика; /healthz и /livez на pod-IP:8090) |
| `network-policy.yaml` | CiliumNetworkPolicy периметра (change `remove-raspisatr-sidecar-proxy`, D-3): `api:8085` — только периферия namespace по `raspisatr/docs/services.md`, `dialog-service:8086` — только `api`, `api:8080`/`webui:18091`/`8091` — только Gateway (`reserved:ingress`) + скрейп `monitoring` (`api:8080`), пробы kubelet — `host` |
| `disabled-units.yaml` | Deployment'ы `replicas: 0` для Stage 2/прода: `bot-telegram`, `bot-max`, `mail-relay`, `billing-driver-yookassa` |
| `migrate-jobs.yaml` | Job'ы `raspisatr-migrate` / `-crm` (ArgoCD hook `PreSync`, образ `raspisatr-migrate`, args goose) |
| `http-routes.yaml` | HTTPRoute в `dev-raspisatr` на публичном Gateway `public-gateway` (ns `gateway-system`, LB-IP `192.168.88.214`, `k8s/gateway-api/public-gateway.yaml`, Application `gateway-api`): webui (`/app*, /static*, /calendar/*`) и api (`/arrival/*, /cancel/*, /media/*`) только на `raspisatr.homelab.rupreht.ru`. Бывший `gateway.yaml`: сам Gateway и wildcard-редирект переехали в `gateway-api` (change `open-external-grafana-sso`) |
| `monitoring.yaml` | ServiceMonitor + VMServiceScrape `raspisatr-api` (`release: monitoring`), VMRule `raspisatr-alerts`, ConfigMap дашборда (`grafana_dashboard=1`) |
| `tls/issue-cert.sh` | аварийный fallback: серверный сертификат `raspisatr.homelab.rupreht.ru` от `homelab-ca` (ключи вне git) |

Публичный Gateway и TLS переехали в `gateway-api`: `k8s/gateway-api/public-gateway.yaml`
(Gateway `public-gateway` + `public-http-redirect`), `k8s/gateway-api/tls/letsencrypt.yaml`
(ClusterIssuer `letsencrypt-prod` + Certificate/Secret `raspisatr-tls`),
Application `apps/gateway-api/application.yaml`; change `open-external-grafana-sso`.

Связанные файлы вне каталога: `apps/raspisatr/application.yaml`,
`apps/homelab-project.yaml` (destination `dev-raspisatr`),
`mikrotik/dns-static-raspisatr.rsc` (A-запись → `.214` в LAN DNS),
`mikrotik/public-ingress-raspisatr.rsc` (WAN :80/:443 → `.214`, change
`raspisatr-public-ingress`), исходные образы — `raspisatr`/`deploy/k8s`
(Dockerfile + bake), спека — `raspisatr/openspec/changes/k8s-deploy/`.

## Первый запуск (бутстрап)

Порядок важен: namespace и секреты → CNPG → DSN → Valkey/TLS → синк.

```bash
# 0) namespace тенанта (идемпотентно; PSA restricted, квоты)
k8s/access/tenant.sh raspisatr

# 1) DNS-запись на роутере (LAN) — A raspisatr.homelab.rupreht.ru → 192.168.88.214
scp mikrotik/dns-static-raspisatr.rsc 192.168.88.1:
ssh 192.168.88.1 '/import file=dns-static-raspisatr.rsc'

# 2) секрет CNPG и кластер БД (в git секретов нет)
kubectl -n dev-raspisatr create secret generic raspisatr-db-credentials \
  --from-literal=username=raspisatr \
  --from-literal=password="$(openssl rand -hex 24)" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f k8s/raspisatr/db-cluster.yaml
kubectl -n dev-raspisatr wait cluster/raspisatr-db --for=condition=Ready --timeout=10m

# 3) DSN (пароль из credentials + CA CNPG; sslmode=verify-full)
PASS=$(kubectl -n dev-raspisatr get secret raspisatr-db-credentials -o jsonpath='{.data.password}' | base64 -d)
DSN="postgres://raspisatr:${PASS}@raspisatr-db-rw:5432"
kubectl -n dev-raspisatr create secret generic raspisatr-dsn \
  --from-literal=DATABASE_URL="${DSN}/raspisatr?sslmode=verify-full&sslrootcert=/etc/ssl/postgres/ca.crt" \
  --from-literal=CRM_DATABASE_URL="${DSN}/raspisatrcrm?sslmode=verify-full&sslrootcert=/etc/ssl/postgres/ca.crt" \
  --dry-run=client -o yaml | kubectl apply -f -

# 4) секреты сервисов (в git нет; значения одноразовые, dev)
kubectl -n dev-raspisatr create secret generic raspisatr-secrets \
  --from-literal=SESSION_KEY="$(openssl rand -hex 32)" \
  --from-literal=ARRIVAL_TOKEN_KEY="$(openssl rand -hex 32)" \
  --from-literal=ADMIN_PASSWORD="$(openssl rand -hex 16)" \
  --from-literal=WEBUI_SERVICE_TOKEN="$(openssl rand -hex 32)" \
  --from-literal=OPS_TOKEN="$(openssl rand -hex 32)" \
  --from-literal=DIALOG_ENGINE_TOKEN="$(openssl rand -hex 32)" \
  --from-literal=TRANSPORT_TG_TOKEN="$(openssl rand -hex 32)" \
  --from-literal=TRANSPORT_MAX_TOKEN="$(openssl rand -hex 32)" \
  --from-literal=BILLING_SERVICE_TOKEN="$(openssl rand -hex 32)" \
  --from-literal=MAIL_RELAY_TOKEN="$(openssl rand -hex 32)" \
  --dry-run=client -o yaml | kubectl apply -f -

# 5) мастер-ключ шифрования секретов — файлом (CREDENTIALS_DIRECTORY, D-7)
kubectl -n dev-raspisatr create secret generic raspisatr-credentials \
  --from-literal=secrets.key="$(openssl rand -hex 32)" \
  --dry-run=client -o yaml | kubectl apply -f -

# 6) Публичный Gateway и TLS Let's Encrypt (cert-manager, DNS-01 Cloudflare):
#    Gateway public-gateway + public-http-redirect (k8s/gateway-api/public-gateway.yaml),
#    ClusterIssuer letsencrypt-prod + Certificate raspisatr-tls (gateway-system)
#    dnsNames: ["*.homelab.rupreht.ru"] (wildcard покрывает raspisatr.*)
kubectl apply -f k8s/gateway-api/public-gateway.yaml -f k8s/gateway-api/tls/letsencrypt.yaml
kubectl -n gateway-system wait certificate/raspisatr-tls --for=condition=Ready --timeout=5m
# Secret raspisatr-tls создаёт cert-manager в gateway-system (не в dev-raspisatr),
# его использует listener https-homelab-rupreht Gateway public-gateway
# (подробнее — k8s/gateway-api/README.md, Application gateway-api).
```

Публичный вход из интернета (change `raspisatr-public-ingress`, порядок после
кластера):

```bash
# 7) MikroTik: WAN :80/:443 → 192.168.88.214 (wanIp — фактический WAN-IP, не в git)
sed 's|^:local wanIp ""$|:local wanIp "<WAN-IP>"|' mikrotik/public-ingress-raspisatr.rsc \
  > /tmp/public-ingress-raspisatr.rsc
scp /tmp/public-ingress-raspisatr.rsc 192.168.88.1:public-ingress-raspisatr.rsc
ssh 192.168.88.1 '/import file=public-ingress-raspisatr.rsc'
# повторный импорт: dst-nat 80/443 и forward accept 80/443 — already present

# 8) Cloudflare DNS (зона rupreht.ru, режим DNS only, proxied=false):
#    A raspisatr.homelab.rupreht.ru и wildcard A *.homelab.rupreht.ru → WAN-IP
#    (API-токен — Secret cert-manager/cloudflare-api-token, в git не попадает;
#    запись идемпотентно создаётся/сверяется через Cloudflare API)
```

Аварийный fallback (если ACME/Cloudflare недоступны): удалить Certificate
`raspisatr-tls`, выпустить сертификат от `homelab-ca` и вернуть Secret руками:

```bash
kubectl -n gateway-system delete certificate raspisatr-tls
k8s/raspisatr/tls/issue-cert.sh
kubectl -n gateway-system create secret tls raspisatr-tls \
  --cert="$HOME/.homelab-ca/raspisatr/tls.crt" \
  --key="$HOME/.homelab-ca/raspisatr/tls.key" \
  --dry-run=client -o yaml | kubectl apply -f -
```

Дальше — приложение в Argo CD (после PR в `main`): `argocd app sync raspisatr`
(первый синк: PreSync-Job'ы миграций идут по уже здоровому CNPG; при
первом синке из чистого состояния сначала примените `db-cluster.yaml` и
дождитесь `Ready`, как выше). До появления приложения в Argo CD проверка
рендера и применение вручную:

```bash
kustomize build k8s/raspisatr > /tmp/raspisatr.yaml
kubectl apply -f /tmp/raspisatr.yaml
```

## Публичный доступ (WAN)

`https://raspisatr.homelab.rupreht.ru` открыт из интернета (change
`raspisatr-public-ingress`, 24.12.2026):

- MikroTik (`mikrotik/public-ingress-raspisatr.rsc`): 2 dst-nat (`<WAN-IP>:80` и
  `<WAN-IP>:443` → `192.168.88.214`) + 2 точечных forward accept для `.214`;
  остальной WAN закрыт дефолтным `drop all from WAN not DSTNATed` (6443 и
  прочие LB-IP `.211`/`.212`/`.213` — недоступны).
- Cloudflare DNS (зона `rupreht.ru`, **DNS only** `proxied=false`): A
  `raspisatr.homelab.rupreht.ru` и wildcard A `*.homelab.rupreht.ru` → WAN-IP.
- Gateway `public-gateway` (бывший `raspisatr-gateway`, `gateway-api`):
  listener'ы `http-homelab-rupreht` (:80) и `https-homelab-rupreht` (:443) с
  hostname `*.homelab.rupreht.ru` и wildcard-сертификатом Let's Encrypt
  (`Certificate raspisatr-tls`, SAN `*.homelab.rupreht.ru`); редирект
  `public-http-redirect` — 301 → HTTPS для любого хоста зоны (Envoy в
  `Location` добавляет `:443`).
- Наружу публикуются только пути webui/api (`/app*`, `/static*`, `/calendar/*`,
  `/arrival/*`, `/cancel/*`, `/media/*`) на `raspisatr.homelab.rupreht.ru`;
  прочие хосты зоны и `/internal/*`, `/healthz`, `/metrics` — `404`.
- LAN DNS MikroTik (`raspisatr.homelab.rupreht.ru → 192.168.88.214`) и LAN-вход
  не меняются. Будущие `raspisatr-tg`/`raspisatr-max` покрыты wildcard DNS,
  сертификатом и listener'ами — нужен только HTTPRoute (отдельный change).
- Из LAN хайрпин на WAN-IP не работает (dst-nat требует `in-interface=ether1`)
  — внешние проверки — с внешнего хоста (не из LAN).

## Проверка

```bash
kubectl -n dev-raspisatr get cluster,valkey,pods,pvc,svc,gateway,httproute
kubectl -n dev-raspisatr get jobs
kubectl -n gateway-system get certificate raspisatr-tls            # READY=True, dnsNames ["*.homelab.rupreht.ru"]
curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login   # 200 0 (без -k)
echo | openssl s_client -connect 192.168.88.214:443 -servername raspisatr.homelab.rupreht.ru 2>/dev/null | openssl x509 -noout -issuer -dates -ext subjectAltName   # issuer Let's Encrypt, SAN DNS:*.homelab.rupreht.ru
# wildcard: любой хост зоны по HTTP → 301, по HTTPS → 404 (сертификат валиден)
curl -sS -o /dev/null -w '%{http_code} %{redirect_url}\n' --resolve foo.homelab.rupreht.ru:80:192.168.88.214 http://foo.homelab.rupreht.ru/x   # 301 https://foo.homelab.rupreht.ru:443/x
curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' --resolve foo.homelab.rupreht.ru:443:192.168.88.214 https://foo.homelab.rupreht.ru/   # 404 0
# из интернета (внешний хост, не LAN):
curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' https://raspisatr.homelab.rupreht.ru/app/login   # 200 0
curl -sS -o /dev/null -w '%{http_code} %{redirect_url}\n' http://raspisatr.homelab.rupreht.ru/app/login   # 301 https://raspisatr.homelab.rupreht.ru:443/app/login
curl -m 5 -o /dev/null -w '%{http_code}\n' https://raspisatr.homelab.rupreht.ru:8091/   # 000 (timeout — порт не открыт)
# MikroTik (ssh 192.168.88.1):
# /ip/firewall/nat/print where comment~"public ingress"       → 2 dst-nat (80/443)
# /ip/firewall/filter/print where comment~"public ingress"    → 2 accept (.214 :80/:443)
kubectl -n dev-raspisatr port-forward svc/webui 8091:8091 &                                  # локальная проверка
curl -s http://127.0.0.1:8091/healthz
# метрики: target up в vmselect / дашборд «raspisatr (dev)» в Grafana
# Распределение реплик (change fix-raspisatr-replica-anti-affinity): hard anti-affinity по hostname,
# при выводе nuc1/nuc2 вторая реплика остаётся Pending, а не садится к первой на оставшуюся ноду
# периметр (change remove-raspisatr-sidecar-proxy, design D-3):
kubectl -n dev-raspisatr get cnp   # 5 политик (4 raspisatr-* + valkey), все VALID=True
kubectl -n dev-raspisatr get deploy api dialog-service webui -o jsonpath='{range .items[*]}{.metadata.name}{"="}{range .spec.template.spec.containers[*]}{.name}{","}{end}{"\n"}{end}'   # api=api, dialog-service=dialog-service, webui=webui,proxy,
kubectl -n dev-raspisatr get svc api dialog-service -o jsonpath='{range .items[*]}{.metadata.name}{"="}{range .spec.ports[*]}{.port}{"->"}{.targetPort}{","}{end}{"\n"}{end}'   # api=8080->8080,8085->8085, dialog-service=8086->8086,
# из пода webui (или временного пода с его метками): api:8085 -> 200, dialog:8086 -> timeout; из monitoring — api:8085/dialog:8086 timeout
# sidecar webui (design D-4 вариант A) остаётся до app-change в raspisatr; после него — снять proxy/webui.conf и перевести Service на 8091
# сжатие, кэш и инлайн статики (change raspisatr-static-delivery + raspisatr-webui-own-static-headers, design D-1/D-2):
# /static/* жмёт, отдаёт ETag и Cache-Control сам webui (с тега v0.9.0-29-g9ae3535); nginx жмёт только HTML документов
curl -sS -o /dev/null -D - -H 'Accept-Encoding: gzip' -w 'size=%{size_download}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 'https://raspisatr.homelab.rupreht.ru/static/ui.css?v=v0.9.0-29-g9ae3535' | rg -i 'content-encoding|vary|cache-control|etag|size='   # gzip, vary: Accept-Encoding, cache-control: public, max-age=31536000, immutable, etag, size=13213 (несжатый 60814)
curl -sS -o /dev/null -D - --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/static/ui.css | rg -ci 'cache-control: public, max-age=3600'   # 1 — ровно один Cache-Control (без ?v= — час, не immutable)
curl -sS -o /dev/null -D - -H 'Accept-Encoding:' -w 'size=%{size_download}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/static/ui.css | rg -i 'content-encoding|size='   # без content-encoding, size=60814
curl -sS -o /dev/null -w '%{http_code}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/static/bulma.min.css   # 404 — Bulma удалена (ассеты: ui.css/auth.css/shell.js/островки/картинки)
curl -sS --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login | rg -c '<style>|rel="stylesheet"'   # 1 <style> (auth.css инлайном), 0 rel=stylesheet — внешнего render-blocking CSS нет
kubectl -n dev-raspisatr get cm raspisatr-proxy -o jsonpath='{.data.webui\.conf}' | rg -c 'gzip on;'   # 1 (после правки ConfigMap — rollout restart deploy/webui: subPath и nginx конфиг не перечитывают)
kubectl -n dev-raspisatr get pods -o custom-columns='NAME:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase' | rg 'api-|dialog-service-|valkey-'
kubectl -n dev-raspisatr get deploy api -o jsonpath='{.spec.template.spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[0].topologyKey}{"\n"}'
kubectl -n dev-raspisatr get deploy api -o jsonpath='{.spec.strategy.rollingUpdate.maxUnavailable}{"\n"}'   # 1
kubectl -n dev-raspisatr get valkey valkey -o jsonpath='{.spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[0].topologyKey}{"\n"}'
kubectl -n dev-raspisatr get valkey valkey -o jsonpath='{.spec.topologySpreadConstraints[0]}{"\n"}'   # maxSkew 1, hostname, DoNotSchedule
# Valkey HA (change valkey-ha-standalone-replicas): 2 пода primary/replica, метки ролей, PVC -0/-1, метрики
kubectl -n dev-raspisatr get pod -l app.kubernetes.io/name=valkey -o custom-columns='N:.metadata.name,NODE:.spec.nodeName,READY:.status.containerStatuses[*].ready,ROLE:.metadata.labels.hyperspike\.io/role'   # valkey-0 primary (nuc1), valkey-1 replica (nuc2)
kubectl -n dev-raspisatr get pvc | rg valkey   # valkey-data-valkey-0 (UID сохранён с 23.12.2026) и valkey-data-valkey-1 Bound 1Gi
kubectl -n dev-raspisatr exec valkey-0 -c valkey -- sh -c 'valkey-cli -h valkey -p 6379 SET ha:probe 1 && valkey-cli -h valkey -p 6379 GET ha:probe'   # OK / 1
kubectl -n dev-raspisatr delete pod <primary-pod>   # плановый failover ~9 с: метка primary переезжает на второй под, данные (GET) целы, app-поды переподключаются
kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481 &
curl -s 'localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=up{namespace="dev-raspisatr",pod=~"valkey-.*"}==1'   # valkey-0, valkey-1 (9121)
curl -s 'localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=valkey_cluster_ready{namespace="dev-raspisatr",name="valkey"}'   # 1
# Valkey: ресурсы экспортёра и отсутствие CPU-throttling (change fix-valkey-exporter-throttling-and-alert-pod)
kubectl -n dev-raspisatr get pod valkey-0 -o jsonpath='{range .spec.containers[*]}{.name}={.resources.limits.cpu}{"\n"}{end}'   # valkey=500m, metrics=1
kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481 &
curl -s 'localhost:8481/select/0/prometheus/api/v1/query' --data-urlencode 'query=100 * sum(rate(container_cpu_cfs_throttled_periods_total{namespace="dev-raspisatr",pod="valkey-0",container="metrics"}[5m])) / sum(rate(container_cpu_cfs_periods_total{namespace="dev-raspisatr",pod="valkey-0",container="metrics"}[5m]))'   # value < 25 (порог CPUThrottlingHigh); после рестарта пода — ждать 5 минут
```

## Обновление образов

1. В репозитории `raspisatr`: `make images-push` (тег — короткий git sha,
   сборка linux/amd64); проверить, что образы в `192.168.88.210:5000`.
2. В `k8s/raspisatr/kustomization.yaml` поменять `newTag` у девяти образов
   (один тег на все) — коммит в ветку, PR, после merge `argocd app sync raspisatr`.

## Ограничения Stage 1 (осознанные)

- Мессенджеры выключены (`bot-telegram`, `bot-max` — `replicas: 0`):
  `/tg/webhook`, `/max/*`, `TRANSPORT_*_WEBHOOK_BASE_URL` — Stage 2 (D-5);
  публичный wildcard-вход (`*.homelab.rupreht.ru`, DNS/сертификат/listener'ы)
  уже готов (change `raspisatr-public-ingress`) — для `raspisatr-tg`/`raspisatr-max`
  достаточно HTTPRoute и конфига приложения.
- `mail-relay` и `billing-driver-yookassa` выключены (`replicas: 0`,
  `BILLING_DRIVER=none`, `MAIL_RELAY_URL=` в api — штатная деградация).
- Образы `bot-max`/`billing-driver` в репозитории есть, но их секреты
  (`yookassa.key`, webhook-базы) не настроены до включения.
- Пароль/TLS Valkey — нет (`anonymousAuth`, только LAN-namespace с
  Cilium-политикой); бэкапов CNPG нет; TLS — Let's Encrypt (DNS-01 Cloudflare,
  автопродление cert-manager, change `raspisatr-letsencrypt-tls`; с change
  `open-external-grafana-sso` Certificate/ClusterIssuer — `k8s/gateway-api/tls/letsencrypt.yaml`),
  fallback — `homelab-ca` (`tls/issue-cert.sh`).
- Sidecar-прокси остался только у `webui` (`18091 → 8091`, `webui.conf`):
  без него `webui` теряет `X-Real-IP` клиента — Cilium Gateway ставит только
  `X-Forwarded-For`, а `server.TrustedClientIP` в `raspisatr` читает только
  `X-Real-IP` (лимит попыток входа схлопнулся бы на IP ingress-прокси).
  Снимается после отдельного change в `raspisatr` (webui читает адрес клиента
  из доверенного заголовка Gateway); `api` и `dialog-service` уже без sidecar
  (change `remove-raspisatr-sidecar-proxy`, design D-4 вариант A).
- Сжатие и кэш-заголовки статики с тега `v0.9.0-29-g9ae3535` отдаёт сам
  `webui` (change `webui-static-delivery` в `raspisatr`): `auth.css`
  (3 593 B) инлайнится в `<head>` auth-экранов (Bulma и `app.css` удалены),
  `/static/*` — gzip, `ETag`, `Cache-Control` (`immutable` для
  `?v=<AssetVersion>`, час иначе). Sidecar-nginx остался ради `X-Real-IP` и
  сжатия HTML документов (change `raspisatr-webui-own-static-headers`); при
  его снятии сжатие HTML должно переехать в `webui`.
- HTTP/2 (ALPN `h2`) на публичном входе нет: TLS-листенер Cilium 1.20.5 не
  анонсирует ALPN `h2` (`openssl s_client -alpn h2,http/1.1` → `No ALPN
  negotiated`), поэтому все хосты `*.homelab.rupreht.ru` отдаются по
  HTTP/1.1 — известное ограничение, не регрессия (`k8s/cilium/README.md`).

## Удаление / откат

```bash
# 1) MikroTik: снять публичный вход (действует сразу; LAN-доступ остаётся)
ssh 192.168.88.1 '/ip/firewall/nat remove [find where comment~"public ingress"]'
ssh 192.168.88.1 '/ip/firewall/filter remove [find where comment~"public ingress"]'
# 2) Cloudflare: удалить A-запись *.homelab.rupreht.ru (API/UI; A raspisatr — оставить)
# 3) Git/кластер: вернуть Gateway/TLS в raspisatr (k8s/gateway-api/* → k8s/raspisatr)
#    и letsencrypt.yaml (один SAN raspisatr.homelab.rupreht.ru), удалить mikrotik/public-ingress-raspisatr.rsc,
#    kubectl kustomize k8s/raspisatr | kubectl apply -f -
# Остаётся: Secret raspisatr-tls (cert-manager перевыпустит под один SAN),
# cert-manager/ClusterIssuer, LAN-доступ .214, A-запись raspisatr в Cloudflare.
```

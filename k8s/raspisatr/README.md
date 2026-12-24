# raspisatr в кластере — dev-стенд (namespace `dev-raspisatr`)

Манифесты Stage 1 продукта raspisatr в homelab-кластере (`thefish`):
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
| `kustomization.yaml` | сборка набора; `images` — тег один на все образы raspisatr (`1de5fdc`) + sidecar nginx-unprivileged по дайджесту |
| `db-cluster.yaml` | CNPG `Cluster raspisatr-db` (2 инстанса, nuc1/nuc2, `topolvm-thin-retain`) + `Database` CR `raspisatr` и `raspisatrcrm` (pgcrypto) |
| `valkey.yaml` | Valkey (hyperspike.io/v1): `standalone`, `anonymousAuth`, PVC 1Gi retain, Cilium networkPolicy, ServiceMonitor `release: monitoring` |
| `configmaps.yaml` | несекретный env юнитов (`api`, `ops`, `dialog`, `webui`) + конфиги sidecar-прокси (`/etc/nginx/conf.d/default.conf`) |
| `api.yaml` | Deployment api (2 реплики: pod-IP :8080 + внутренние контуры на 127.0.0.1:8085 через sidecar 18085) + Service `api` (8080 `http-metrics`, 8085 internal) |
| `dialog-service.yaml` | Deployment dialog-service (2 реплики: петля 8086 через sidecar 18086) + Service `dialog-service:8086` |
| `webui.yaml` | Deployment webui (1 реплика: петля 8091 через sidecar 18091; sidecar ставит `X-Real-IP` клиента из XFF Gateway) + Service `webui:8091` |
| `ops.yaml` | Deployment ops (1 реплика; /healthz на pod-IP:8090) |
| `disabled-units.yaml` | Deployment'ы `replicas: 0` для Stage 2/прода: `bot-telegram`, `bot-max`, `mail-relay`, `billing-driver-yookassa` |
| `migrate-jobs.yaml` | Job'ы `raspisatr-migrate` / `-crm` (ArgoCD hook `PreSync`, образ `raspisatr-migrate`, args goose) |
| `gateway.yaml` | Gateway `raspisatr-gateway` в `gateway-system` (LB-IP `192.168.88.214`, `raspisatr.homelab.rupreht.ru`; тенантная квота `dev-raspisatr` запрещает `nodeports=0`, а Cilium Gateway создаёт LB-Service с nodePort'ами), редирект 80→443, HTTPRoute в `dev-raspisatr` webui (`/app*, /static*, /calendar/*`) и api (`/arrival/*, /cancel/*, /media/*`) |
| `monitoring.yaml` | ServiceMonitor + VMServiceScrape `raspisatr-api` (`release: monitoring`), VMRule `raspisatr-alerts`, ConfigMap дашборда (`grafana_dashboard=1`) |
| `tls/letsencrypt.yaml` | ClusterIssuer `letsencrypt-prod` (ACME DNS-01 Cloudflare, email `git@rupreht.ru`) и Certificate `raspisatr-tls` в `gateway-system` (Secret `raspisatr-tls`, автопродление cert-manager) |
| `tls/issue-cert.sh` | аварийный fallback: серверный сертификат `raspisatr.homelab.rupreht.ru` от `homelab-ca` (ключи вне git) |

Связанные файлы вне каталога: `apps/raspisatr/application.yaml`,
`apps/homelab-project.yaml` (destination `dev-raspisatr`),
`mikrotik/dns-static-raspisatr.rsc` (A-запись → `.214`), исходные образы —
`raspisatr`/`deploy/k8s` (Dockerfile + bake), спека —
`raspisatr/openspec/changes/k8s-deploy/`.

## Первый запуск (бутстрап)

Порядок важен: namespace и секреты → CNPG → DSN → Valkey/TLS → синк.

```bash
# 0) namespace тенанта (идемпотентно; PSA restricted, квоты)
k8s/access/tenant.sh raspisatr

# 1) DNS-запись на роутере (LAN) — A raspisatr.homelab.rupreht.ru → 192.168.88.214
scp mikrotik/dns-static-raspisatr.rsc rupreht@192.168.88.1:
ssh rupreht@192.168.88.1 '/import file=dns-static-raspisatr.rsc'

# 2) секрет CNPG и кластер БД (в git секретов нет)
kubectl -n dev-raspisatr create secret generic raspisatr-db-credentials \
  --from-literal=username=raspisatr \
  --from-literal=password="$(openssl rand -hex 24)" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f k8s/raspisatr/db-cluster.yaml
kubectl -n dev-raspisatr wait cluster/raspisatr-db --for=condition=Ready --timeout=10m

# 3) DSN (пароль из credentials + CA CNPG; sslmode=verify-full)
PASS=$(kubectl -n dev-raspisatr get secret raspisatr-db-credentials -o jsonpath='{.data.password}' | base64 -d)
DSN="postgres://raspisatr:${PASS}@raspisatr-db-rw.dev-raspisatr.svc.cluster.local:5432"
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

# 6) TLS Let's Encrypt (cert-manager, DNS-01 Cloudflare):
#    ClusterIssuer letsencrypt-prod + Certificate raspisatr-tls (gateway-system)
kubectl apply -f k8s/raspisatr/tls/letsencrypt.yaml
kubectl -n gateway-system wait certificate/raspisatr-tls --for=condition=Ready --timeout=5m
# Secret raspisatr-tls создаёт cert-manager в gateway-system (не в dev-raspisatr),
# его использует listener https-raspisatr Gateway raspisatr-gateway.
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

## Проверка

```bash
kubectl -n dev-raspisatr get cluster,valkey,pods,pvc,svc,gateway,httproute
kubectl -n dev-raspisatr get jobs
kubectl -n gateway-system get certificate raspisatr-tls            # READY=True
curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login   # 200 0 (без -k)
echo | openssl s_client -connect 192.168.88.214:443 -servername raspisatr.homelab.rupreht.ru 2>/dev/null | openssl x509 -noout -issuer -dates -ext subjectAltName   # issuer Let's Encrypt, SAN raspisatr.homelab.rupreht.ru
kubectl -n dev-raspisatr port-forward svc/webui 8091:8091 &                                  # локальная проверка
curl -s http://127.0.0.1:8091/healthz
# метрики: target up в vmselect / дашборд «raspisatr (dev)» в Grafana
```

## Обновление образов

1. В репозитории `raspisatr`: `make images-push` (тег — короткий git sha,
   сборка linux/amd64); проверить, что образы в `192.168.88.210:5000`.
2. В `k8s/raspisatr/kustomization.yaml` поменять `newTag` у девяти образов
   (один тег на все) — коммит в ветку, PR, после merge `argocd app sync raspisatr`.

## Ограничения Stage 1 (осознанные)

- Мессенджеры выключены (`bot-telegram`, `bot-max` — `replicas: 0`): без
  публичного URL вебхука клиент боту не напишет; `/tg/webhook`, `/max/*`,
  `TRANSPORT_*_WEBHOOK_BASE_URL` — Stage 2 (D-5).
- `mail-relay` и `billing-driver-yookassa` выключены (`replicas: 0`,
  `BILLING_DRIVER=none`, `MAIL_RELAY_URL=` в api — штатная деградация).
- Образы `bot-max`/`billing-driver` в репозитории есть, но их секреты
  (`yookassa.key`, webhook-базы) не настроены до включения.
- Пароль/TLS Valkey — нет (`anonymousAuth`, только LAN-namespace с
  Cilium-политикой); бэкапов CNPG нет; TLS — Let's Encrypt (DNS-01 Cloudflare,
  автопродление cert-manager, change `raspisatr-letsencrypt-tls`), fallback —
  `homelab-ca` (`tls/issue-cert.sh`).

# Design

## Context

См. proposal.md — Why. Текущее состояние из репозитория и кластера:

- Cilium 1.20.5, `gatewayAPI.enabled=true`, LB IPAM (`CiliumLoadBalancerIPPool`
  `lab-pool` `192.168.88.200–240`), BGP Control Plane + L2-анонсы
  (`k8s/cilium/values.yaml`) — LAN-вход через `GatewayClass cilium` уже
  отработан на `grafana-gateway` (LB-IP `.212`) и `keycloak-http` (`.211`).
- Образец LAN-входа Grafana: `k8s/monitoring/grafana-gateway.yaml` (Gateway +
  HTTPRoute-редирект + HTTPRoute), сертификат — `k8s/monitoring/tls/issue-cert.sh`
  (CA `homelab-ca` в `~/.homelab-ca`, ключ вне git), Secret `grafana-tls`,
  DNS — `mikrotik/dns-static-grafana.rsc`.
- Alertmanager: 2 реплики (`alertmanagerSpec.replicas: 2`, anti-affinity,
  PVC 1Gi), Service `monitoring-kube-prometheus-alertmanager`
  (`9093/TCP, 8080/TCP`, ClusterIP) в ns `monitoring`; `--web.route-prefix`
  по умолчанию `/`, UI и `/api/v2/*` отдаются от корня (проверено
  port-forward'ом: `/` → 200, `/-/ready` → OK).
- LAN DNS раздаёт MikroTik (`192.168.88.1`): `grafana.homelab.lan` уже
  резолвится из LAN в `.212`; пул `.200–240` исключён из DHCP
  (`mikrotik/dhcp-reservations.rsc`).
- Свободные LB-IP: `.213` (первый после `.211`/`.212`, `.220` занят
  `public-gateway`).

## Goals / Non-Goals

**Goals:**

- LAN-вход `https://alertmanager.homelab.lan` на LB-IP `192.168.88.213` с
  TLS от `homelab-ca`, по образцу `grafana.homelab.lan`;
- HTTP :80 → HTTPS 301;
- воспроизводимость: манифест + скрипт сертификата + `.rsc`-скрипт DNS + README.

**Non-Goals:**

- WAN-публикация и аутентификация Alertmanager UI (см. Риски);
- изменения `grafana-gateway` / `public-gateway` / `mikrotik/bgp.rsc`;
- правки конфигурации Alertmanager (receiver'ы, маршруты, шаблоны Telegram).

## Decisions

### D1. Отдельный Gateway `alertmanager-gateway` с LB-IP `.213`

Копия подхода `grafana-gateway`: `gatewayClassName: cilium`, аннотация
`lbipam.cilium.io/ips: "192.168.88.213"` на `spec.infrastructure` (так Cilium
закрепляет адрес за сгенерированным Service), метка `bgp: advertise` — `/32`
анонсируется в MikroTik. Альтернатива «добавить listener/route в
`grafana-gateway`» отклонена: другой hostname, общий ресурс связал бы откат и
изменения двух сервисов; пул `.200–240` вмещает и `.213`.

Listener'ы: `http` (80) и `https` (443) с `hostname: alertmanager.homelab.lan`,
`allowedRoutes.namespaces.from: Same` (роут в том же ns `monitoring`), TLS
`mode: Terminate` с `certificateRefs: alertmanager-tls`.

### D2. TLS от `homelab-ca`, скрипт `issue-cert.sh` параметризован

Сертификат `alertmanager.homelab.lan` подписывается тем же лабораторным CA
`homelab-ca`, что уже доверен нодам и ноутбукам (см. `k8s/monitoring/README.md`
и `openspec/specs/access/developer-access`). `k8s/monitoring/tls/issue-cert.sh`
обобщается: необязательный аргумент — DNS-имя (по умолчанию
`grafana.homelab.lan`), каталог ключей — `$CA_DIR/<первая метка DNS-имени>`
(`grafana` / `alertmanager`), прежние вызовы без аргумента и переменные
`CERT_NAME`/`CERT_OUT_DIR`/`CERT_DAYS`/`HOMELAB_CA_DIR` работают как раньше.
Приватный ключ и CA остаются вне git (`~/.homelab-ca`); в кластер кладётся
Secret `alertmanager-tls` (ns `monitoring`) командой из README.

### D3. Backend — Service `monitoring-kube-prometheus-alertmanager:9093`

HTTPRoute ведёт на существующий Service, порт `9093` (plaintext HTTP внутри
кластера; внешний TLS терминирован на Gateway). Alertmanager за `--web.route-prefix=/`
отдаёт UI и `/api/v2/*` от корня, `--web.external-url` не задаётся: ссылки в UI
относительные, отдельные настройки `alertmanagerSpec` не требуются. Реплики
Alertmanager остаются в gossip-кластере по pod-IP — Gateway ходит только в
Service (round-robin на готовые реплики).

### D4. MikroTik: только LAN DNS-запись

`mikrotik/dns-static-alertmanager.rsc` (по образцу `dns-static-grafana.rsc`):
SETTINGS (`dnsName=alertmanager.homelab.lan`, `dnsAddress=192.168.88.213`,
`dnsTtl=1d`, `lanPrefix=192.168.88.`), sanity-проверки, create-if-missing,
отчёт `:put`. WAN не трогаем: dst-nat/forward для `.213` не добавляются
(в `.200–240` из WAN проброшен только `.220` — `public-ingress.rsc`).

## Риски / Trade-offs

- [UI Alertmanager без аутентификации] → любой клиент в LAN может создавать
  silences/читать алерты. Митигация: публикуем только в LAN (как Grafana),
  WAN закрыт; при потребности в SSO — отдельный change (прокси с OIDC).
- [Кворум etcd / ёмкость `nuc3`] → change не добавляет подов: переиспользуются
  существующие 2 реплики Alertmanager и Cilium Gateway; рестартов control-plane
  нет.
- [Закрытый контур] → новых образов и чартов нет; Cilium Gateway API и
  `homelab-ca` уже в кластере.
- [DNS на MikroTik] → без импорта `.rsc` имя не резолвится из LAN (при этом
  доступ по `--resolve` работает); импорт выполняет оператор, скрипт
  идемпотентен.
- [Чужой Host] → Listener и HTTPRoute матчат только
  `alertmanager.homelab.lan`; запрос с иным Host получает `400` (Envoy
  отклоняет несовпадение Host/SNI; при несовпадении SNI — `404`), до
  backend'а не доходит.

## Migration Plan

Порядок применения (все шаги идемпотентны):

1. Выпуск сертификата: `k8s/monitoring/tls/issue-cert.sh alertmanager.homelab.lan`
   → `~/.homelab-ca/alertmanager/tls.crt|tls.key` (ключи вне git).
2. Secret: `kubectl -n monitoring create secret tls alertmanager-tls ... --dry-run=client -o yaml | kubectl apply -f -`.
3. Gateway + HTTPRoute: `kubectl apply -f k8s/monitoring/alertmanager-gateway.yaml`
   → LB-IP `.213` выдан, BGP/L2 анонс, TLS на 443, редирект 80 → 443.
4. MikroTik: импорт `dns-static-alertmanager.rsc` (A-запись → `.213`).
5. Проверка из LAN: UI/API `200`, сертификат `homelab-ca`, редирект `301`,
   Grafana и доставка алертов не изменились.

Откат: `kubectl delete -f k8s/monitoring/alertmanager-gateway.yaml` (Gateway и
оба HTTPRoute; LB-IP `.213` автоматически возвращается в пул), удалить
A-запись на MikroTik (`/ip/dns/static/remove [find name="alertmanager.homelab.lan"]`)
и при желании Secret `alertmanager-tls` и каталог `~/.homelab-ca/alertmanager`.
Остаётся: Cilium Gateway API, `grafana-gateway`, сам Alertmanager — не
затрагиваются.

## Проверка принципов проекта

| Гейт (.clinerules/SDD.md) | Статус |
| --- | --- |
| Идемпотентность | да: `kubectl apply`, create-if-missing в `.rsc`, secret через `--dry-run=client` + apply |
| Секреты вне git | да: ключи сертификата и CA — в `~/.homelab-ca`, в кластере Secret; в git только скрипт и placeholder'ы |
| Пины версий | новых пинов нет: только Cilium Gateway API v1.6.3 и CA `homelab-ca` из `docs/versions.md` |
| Закрытый контур | да: новых образов/чартов нет |
| IP-план | да: `.213` из пула `.200–240` закрепляется в `docs/plan.md` |
| Ёмкость nuc3 | ок: новых подов нет |
| Кворум etcd | ок: control-plane не перезапускается |
| Откат | да: delete манифеста + удаление DNS-записи; описан выше |

## Open Questions

- Нужен ли Alertmanager UI с аутентификацией (SSO-прокси) — вне этого change;
  сейчас вход ограничен LAN, как у Grafana.

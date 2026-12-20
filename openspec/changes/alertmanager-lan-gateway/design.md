# Design

## Context

См. proposal.md — Why. Текущее состояние из репозитория и кластера:

- Cilium 1.20.5, `gatewayAPI.enabled=true`, LB IPAM (`CiliumLoadBalancerIPPool`
  `lab-pool` `192.168.88.200–240`), BGP Control Plane + L2-анонсы
  (`k8s/cilium/values.yaml`); занятые LB-IP: `.210` registry (`:5000`),
  `.211` `keycloak-gateway`, `.212` `grafana-gateway`, `.220` `public-gateway`.
- `k8s/monitoring/grafana-gateway.yaml`: Gateway `grafana-gateway` (LB-IP `.212`,
  TLS Secret `grafana-tls`) + HTTPRoute `grafana` и редирект 80→443.
- Alertmanager: 2 реплики (`alertmanagerSpec.replicas: 2`, anti-affinity,
  PVC 1Gi), Service `monitoring-kube-prometheus-alertmanager`
  (`9093/TCP, 8080/TCP`, ClusterIP) в ns `monitoring`; UI и `/api/v2/*` отдаютcя
  от корня.
- Сертификаты LAN-входов мониторинга — `k8s/monitoring/tls/issue-cert.sh`
  (`homelab-ca` в `~/.homelab-ca`, ключ вне git): `grafana.homelab.lan`
  (`grafana-tls`) и `alertmanager.homelab.lan` (`alertmanager-tls`).
- MikroTik (LAN DNS, `192.168.88.1`): `grafana.homelab.lan → 192.168.88.212`
  уже настроен (`mikrotik/dns-static-grafana.rsc`), пул `.200–240` исключён из
  DHCP.

## Goals / Non-Goals

**Goals:**

- один LB-IP `192.168.88.212` и один Gateway `monitoring-gateway` для
  `https://grafana.homelab.lan` и `https://alertmanager.homelab.lan`;
- SNI/Host-маршрутизация с раздельными сертификатами `homelab-ca`;
- HTTP :80 → HTTPS 301 для обоих hostname;
- воспроизводимость: один манифест + скрипт сертификата + `.rsc` DNS + README.

**Non-Goals:**

- перенос `sso.homelab.lan` (`.211`), `public-gateway` (`.220`) и registry
  (`.210:5000`) на `.212` — отдельные изменения/невозможно без смены TLS-модели;
- WAN-публикация и аутентификация Alertmanager UI;
- правки конфигурации Alertmanager.

## Decisions

### D1. Один Gateway `monitoring-gateway` на `.212` (SNI по hostname)

Gateway API позволяет несколько listener'ов на одном порту, если у них разные
`hostname`; Cilium/Envoy выбирает сертификат по SNI. Состав Gateway
`monitoring-gateway` (ns `monitoring`, `gatewayClassName: cilium`, аннотация
`lbipam.cilium.io/ips: "192.168.88.212"`, метка `bgp: advertise`):

- `http-grafana` (HTTP/80, `hostname: grafana.homelab.lan`);
- `http-alertmanager` (HTTP/80, `hostname: alertmanager.homelab.lan`);
- `https-grafana` (HTTPS/443, `hostname: grafana.homelab.lan`, TLS Terminate →
  Secret `grafana-tls`);
- `https-alertmanager` (HTTPS/443, `hostname: alertmanager.homelab.lan`, TLS
  Terminate → Secret `alertmanager-tls`).

`allowedRoutes.namespaces.from: Same` — все HTTPRoute в ns `monitoring`.

HTTPRoute'ы: `grafana-http-redirect`, `alertmanager-http-redirect` (RequestRedirect
→ https 301), `grafana` (→ `grafana:80`), `alertmanager`
(→ `monitoring-kube-prometheus-alertmanager:9093`).

Альтернативы: (а) один listener HTTPS без hostname с SAN-сертификатом на оба
имени — потребовал бы перевыпуска сертификатов и смешал бы два независимых
сертификата; (б) два Gateway на одном LB-IP — Cilium LB IPAM не выдаёт один IP
двум сервисам. Выбран вариант с двумя hostname-listener'ами.

Файлы: `k8s/monitoring/monitoring-gateway.yaml` заменяет
`k8s/monitoring/grafana-gateway.yaml` и `k8s/monitoring/alertmanager-gateway.yaml`.
Порядок переключения: удалить старые Gateway (освобождают `.212`), применить
новый — короткое (секунды) окно недоступности LAN-входа мониторинга. LB-IP `.213`
не используется.

### D2. TLS от `homelab-ca`, скрипт `issue-cert.sh` параметризован

`k8s/monitoring/tls/issue-cert.sh` принимает необязательный аргумент — DNS-имя
(по умолчанию `grafana.homelab.lan`), каталог ключей — `$CA_DIR/<первая метка>`
(`grafana` / `alertmanager`); прежние вызовы и переменные
(`CERT_NAME`/`CERT_OUT_DIR`/`CERT_DAYS`/`HOMELAB_CA_DIR`) работают как раньше.
Приватные ключи и CA — вне git (`~/.homelab-ca`), в кластере — Secret'ы
`grafana-tls` и `alertmanager-tls`.

### D3. Backend — существующие Service'ы, plaintext внутри кластера

`grafana:80` и `monitoring-kube-prometheus-alertmanager:9093`; TLS терминирован
на Gateway. Alertmanager за `--web.route-prefix=/` отдаёт UI и `/api/v2/*` от
корня, отдельные настройки `alertmanagerSpec` не нужны. Реплики Alertmanager
остаются в gossip-кластере по pod-IP.

### D4. MikroTik: только LAN DNS-запись

`mikrotik/dns-static-alertmanager.rsc` (по образцу `dns-static-grafana.rsc`):
SETTINGS (`dnsName=alertmanager.homelab.lan`, `dnsAddress=192.168.88.212`,
`dnsTtl=1d`, `lanPrefix=192.168.88.`), sanity-проверки, create-if-missing,
отчёт `:put`. WAN не трогаем: dst-nat/forward для `.212` не добавляются.

## Риски / Trade-offs

- [Общий IP для двух сервисов] → падение/ошибка Envoy на `.212` задевает оба
  LAN-входа; но Gateway — единственная точка входа и у Grafana уже сейчас,
  а маршрутизация по Host изолирует сервисы (чужой Host → `400`, неверный SNI →
  `404`). Alertmanager и Grafana — некритичные для кластера UI.
- [Окно переключения] → удаление старого Gateway освобождает `.212`, новый
  занимает его через несколько секунд; в это время LAN-вход Grafana/Alertmanager
  недоступен. Подов это не касается (Grafana/Alertmanager/алертинг работают).
- [UI Alertmanager без аутентификации] → вход только из LAN (как Grafana),
  WAN закрыт (dst-nat на `.212` нет).
- [Кворум etcd / ёмкость `nuc3`] → новых подов нет: переиспользуются
  существующий Envoy Gateway (Cilium) и 2 реплики Alertmanager.
- [Закрытый контур] → новых образов и чартов нет.
- [DNS на MikroTik] → без импорта `.rsc` имя `alertmanager.homelab.lan` не
  резолвится из LAN (проверка через `--resolve` работает); импорт идемпотентен.

## Migration Plan

Порядок применения (все шаги идемпотентны):

1. Сертификаты: `k8s/monitoring/tls/issue-cert.sh` (grafana — уже есть),
   `k8s/monitoring/tls/issue-cert.sh alertmanager.homelab.lan` → Secret'ы
   `grafana-tls`, `alertmanager-tls`.
2. Удалить старые Gateway/HTTPRoute: `kubectl delete -f
   k8s/monitoring/grafana-gateway.yaml -f
   k8s/monitoring/alertmanager-gateway.yaml` (если применялись) — `.212`
   освобождается.
3. Применить единый манифест: `kubectl apply -f
   k8s/monitoring/monitoring-gateway.yaml` → Gateway `monitoring-gateway` на
   `.212`, оба hostname отвечают `200`.
4. MikroTik: импорт `dns-static-alertmanager.rsc` (A-запись → `.212`).
5. Проверка из LAN: оба hostname `200`, сертификаты `homelab-ca`, редирект
   `301`, чужой Host `400`, `.213` свободен, доставка алертов не изменилась.

Откат: `kubectl delete -f k8s/monitoring/monitoring-gateway.yaml`, затем
восстановить из git прежние `grafana-gateway.yaml` / `alertmanager-gateway.yaml`
по коммиту `70489ff` (или один Gateway для Alertmanager — по желанию); удалить
A-запись `alertmanager.homelab.lan` на MikroTik. Остаётся: Secret'ы
`grafana-tls`/`alertmanager-tls`, ключи в `~/.homelab-ca`, сам Alertmanager.

## Проверка принципов проекта

| Гейт (.clinerules/SDD.md) | Статус |
| --- | --- |
| Идемпотентность | да: `kubectl apply`, create-if-missing в `.rsc`, secret через `--dry-run=client` + apply |
| Секреты вне git | да: ключи сертификатов и CA — в `~/.homelab-ca`, в кластере Secret'ы; в git только скрипт |
| Пины версий | новых пинов нет: Cilium Gateway API v1.6.3 и CA `homelab-ca` из `docs/versions.md` |
| Закрытый контур | да: новых образов/чартов нет |
| IP-план | да: новых LB-IP не занимается, `.212` обслуживает оба LAN-входа, `.213` свободен |
| Ёмкость nuc3 | ок: новых подов нет |
| Кворум etcd | ок: control-plane не перезапускается |
| Откат | да: delete манифеста + восстановление прежних из git; описан выше |

## Open Questions

- Переносить ли на `.212` также `sso.homelab.lan` (`.211`) и/или
  `public-gateway` (`.220`) — вне этого change (нужны cross-namespace
  HTTPRoute/ReferenceGrant для IdP и перенастройка dst-nat WAN для публичного
  входа; отдельное согласование с оператором).
- Нужен ли Alertmanager UI с аутентификацией (SSO-прокси) — сейчас вход
  ограничен LAN, как у Grafana.

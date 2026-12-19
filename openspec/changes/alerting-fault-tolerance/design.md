# Design

## Context

Мотивация — `proposal.md` (Why), контракт поведения —
`specs/observability/alerting-resilience/spec.md` и изменённое требование в
`specs/observability/centralized-telemetry/spec.md`. Текущее состояние
(проверено `kubectl` 19.12.2026):

- `kube-prometheus-stack` 96.8.1, namespace `monitoring`: Prometheus
  `v3.17.0-distroless` — `replicas: 1`, `nodeSelector: nuc1`, PVC 15Gi
  `topolvm-thin-retain` на `nuc1`; Alertmanager `v0.35.1-distroless` —
  `replicas: 1`, `nodeSelector: nuc1`, PVC 1Gi на `nuc1`; оба пода работают на
  `nuc1`.
- Маршрут `Watchdog` → receiver `null`; `alerts` → `telegram_configs` через
  Cloudflare Worker `tg-relay` (`https://tg-relay.rupreht.ru`), `wrangler@4.176.0`,
  `compatibility_date = "2026-12-18"`.
- Кластер: 3 control-plane ноды (`nuc1` 12GiB RAM, `nuc2` 16GiB RAM / ~21GiB
  доступно в thin-pool, `nuc3` 4 CPU / ~3.9GiB, свободно ~1.5GiB RAM), etcd
  кворум 2/3, TopoLVM без репликации, Cilium с BGP/LB IPAM.
- `nuc2`: `loki` 10Gi + `grafana` 1Gi; `nuc3`: `tempo` 10Gi.
- Дефект `kube-vip` на `nuc3`: в `vip_interface` осталось `wlp0s20f3` при
  реальном интерфейсе `wlo1` — failover control-plane VIP на `nuc3` не работает
  (`k8s/kube-vip/README.md`, `docs/plan.md`).

## Goals / Non-Goals

**Goals:**
- Переживать потерю ровно одной ноды (`nuc1`, `nuc2` или `nuc3`) без потери
  оценки правил и доставки алертов в Telegram.
- Внешний (вне кластера и домашней сети) контроль молчания `Watchdog` с
  тревогой и восстановлением в чат дежурного Telegram.
- Сохранить закрытый контур, пины версий, отсутствие секретов в git,
  идемпотентность и существующий канал `tg-relay`.
- Устранить дефект failover VIP на `nuc3`, чтобы потеря `nuc1` не ломала
  control-plane.

**Non-Goals:**
- Репликация TSDB метрик и данных Loki/Tempo/Grafana, бэкап метрик.
- Одновременная потеря двух нод (etcd 2/3) и автоматическое пересоздание
  локальных томов TopoLVM.
- Расследование причины одновременного ребута `nuc3` при выключении `nuc1`
  (наблюдение 02.12.2026) — отдельная задача эксплуатации.
- Внешний синтетический мониторинг приложений, дежурства/эскалации, MAX.

## Decisions

### 1. Alertmanager: 2 реплики в gossip-кластере, по PVC на реплику

Alertmanager HA не требует кворума: по `docs/high_availability.md` v0.35.1
(исходники тега `v0.35.1`) gossip работает без голосования, и `N` экземпляров
переживают до `N-1` отказов. Поэтому достаточно `replicas: 2`, а не 3
(экономия PVC/памяти, меньше шума при плановых рестартах).

- `alertmanagerSpec.replicas: 2`, `nodeSelector` убрать; вместо него
  `affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution` по
  `kubernetes.io/hostname` — реплики на разных нодах.
- `podManagementPolicy: Parallel` (поле есть в CRD `alertmanagers.monitoring.coreos.com/v1`,
  оператор v0.96.0): при недоступной ноде с `pod-0` реплика `pod-1` не ждёт
  `pod-0` и работает независимо.
- `storage.volumeClaimTemplate` 1Gi оставить: оператор создаёт отдельный PVC для
  каждой реплики; существующий PVC `...-0` на `nuc1`, новый `...-1` — на другой
  ноде.
- Оператор сам включает кластер при `replicas > 1` (сейчас при `replicas: 1`
  видно `--cluster.listen-address=` и peer на себя): `--cluster.listen-address=0.0.0.0:9094`,
  `--cluster.advertise-address`, `--cluster.peer` по headless-сервису
  `alertmanager-operated:9094` (TCP+UDP). Отдельные поля `cluster*` CRD
  (например `clusterPeerTimeout`) менять не требуется; поля `spec.cluster` в
  CRD v1 нет.
- Оставить `resources.requests` 50m/128Mi.

Альтернатива — 3 реплики: не даёт преимуществ без кворума, тратит ещё 1Gi и
требует третью ноду для 128Mi. Отклонено.

### 2. Prometheus: 2 реплики с независимыми локальными томами

`prometheusSpec.replicas: 2`; `nodeSelector` убрать. Существующий PVC `...-0`
привязан TopoLVM к `nuc1`, поэтому `pod-0` остаётся на `nuc1`, а `pod-1`
получает новый PVC 15Gi `topolvm-thin-retain` и размещается на `nuc2`:

- `affinity.podAntiAffinity` — required по `kubernetes.io/hostname`;
- `nodeAffinity` required `kubernetes.io/hostname In [nuc1, nuc2]` — не пускаем
  Prometheus на `nuc3` (4 CPU / ~3.9GiB, свободно ~1.5GiB RAM; на `nuc2` 16GiB);
- `retention: 15d`, `retentionSize: 12GiB`, `scrapeInterval: 30s` и
  `resources.requests` 500m/1Gi без изменений; TopoLVM `spare-gb` на `nuc2`
  учитывается предварительной проверкой `lvs`.
- Реплики шлют алерты в один сервис `alertmanager:9093`; меток реплики
  (`replicaExternalLabelId` и т. п.) не добавляем — алерты обеих реплик имеют
  одинаковые метки, Alertmanager группирует их и дедуплицирует уведомления
  через gossip-кластер (п. 1). История метрик не реплицируется: при падении
  ноды её TSDB недоступна (вне области).
- Prometheus `podManagementPolicy` в CRD нет; `pod-0` уже существует на `nuc1`,
  `pod-1` создаётся оператором сразу после scale-up.

Альтернативы: одна реплика Prometheus — не переживает потерю `nuc1`; внешний
Prometheus/Thanos — новый компонент и ресурсы, вне области.

### 3. Маршрут `Watchdog` → heartbeat-webhook релея

В `alertmanager.config.route.routes` вместо маршрута в `null`:

```yaml
- receiver: heartbeat
  matchers:
    - alertname = "Watchdog"
  group_wait: 0s
  group_interval: 1m
  repeat_interval: 1m
```

и receiver:

```yaml
- name: heartbeat
  webhook_configs:
    - url: 'https://tg-relay.rupreht.ru/heartbeat'
      send_resolved: false
      max_alerts: 1
      http_config:
        enable_http2: false
        authorization:
          type: Bearer
          credentials_file: '/etc/alertmanager/secrets/alertmanager-telegram/relay-token'
```

`Watchdog` (`vector(1)`) активен постоянно, поэтому webhook идёт раз в минуту.
Секрет не попадает в git: токен читается из уже смонтированного ключа
`relay-token` Secret `monitoring/alertmanager-telegram`. `enable_http2: false`
обязателен по той же причине, что и для telegram-интеграции (h2-поток до
Cloudflare не закрывается). Receiver `null` удаляется как неиспользуемый;
Telegram-алерты и их формат не меняются.

### 4. Dead-man switch в Cloudflare Worker `tg-relay` (Durable Object)

- Новый путь `GET|POST /heartbeat` с авторизацией `Authorization: Bearer <RELAY_SECRET>`
  (тот же секрет Worker, сравнение constant-time); без/с неверным токеном —
  `403`, состояние не меняется.
- Состояние (`lastSeen`, `alerted`) хранит один экземпляр Durable Object
  `Heartbeat` (binding `HEARTBEAT`, `idFromName("alertmanager")`), SQLite-бэкенд
  `new_sqlite_classes` (доступен на Workers Free; таймер — DO alarm, точность
  до секунд, переживает вытеснение изолята).
- `POST /heartbeat`: обновляет `lastSeen=now`, ставит alarm на
  `now + HEARTBEAT_TIMEOUT_MS`; если `alerted=true` — сначала отправляет в
  Telegram сообщение о восстановлении и сбрасывает `alerted=false`.
- `alarm()`: если `now - lastSeen >= HEARTBEAT_TIMEOUT_MS` и `!alerted` —
  отправляет в Telegram тревогу («нет heartbeat от Alertmanager …») и ставит
  `alerted=true`; повторных тревог до восстановления нет (одно сообщение за
  инцидент).
- `GET /heartbeat`: возвращает `{lastSeen, stale, alerted}` (без секретов) —
  для проверок из спек.
- `HEARTBEAT_TIMEOUT_MS = 5 * 60 * 1000` (5 минут; при heartbeat раз в минуту —
  5 пропусков; укладывается в порог ≤10 минут из спеки). Сообщения отправляются
  напрямую `fetch` в `api.telegram.org/bot<TG_BOT_TOKEN>/sendMessage` с
  `TG_CHAT_ID` (egress Cloudflare в Telegram работает).
- `wrangler.toml`: `[[durable_objects.bindings]]` (`HEARTBEAT`/`Heartbeat`) и
  `[[migrations]] tag = "v1"`, `new_sqlite_classes = ["Heartbeat"]`; версия
  `wrangler@4.176.0` и `compatibility_date = "2026-12-18"` не меняются, новых
  npm-зависимостей нет.
- Тесты: расширить `tg-relay/worker.test.mjs` (`node --test`, мок `fetch` и
  хранилища DO): `403` без/с неверным токеном, `POST` обновляет `lastSeen`,
  alarm отправляет тревогу один раз, восстановление шлёт сообщение и сбрасывает
  `alerted`, штатный heartbeat сообщений не шлёт.

Альтернативы: Cron Trigger + KV (лимит записи KV ~1000/сутки против 1440
heartbeat/сутки, грубее таймер); внешний healthchecks.io (третья сторона и
ручная настройка вне репозитория). Выбран DO — код и тесты в репозитории,
конфиг Worker воспроизводим.

### 5. `kube-vip` на `nuc3`: исправление `vip_interface`

На `nuc3` в `/etc/kubernetes/manifests/kube-vip.yaml` заменить значение env
`vip_interface` с `wlp0s20f3` на `wlo1` (команда `sed` и проверка — в
`k8s/kube-vip/README.md`, «Сверка `vip_interface`»), затем
`sudo systemctl restart kubelet` на `nuc3` (только одна нода). После проверки
обновить `docs/plan.md` и раздел «Сверка/Failover» `k8s/kube-vip/README.md`
(дефект снят). Манифест в репозитории не меняется: имя интерфейса индивидуально
для ноды и задаётся на ноде.

## Целевая среда

- 3 ноды `nuc1` `.11` / `nuc2` `.12` / `nuc3` `.13`, все control-plane,
  kubeadm v1.36.8, etcd-кворум 2/3, VIP `192.168.88.2` (kube-vip).
- Cilium 1.20.5 (BGP, LB IPAM, L2-анонсы), TopoLVM 0.43.0
  (`topolvm-thin-retain`, локальные LV, репликации нет).
- `monitoring`: kube-prometheus-stack 96.8.1 (Prometheus v3.17.0-distroless,
  Alertmanager v0.35.1-distroless), `scrapeInterval: 30s`.
- Внешний контур: Cloudflare Worker `tg-relay` (`https://tg-relay.rupreht.ru`,
  зона `rupreht.ru`), egress из LAN/кластера на `api.telegram.org` закрыт.
- Ёмкость: `nuc1` 12GiB RAM, `nuc2` 16GiB RAM и ~21GiB доступно в thin-pool
  (с учётом `spare-gb: 10GiB`), `nuc3` 4 CPU / ~3.9GiB RAM, ~1.5GiB свободно.

## Пины и поставка (закрытый контур)

- Версии не меняются: `kube-prometheus-stack` 96.8.1, образы
  `quay.io/prometheus/prometheus:v3.17.0-distroless` и
  `quay.io/prometheus/alertmanager:v0.35.1-distroless` уже закреплены в
  `images/common/images.list` и `docs/versions.md`; чарт доступен в
  `/opt/offline/charts/kube-prometheus-stack-96.8.1.tgz` (`images/onprem/build.sh`,
  `images/cloud/scripts/05-assets.sh`). Новых образов/чартов/зависимостей нет —
  офлайн-поставка не меняется.
- Worker: `wrangler@4.176.0`, `compatibility_date = "2026-12-18"`
  (`k8s/monitoring/alert-delivery/tg-relay/wrangler.toml`, `docs/versions.md`);
  деплой с машины оператора с интернетом (как сейчас), код — plain JS без
  npm-зависимостей, Durable Object binding в `wrangler.toml`.
- Пины и факт проверки фиксируются в `docs/versions.md` (журнал проверок) и
  README компонентов.

## Сетевые требования

- Новых DNS-записей, LB-IP, портов и правил MikroTik нет.
- Alertmanager → `https://tg-relay.rupreht.ru` (443/TCP, существующий egress);
  Worker → `https://api.telegram.org` (вне кластера).
- Gossip Alertmanager между подами: `9094/TCP` и `9094/UDP` через headless
  `alertmanager-operated` в pod-сети (Cilium, intra-cluster разрешён);
  Prometheus → `monitoring-kube-prometheus-alertmanager.monitoring:9093`.
- Control-plane VIP `192.168.88.2:6443` — без изменений, после исправления
  `vip_interface` на `nuc3` failover работает на `nuc2` и `nuc3`.

## Порядок применения и откат

Порядок (каждый шаг идемпотентен, две ноды одновременно не выключаются):

1. Проверить свободное место thin-pool на `nuc2` и `nuc3`:
   `sudo lvs -o lv_name,lv_size,data_percent nuc-vg` (ожидаемо `data_percent`
   с запасом ≥15GiB на `nuc2`); при нехватке — остановиться и зафиксировать.
2. Исправить `vip_interface` на `nuc3` и перезапустить kubelet (п. 5).
3. Обновить `tg-relay` (код, тесты, `wrangler.toml`), выполнить
   `node --check worker.js`, `node --test worker.test.mjs`,
   `npx wrangler@4.176.0 deploy`; проверить `/heartbeat` с токеном и без.
4. `helm upgrade --install monitoring prometheus-community/kube-prometheus-stack
   --version 96.8.1 --namespace monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml`
   с новыми values (реплики, affinity, маршрут `Watchdog`); дождаться
   `rollout status` StatefulSet'ов, проверить кластер Alertmanager, PVC,
   дедупликацию и heartbeat.
5. Обновить README (`k8s/monitoring/README.md`,
   `k8s/monitoring/alert-delivery/README.md`, `k8s/kube-vip/README.md`),
   `docs/plan.md`, `docs/versions.md`; выполнить сценарии проверки из спек,
   включая тест с выключением ровно одной ноды (`nuc1`) и тест молчания
   heartbeat.

Откат:

- Сначала вернуть в values маршрут `Watchdog` → `null` (или `alerts`) и
  `helm upgrade` (иначе webhook будет падать после отката Worker), затем
  откатить Worker: `npx wrangler@4.176.0 rollback` (или деплой предыдущей
  версии); Durable Object `Heartbeat` и его состояние остаются в аккаунте
  Cloudflare — удалить класс/миграцию отдельным `wrangler`-действием при
  необходимости.
- `helm upgrade` с `replicas: 1` и `nodeSelector: nuc1` возвращает прежнее
  размещение; после отката остаются лишние PVC `...-1` Prometheus (15Gi) и
  Alertmanager (1Gi) на других нодах — удалить вручную (`kubectl -n monitoring
  delete pvc ...`), данные на них не нужны.
- `kube-vip` на `nuc3` остаётся исправленным (`wlo1`) — откат не требуется.
- Правки README/`docs/plan.md`/`docs/versions.md` остаются как история решений.

## Risks / Trade-offs

- **TopoLVM без репликации** → PVC привязан к ноде: при падении ноды её реплика
  недоступна до возврата ноды; вторая реплика на другой ноде продолжает работу.
  История метрик упавшей ноды теряется (вне области).
- **Ёмкость thin-pool `nuc2`** (15Gi Prometheus + текущие 11Gi Loki/Grafana) →
  предварительная проверка `lvs` до `helm upgrade`, `retentionSize: 12GiB`
  сохранён; при нехватке — уменьшить PVC/retention отдельным change.
- **Кворум etcd 2/3** → тесты отказа выполняются только с одной выключенной
  нодой; `nuc3` не выводить одновременно с другой нодой. Неизвестная причина
  одновременного ребута `nuc3` 02.12.2026 остаётся риском: даже при потере
  кворума etcd поды на `nuc2` продолжают работать и доставлять алерты, а
  внешний dead-man switch сработает при полной потере контура.
- **Память `nuc3`** (~3.9GiB) → Prometheus ограничен `nodeAffinity` нодами
  `nuc1`/`nuc2`; на `nuc3` добавляется только Alertmanager (128Mi request).
- **Дубликаты уведомлений при сетевой партиции Alertmanager** → gossip без
  кворума может кратковременно отправить уведомление с обеих реплик; для
  homelab приемлемо, после восстановления связи nflog синхронизируется.
- **Ложная тревога dead-man switch при плановом рестарте Alertmanager дольше
  5 минут** → штатный рестарт короче порога; при затяжном обслуживании
  оператор ожидает тревогу, восстановление придёт автоматически.
- **Durable Object на Workers Free** → SQLite-бэкенд DO доступен на free-плане;
  если `wrangler deploy` вернёт ошибку тарифа/миграции, остановиться и
  зафиксировать (fallback — Cron Trigger + KV/healthchecks.io — отдельным
  решением).
- **Рост нагрузки от второй реплики Prometheus** (двойной scrape/оценка правил)
  → ~107k серий, `nuc2` 16GiB RAM и 8 CPU; проверить потребление после rollout.

## Проверка принципов проекта

| Гейт / принцип | Статус | Как обеспечено |
|---|---|---|
| Гейт proposal | ✓ | Why/What Changes/Capabilities/Impact + конкретная «Вне области» |
| Гейт specs | ✓ | `openspec validate alerting-fault-tolerance --strict` — валидно; сценарии с командами и ожидаемым выводом |
| Гейт design | ✓ | Целевая среда, пины и закрытый контур, сеть, порядок применения и откат, риски (etcd/TopoLVM/nuc3), этот раздел |
| Гейт tasks | ✓ | В `tasks.md`: файлы, команды проверки, трассировка `[US1]`–`[US4]`, фаза «Доводка» |
| Пины версий | ✓ | Версии не меняются (чарт 96.8.1, образы с дайджестами, `wrangler@4.176.0`) |
| Закрытый контур | ✓ | Новых образов/чартов нет; Worker деплоится из репозитория как сейчас |
| Секреты вне git | ✓ | Используется существующий Secret `alertmanager-telegram` (`relay-token`) и секреты Worker; в git только пути/placeholder |
| Идемпотентность | ✓ | `helm upgrade --install`, `kubectl apply`, `wrangler deploy` (миграция DO применяется один раз) |
| Топология/etcd | ✓ | Тест отказа — только одна нода; `nuc3` не выводится вместе с другой |
| TopoLVM | ✓ | Риск локальных томов зафиксирован; реплики на разных нодах |
| Ёмкость `nuc3` | ✓ | Prometheus на `nuc3` не размещается; Alertmanager +128Mi request |
| Definition of Done | ✓ | README компонентов, `docs/plan.md`, `docs/versions.md`, закрытые задачи, архив change — в `tasks.md` |

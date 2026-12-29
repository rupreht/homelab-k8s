# Design: удаление Telegram-доставки алертов

## Контекст

См. proposal.md — Why. Фактическое состояние репозитория и кластера на 29.12.2026:

- `k8s/monitoring/alert-delivery/` — Cloudflare Worker `tg-relay`
  (`worker.js`, `worker.test.mjs`, `wrangler.toml`), README; деплой —
  `cd k8s/monitoring/alert-delivery/tg-relay && npx wrangler@4.176.0 deploy`
  (`docs/versions.md`, пин `wrangler@4.176.0`, `compatibility_date = "2026-12-18"`).
- `k8s/monitoring/kube-prometheus-stack-values.yaml`: `alertmanager.templateFiles.telegram.tmpl`
  (`telegram.bounded.message`), receiver `alerts` с `telegram_configs`
  (`api_url: https://tg-relay.rupreht.ru`, файлы секрета), receiver `heartbeat`
  (`webhook_configs` на `/heartbeat`, Bearer `relay-token`), маршрут
  `Watchdog` → `heartbeat`, `alertmanagerSpec.secrets: [alertmanager-telegram]`.
- Кластер: релиз `monitoring` (kube-prometheus-stack 96.8.1, ревизия 34,
  `deployed`), Alertmanager 2 пода `Running` на `nuc1`/`nuc2`; Secret
  `monitoring/alertmanager-telegram` существует (2 ключа, 10 дней), монтируется
  в поды через `alertmanagerSpec.secrets`.
- Cloudflare: Worker `tg-relay` с custom domain `tg-relay.rupreht.ru`,
  Durable Object `Heartbeat` (миграция `v1`), секреты `RELAY_SECRET`,
  `TG_BOT_TOKEN`, `TG_CHAT_ID` — вне git.
- Спеки: `observability/centralized-telemetry` (4 требования Telegram-канала +
  упоминания в маршрутизации/kube-proxy), `observability/alerting-resilience`
  (2 требования релея + Telegram в сценариях доставки/реплик);
  `## Purpose` `observability/{node-health-alerts,network-health-alerts,bgp-monitoring}`.
- Незаархивированные changes с Telegram в дельтах спек:
  `alertmanager-lan-gateway` (требование «Доставка алертов не меняется»),
  `fix-valkey-exporter-throttling-and-alert-pod` (требование
  «Telegram-уведомление идентифицирует под и контейнер»),
  `monitor-nuc-hardware-metrics` (`## Purpose` про доставку в Telegram).

Доставка в MAX откладывалась отдельным change'ем
(`docs/versions.md`, запись `2026-12-19`); сейчас эта задача вне области.

## Goals / Non-Goals

**Goals:**

- убрать Telegram-канал целиком: код релея, конфигурацию Alertmanager, Secret,
  Worker, документацию, требования спек и упоминания в дельтах;
- Alertmanager остаётся рабочим: 2 реплики, gossip, `inhibit_rules`, интервалы
  группировки; алерты видны в UI/API `https://alertmanager.homelab.lan` и Grafana;
- идемпотентность и откат: `helm upgrade` с values без Telegram повторяем;
  откат — возврат values/каталога из git и пересоздание Secret/Worker.

**Non-Goals:**

- новый канал уведомлений (MAX, webhook, e-mail) — отдельный change;
- правки архивных changes и исторических записей `docs/versions.md`;
- Telegram-транспорт raspisatr (`k8s/raspisatr/`, `apps/raspisatr/`).

## Decisions

### D1. Конфигурация Alertmanager — дефолт чарта без доставки (`null` receiver)

`alertmanager.config` в `k8s/monitoring/kube-prometheus-stack-values.yaml`
заменяет дефолт чарта целиком, поэтому просто удалить `telegram_configs`
нельзя: нужен валидный receiver и маршрут. Целевой конфиг совпадает с
дефолтным конфигом kube-prometheus-stack 96.8.1 (проверено по
`images/onprem/assets/offline/charts/kube-prometheus-stack-96.8.1.tgz`,
`values.yaml` → `alertmanager.config`):

- `route.receiver: 'null'`, `route.routes`: `Watchdog` → `null` (как в дефолте);
- `receivers: - name: 'null'` — receiver без интеграций (валидная заглушка
  Alertmanager, уведомления не отправляются);
- `inhibit_rules`, `group_by: ['namespace']`, `group_wait: 30s`,
  `group_interval: 5m`, `repeat_interval: 12h`, `templates:
  - '/etc/alertmanager/config/*.tmpl'` — как в дефолте;
- удаляются: `templateFiles.telegram.tmpl`, `telegram_configs`, receiver
  `heartbeat` (`webhook_configs`), `alertmanagerSpec.secrets`.

`alertmanagerSpec` (replicas 2, `podManagementPolicy: Parallel`, anti-affinity,
PVC 1Gi, resources) не меняется. Альтернатива — оставить receiver `alerts` как
пустое имя — отклонена: `null` и маршрут `Watchdog` → `null` совпадают с
дефолтом чарта и переживают будущие апгрейды без расхождений.

### D2. Каталог `k8s/monitoring/alert-delivery/` удаляется целиком

Worker, тесты, `wrangler.toml` и README — единый артефакт снятого канала;
в репозитории он больше не нужен. История остаётся в git и
`docs/versions.md` (запись `2026-12-19`).

### D3. Порядок применения: values → Secret → Worker

1. `helm -n monitoring upgrade --install monitoring <чарт> --version 96.8.1 -f k8s/monitoring/kube-prometheus-stack-values.yaml`
   — оператор обновляет CR Alertmanager и генерируемый Secret конфига
   (`...-generated`), поды Alertmanager перезапускаются без ссылки на Secret
   `alertmanager-telegram`.
2. Дождаться `Running` обоих подов Alertmanager и проверить конфиг
   (receiver `null`, нет интеграций, `spec.secrets` пуст).
3. Удалить Secret `monitoring/alertmanager-telegram` (порядок важен до
   удаления Worker — иначе Alertmanager слал бы запросы на живой релей).
4. Удалить Cloudflare Worker `tg-relay`: `cd k8s/monitoring/alert-delivery/tg-relay`
   уже удалён из репозитория, поэтому удаление выполняется из любого каталога
   с `wrangler@4.176.0` (нужен `CLOUDFLARE_API_TOKEN`/логин оператора):
   `npx wrangler@4.176.0 delete tg-relay --force` — снимает Worker, custom
   domain `tg-relay.rupreht.ru`, Durable Object `Heartbeat` и его секреты.
   Если доступа к Cloudflare из окружения агента нет, команда и ожидаемый
   вывод фиксируются в tasks.md для оператора.

Альтернатива — удалить Secret первым — отклонена: поды Alertmanager не смогли бы
подняться до `helm upgrade` (том секрета не создастся).

### D4. Спеки: дельта change'а + очистка `Purpose` и дельт активных changes

Канонические `observability/centralized-telemetry` и
`observability/alerting-resilience` меняются дельтой этого change'а
(`REMOVED`/`MODIFIED`/`ADDED`) — переносит `openspec archive`. Руками (по
SDD) правится только `## Purpose` в каноне и в дельтах чужих changes: там
Telegram упоминается как путь доставки, и без правки после архивации
незаархивированного change'а упоминание вернулось бы в канон. В дельтах
активных changes правится только текст требований/сценариев:

- `alertmanager-lan-gateway`: требование «Доставка алертов не меняется» —
  убрать Telegram-специфику (проверка появления алерта в `/api/v2/alerts`);
- `fix-valkey-exporter-throttling-and-alert-pod`: требование
  «Telegram-уведомление идентифицирует под и контейнер» удаляется (шаблона
  больше нет), требование про CPU-лимит vmstorage остаётся;
- `monitor-nuc-hardware-metrics`: `## Purpose` — «попадают в Alertmanager»
  вместо «Alertmanager → Telegram».

`proposal.md`/`design.md`/`tasks.md` этих changes не переписываются (контекст
своего времени, включая фактические записи проверок).

### D5. Документация

- `k8s/monitoring/README.md`: из «Файлов» убрана строка `alert-delivery/`,
  из «Схемы» — ветки Telegram/heartbeat, из «Предварительных требований» —
  Telegram-бот и Cloudflare, из «Установки» — шаг 2.5, из «Проверки» —
  Telegram-счётчики и рендер шаблона, из «Полезных параметров» — Telegram в
  Alertmanager и Secret `alertmanager-telegram`, из «Диагностики» — строки про
  Telegram-доставку и `alertmanager-telegram`, из «Удаления» — Secret
  `alertmanager-telegram`; добавлена пометка о снятом канале
  (change `remove-alertmanager-telegram`).
- `docs/plan.md`: убраны упоминания Telegram-доставки и релея в «Текущем
  состоянии», «Что развёрнуто» (Observability) и сводной строке.
- `docs/versions.md`: из таблицы «Пины» удалена строка Cloudflare Worker
  `tg-relay` (файлы пина удалены); в журнал раздела 4 добавлена запись
  `2026-12-29 — Удаление Telegram-доставки алертов (remove-alertmanager-telegram)`
  с командами и результатом проверки; исторические записи (`2026-12-19` и др.)
  остаются.

### D6. Комментарии шапок правил алертов

В `k8s/monitoring/{argocd,bgp,hubble,network,node-memory}-alerts.yaml` и
`k8s/hw-monitoring/hw-alerts.yaml` фраза «Alertmanager → Telegram» заменяется
на «Alertmanager» (путь доставки — VMAlert → Alertmanager, без внешнего канала).

## Риски

- **Alertmanager не стартует после `helm upgrade`**, если из values забыть
  убрать `alertmanagerSpec.secrets` (в кластере Secret уже удалён) или
  оставить `telegram_configs` без файлов секрета — проверка `helm template` до
  применения и `kubectl -n monitoring rollout status
  sts/alertmanager-monitoring-kube-prometheus-alertmanager` после.
- **Окно без доставки уведомлений**: после удаления Telegram алерты никуда не
  уходят (только UI/API/Grafana); это осознанное решение оператора, новый
  канал — отдельный change. Риск пропустить алерт ночью фиксируется.
- **Порядок удаления Secret/Worker**: при удалении Worker раньше Secret
  Alertmanager получит ошибки доставки в логах (не критично, но шумно) —
  порядок D3 соблюдается.
- **Недоступность Cloudflare из окружения агента**: `wrangler delete` может
  потребовать токен оператора; тогда удаление Worker выполняет оператор по
  команде из tasks.md (канал уже не используется кластером, риска для алертов
  нет).
- **Незаархивированные changes** (`alertmanager-lan-gateway`,
  `fix-valkey-exporter-throttling-and-alert-pod`, `monitor-nuc-hardware-metrics`)
  при архивации не вернут Telegram-требования благодаря правке дельт (D4).
- Топология/кворум/TopoLVM: изменение не затрагивает ноды, etcd и PVC
  (кроме перезапуска подов Alertmanager при `helm upgrade` — по одному, второй
  экземпляр остаётся в строю).

## Проверка принципов проекта

1. **Spec-First**: change `remove-alertmanager-telegram` с proposal, specs,
   design, tasks; реализация — после артефактов.
2. **Пины**: новых пинов нет; пин `wrangler@4.176.0` уходит вместе с артефактом
   из `docs/versions.md`; версии чарта/образов не меняются.
3. **Идемпотентность и обратимость**: `helm upgrade --install` повторяем;
   `kubectl delete secret ... --ignore-not-found` повторяем; `wrangler delete
   --force` при отсутствии Worker завершается безвредно. Откат — см. ниже.
4. **Проверяемость**: каждый сценарий спек — команда с ожидаемым выводом;
   факты фиксируются в tasks.md и `docs/versions.md`.
5. **Документация на русском, без секретов**: реальные значения токенов не
   появляются; README/план/журнал обновлены.

## Порядок применения (команды)

```bash
# 1) Values (чарт из офлайн-набора или helm repo)
helm upgrade --install monitoring \
  images/onprem/assets/offline/charts/kube-prometheus-stack-96.8.1.tgz \
  --version 96.8.1 --namespace monitoring \
  -f k8s/monitoring/kube-prometheus-stack-values.yaml
kubectl -n monitoring rollout status sts/alertmanager-monitoring-kube-prometheus-alertmanager --timeout=180s

# 2) Убедиться, что Alertmanager поднялся на новом конфиге (receiver null, без secrets)
kubectl -n monitoring get secret alertmanager-monitoring-kube-prometheus-alertmanager-generated \
  -o jsonpath='{.data.alertmanager\.yaml\.gz}' | base64 -d | gunzip | rg -n 'receiver:|receivers:|telegram|webhook'
kubectl -n monitoring get alertmanager monitoring-kube-prometheus-alertmanager -o jsonpath='{.spec.secrets}'

# 3) Удалить Secret канала
kubectl -n monitoring delete secret alertmanager-telegram --ignore-not-found

# 4) Удалить Cloudflare Worker (нужен токен/логин оператора)
npx wrangler@4.176.0 delete tg-relay --force
```

## Откат

- **Кластер**: `git revert` коммита change'а (возвращает
  `k8s/monitoring/alert-delivery/` и прежние values), пересоздать Secret
  `monitoring/alertmanager-telegram` по `alert-delivery/README.md` (ключи
  `relay-token`, `chat-id`), затем `helm upgrade` kube-prometheus-stack с
  прежними values; если Worker уже удалён — `npx wrangler@4.176.0 deploy` из
  восстановленного каталога и задать секреты Worker (`RELAY_SECRET`,
  `TG_BOT_TOKEN`, `TG_CHAT_ID`).
- **Остаётся после отката**: PVC Alertmanager и его данные не затрагивались;
  после удаления Secret'а/Worker'а в кластере и Cloudflare ничего не остаётся
  (Durable Object удаляется вместе с Worker); DNS-запись
  `tg-relay.rupreht.ru` уходит вместе с custom domain.

## Проверка (кратко)

- `rg -n 'alertmanager-telegram|tg-relay|telegram\.tmpl|telegram_configs' k8s/ docs/plan.md openspec/specs/ openspec/changes --glob '!openspec/changes/archive/**' --glob '!openspec/changes/remove-alertmanager-telegram/**'` → пусто (кроме исторической записи `docs/versions.md`).
- `helm template monitoring images/onprem/assets/offline/charts/kube-prometheus-stack-96.8.1.tgz -n monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml | rg -n 'telegram|heartbeat|alertmanager-telegram'` → пусто; в сгенерированном конфиге `receiver: null`.
- `openspec validate remove-alertmanager-telegram --strict` → valid;
  `openspec validate --all --strict` → без новых ошибок.
- Кластер: `kubectl -n monitoring get secret alertmanager-telegram` → `NotFound`;
  поды Alertmanager `2/2 Running`; `curl -sk https://alertmanager.homelab.lan/api/v2/status` → `200`.

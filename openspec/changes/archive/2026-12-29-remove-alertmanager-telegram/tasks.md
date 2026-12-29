# Tasks: удаление Telegram-доставки алертов (`remove-alertmanager-telegram`)

## 1. Удаление каталога `alert-delivery`

- [x] 1.1 Удалить каталог `k8s/monitoring/alert-delivery/` целиком
  (`tg-relay/worker.js`, `tg-relay/worker.test.mjs`, `tg-relay/wrangler.toml`,
  `README.md`). Проверка: `test ! -e k8s/monitoring/alert-delivery && echo removed`
  → `removed`. **Выполнено**: `removed`.

## 2. Values Alertmanager без Telegram-доставки

- [x] 2.1 В `k8s/monitoring/kube-prometheus-stack-values.yaml`: убрать
  `alertmanager.templateFiles.telegram.tmpl`, receiver `alerts` с
  `telegram_configs`, receiver `heartbeat` с `webhook_configs` и маршрут
  `Watchdog` → `heartbeat`; привести `alertmanager.config` к дефолту чарта
  96.8.1 (receiver `null`, `Watchdog` → `null`, `receivers: - name: 'null'`,
  `templates` glob, `inhibit_rules` и интервалы как были); обновить
  комментарии шапки values (строки про `tg-relay`/`heartbeat`/`Telegram`).
  Проверка: `helm template monitoring images/onprem/assets/offline/charts/kube-prometheus-stack-96.8.1.tgz -n monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml | rg -n 'telegram|tg-relay|heartbeat'`
  → пусто (трассировка: спека «Алерты и их маршрутизация в Alertmanager»,
  сценарий «Доставка уведомлений отключена»). **Выполнено**: пусто;
  сгенерированный `alertmanager.yaml`: `receiver: "null"`,
  `receivers: - name: "null"`, маршрут `Watchdog` → `null`, `inhibit_rules`
  и `templates` штатные.
- [x] 2.2 Убрать `alertmanagerSpec.secrets: [alertmanager-telegram]` и
  обновить комментарий про секрет в values. Проверка:
  `helm template monitoring images/onprem/assets/offline/charts/kube-prometheus-stack-96.8.1.tgz -n monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml | rg -n -B2 -A8 'kind: Alertmanager$' | rg -n 'secrets'`
  → пусто. **Выполнено**: в отрендеренном CR `Alertmanager` секретов нет;
  живой CR: `kubectl -n monitoring get alertmanager monitoring-kube-prometheus-alertmanager -o jsonpath='{.spec.secrets}'` → пусто.

## 3. Спеки

- [x] 3.1 Убрать Telegram из `## Purpose` канонических спек
  `openspec/specs/observability/node-health-alerts/spec.md`,
  `openspec/specs/observability/network-health-alerts/spec.md`,
  `openspec/specs/observability/bgp-monitoring/spec.md` (SDD: `Purpose`
  правится руками; требования — дельтой change'а). Проверка:
  `rg -n 'Telegram|telegram' openspec/specs/observability/{node-health-alerts,network-health-alerts,bgp-monitoring}/spec.md`
  → пусто. **Выполнено**: пусто. Также обновлён `## Purpose`
  `observability/alerting-resilience` и сценарий «Алерты по метрикам Hubble»
  в каноне `observability/centralized-telemetry` (Telegram в тексте и
  названии сценария убраны).
- [x] 3.2 Очистить дельты незаархивированных changes, чтобы архивация не
  вернула Telegram-требования: `alertmanager-lan-gateway/specs/...`
  (требование «Доставка алертов не меняется» — без Telegram-интеграции),
  `fix-valkey-exporter-throttling-and-alert-pod/specs/...` (удалить
  требование «Telegram-уведомление идентифицирует под и контейнер»),
  `monitor-nuc-hardware-metrics/specs/...` (`## Purpose` — «попадают в
  Alertmanager»). Проверка:
  `rg -n 'Telegram|telegram|tg-relay' openspec/changes --glob '*/specs/**' --glob '!archive/**'`
  → пусто. **Выполнено**: пусто (кроме самого change'а
  `remove-alertmanager-telegram` до архивации).
- [x] 3.3 `openspec validate remove-alertmanager-telegram --strict` → valid;
  `openspec validate --all --strict` → без новых ошибок (трассировка:
  спеки «Алерты и их маршрутизация в Alertmanager», «Доставка уведомлений
  отключена (receiver-заглушка `null`)», «Оценка правил и алерты переживают
  потерю одной ноды», «Все реплики Alertmanager получают все алерты»).
  **Выполнено**: `Change 'remove-alertmanager-telegram' is valid`;
  `openspec validate --all --strict` → `29 passed, 0 failed`.

## 4. Документация

- [x] 4.1 `k8s/monitoring/README.md`: убрать строку `alert-delivery/` из
  «Файлов», ветки Telegram/heartbeat из «Схемы», Telegram-бот/Cloudflare из
  «Предварительных требований», шаг 2.5 из «Установки», Telegram-счётчики и
  рендер шаблона из «Проверки», Telegram/Secret `alertmanager-telegram` из
  «Полезных параметров», «Диагностики» и «Удаления», послеблочную сноску про
  `wrangler`; отметить в «Полезных параметрах» (Alertmanager), что доставка
  уведомлений отключена (receiver-заглушка `null`). Проверка:
  `rg -n 'Telegram|telegram|tg-relay|alert-delivery|alertmanager-telegram|wrangler' k8s/monitoring/README.md`
  → пусто. **Выполнено**: пусто; остались только упоминания имени change'а
  `remove-alertmanager-telegram` (2 строки) в пометках об отключённой
  доставке.
- [x] 4.2 `docs/plan.md`: убрать упоминания Telegram-доставки и релея из
  «Текущего состояния», «Что развёрнуто» (строка Observability) и сводной
  строки; отметить, что доставка внешних уведомлений отключена. Проверка:
  `rg -n 'Telegram|telegram|tg-relay|alert-delivery|alertmanager-telegram' docs/plan.md`
  → пусто. **Выполнено**: только имя change'а `remove-alertmanager-telegram`
  в двух строках.
- [x] 4.3 `docs/versions.md`: удалить строку пина Cloudflare Worker `tg-relay`
  и `tg-relay` из таблицы апгрейдов; добавить запись журнала
  `2026-12-29 — Удаление Telegram-доставки алертов (remove-alertmanager-telegram)`
  с командами и фактическими результатами (исторические записи остаются).
  Проверка: `rg -n 'tg-relay' docs/versions.md` → только исторические записи
  19.12.2026/21.12.2026 и новая запись `2026-12-29` (в таблицах пинов — нет).
  **Выполнено**: строка пина и строка апгрейдов удалены, запись журнала
  добавлена.
- [x] 4.4 Комментарии шапок правил алертов: в
  `k8s/monitoring/{argocd,bgp,hubble,network,node-memory}-alerts.yaml` и
  `k8s/hw-monitoring/hw-alerts.yaml` заменить «Alertmanager → Telegram» на
  «Alertmanager». Проверка: `rg -n 'Telegram|telegram' k8s/monitoring/*.yaml k8s/hw-monitoring/*.yaml`
  → пусто (кроме values? values уже очищен в 2.1). **Выполнено**: совпадения
  только с именем change'а `remove-alertmanager-telegram` в комментариях
  values.

## 5. Применение в кластере и Cloudflare

- [x] 5.1 `helm -n monitoring upgrade --install monitoring
  images/onprem/assets/offline/charts/kube-prometheus-stack-96.8.1.tgz
  --version 96.8.1 --namespace monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml`
  и `kubectl -n monitoring rollout status
  sts/alertmanager-monitoring-kube-prometheus-alertmanager --timeout=180s` →
  `successfully rolled out`, оба пода `Running`. **Выполнено**: ревизия 35
  `deployed`; `partitioned roll out complete: 2 new pods have been updated`;
  поды `alertmanager-...-0` (`nuc1`) и `-1` (`nuc2`) — `2/2 Running`.
- [x] 5.2 Проверить сгенерированный конфиг Alertmanager (receiver `null`, нет
  `telegram_configs`/`webhook_configs`, `spec.secrets` пуст), затем удалить
  Secret: `kubectl -n monitoring delete secret alertmanager-telegram
  --ignore-not-found`; `kubectl -n monitoring get secret alertmanager-telegram`
  → `NotFound` (трассировка: сценарий «Доставка уведомлений отключена»).
  **Выполнено**: в `...-generated` — `receiver: "null"`, `receivers: - name:
  "null"`, интеграций нет; в секрете `...-alertmanager` остался только ключ
  `alertmanager.yaml`; Secret удалён (`deleted`), `get secret
  alertmanager-telegram` → `NotFound`; `curl -sk
  https://alertmanager.homelab.lan/api/v2/status` → `200`, `/api/v2/alerts` →
  8 активных алертов.
- [x] 5.3 Удалить Cloudflare Worker `tg-relay`
  (`CLOUDFLARE_API_TOKEN`/логин оператора): `npx wrangler@4.176.0 delete tg-relay --force`
  → Worker, custom domain `tg-relay.rupreht.ru` и Durable Object `Heartbeat`
  удалены; при отсутствии доступа к Cloudflare у агента — команда и ожидаемый
  вывод фиксируются здесь для оператора. **Выполнено**: `npx wrangler@4.176.0
  delete tg-relay --force` → `Successfully deleted tg-relay`;
  `GET /accounts/{id}/workers/scripts` и `/workers/domains` пусты;
  `dig @1.1.1.1 tg-relay.rupreht.ru A` → записей нет (только SOA зоны
  `rupreht.ru`).

## 6. Проверка

- [x] 6.1 `rg -n 'alertmanager-telegram|tg-relay|telegram\.tmpl|telegram_configs|alert-delivery'
  k8s/ docs/plan.md openspec/specs/ openspec/changes --glob '!openspec/changes/archive/**'
  --glob '!openspec/changes/remove-alertmanager-telegram/**' --glob '!docs/versions.md'`
  → пусто. **Выполнено**: совпадения только в архивной записи change'а
  (`openspec/changes/archive/2026-12-29-remove-alertmanager-telegram/`,
  история) и в исторических записях `docs/versions.md`; в `k8s/` и
  `openspec/specs/` — только имя change'а `remove-alertmanager-telegram` и
  новое требование о его отсутствии.
- [x] 6.2 Кластер: поды Alertmanager `2/2 Running`, `curl -sk -o /dev/null -w
  '%{http_code}' https://alertmanager.homelab.lan/api/v2/status` → `200`,
  `kubectl -n monitoring get secret alertmanager-telegram` → `NotFound`.
  **Выполнено**: `2/2 Running` (`nuc1`/`nuc2`), `200`, `NotFound`.
- [x] 6.3 `openspec validate --all --strict` → `0 failed`. **Выполнено**:
  `29 passed, 0 failed`.

## 7. Доводка

- [x] 7.1 Закрыть задачи фактическими результатами, `git add`/`git commit` в
  ветке `chore/remove-alertmanager-telegram`, открыть PR в `main`.
  **Выполнено**: коммит `112c8cf` в ветке `chore/remove-alertmanager-telegram`,
  PR #75 в `main` открыт.
- [x] 7.2 Архивировать change (`openspec archive remove-alertmanager-telegram`)
  после мержа PR — обновляет канон `openspec/specs/observability/*`.
  **Выполнено**: `openspec archive remove-alertmanager-telegram --yes` →
  archived as `2026-12-29-remove-alertmanager-telegram`, канон
  `observability/{alerting-resilience,centralized-telemetry}` обновлён
  (+3 / ~2 / -8 требований/дельт).

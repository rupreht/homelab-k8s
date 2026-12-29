# Spec Delta

## REMOVED Requirements

### Requirement: Доставка алертов в Telegram через релей Cloudflare

**Reason**: Telegram-доставка снята с эксплуатации (change `remove-alertmanager-telegram`): Cloudflare Worker `tg-relay`, Secret `monitoring/alertmanager-telegram` и `telegram_configs` удалены, уведомления наружу не отправляются.

**Migration**: доставки нет; алерты остаются в Alertmanager UI/API (`https://alertmanager.homelab.lan`) — см. требования «Алерты и их маршрутизация в Alertmanager» (MODIFIED) и «Доставка уведомлений отключена (receiver-заглушка `null`)» (ADDED). Новый канал уведомлений — отдельный change.

### Requirement: Маршрутизация алертов в Telegram

**Reason**: receiver с `telegram_configs` и webhook `/heartbeat` релея `tg-relay` удалены (change `remove-alertmanager-telegram`).

**Migration**: Alertmanager маршрутизирует все алерты (включая `Watchdog`) в receiver-заглушку `null` без интеграций — см. требование «Доставка уведомлений отключена (receiver-заглушка `null`)» (ADDED).

### Requirement: Секреты канала уведомлений вне git

**Reason**: Secret `monitoring/alertmanager-telegram` и secret-переменные Cloudflare Worker `tg-relay` удалены вместе с каналом (change `remove-alertmanager-telegram`).

**Migration**: секретов канала уведомлений нет; общий принцип «секретов в git нет» остаётся и покрыт требованием «Учётные данные Grafana не хранятся в git».

### Requirement: Воспроизводимость и пины релея Telegram

**Reason**: релей `tg-relay` и его конфигурация (`wrangler.toml`, `compatibility_date`, пин `wrangler`) удалены из репозитория и из реестра `docs/versions.md` (change `remove-alertmanager-telegram`).

**Migration**: пинов релея нет; пины остальных компонентов наблюдаемости — по требованию «Поставка в закрытом контуре и пины версий».

### Requirement: Мониторинг и правила kube-proxy отключены при Cilium kube-proxy replacement

**Reason**: требование переформулировано без Telegram (доставка уведомлений отключена, change `remove-alertmanager-telegram`); сценарий проверки алерта `KubeProxyDown` больше не упоминает Telegram.

**Migration**: заменено требованием «Правила и мониторинг kube-proxy отключены при Cilium kube-proxy replacement» (ADDED, ниже).

## ADDED Requirements

### Requirement: Доставка уведомлений отключена (receiver-заглушка `null`)

Alertmanager SHALL NOT иметь интеграций внешних уведомлений (Telegram, вебхуки
и т. п.): `receivers` SHALL содержать только заглушку `null` без интеграций,
маршрут по умолчанию и маршрут `Watchdog` SHALL вести в `null`, `inhibit_rules`
и интервалы группировки kube-prometheus-stack SHALL сохраняться; Secret канала
уведомлений в кластере и репозитории MUST отсутствовать.

#### Scenario: Доставка уведомлений отключена (receiver-заглушка `null`)

- **WHEN** выполняют `kubectl -n monitoring get secret alertmanager-monitoring-kube-prometheus-alertmanager-generated -o jsonpath='{.data.alertmanager\.yaml\.gz}' | base64 -d | gunzip | rg -n 'receiver:|receivers:|telegram|webhook|slack|email'` и `kubectl -n monitoring get alertmanager monitoring-kube-prometheus-alertmanager -o jsonpath='{.spec.secrets}'`
- **THEN** в сгенерированном конфиге маршрут по умолчанию и маршрут `Watchdog` ведут в receiver `null`, а `receivers:` содержит только `- name: 'null'` без интеграций (`telegram_configs`, `webhook_configs` и прочих нет); `spec.secrets` пуст или отсутствует; `kubectl -n monitoring get secret alertmanager-telegram` возвращает `NotFound`, а `rg -n 'telegram|tg-relay' k8s/monitoring` не находит совпадений

### Requirement: Правила и мониторинг kube-proxy отключены при Cilium kube-proxy replacement

В кластере без `kube-proxy` (Cilium с `kubeProxyReplacement=true`)
kube-prometheus-stack SHALL NOT создавать ServiceMonitor, дашборд и правила
алертов kube-proxy; Prometheus MUST NOT загружать правило `KubeProxyDown`, а
Alertmanager MUST NOT получать этот алерт.

#### Scenario: Правило KubeProxyDown не загружено в Prometheus

- **WHEN** выполняют `curl -s localhost:9090/api/v1/rules?type=alert | jq -r '.data.groups[].rules[].name' | rg -x 'KubeProxyDown|KubeProxyInstanceUnreachable'`
- **THEN** совпадений нет (пустой вывод, код `rg` `1`), остальные группы правил
  kube-prometheus-stack на месте (`node-exporter`, `kubernetes-system`,
  `alertmanager.rules` и др.)

#### Scenario: Ресурсы мониторинга kube-proxy удалены из кластера

- **WHEN** выполняют `kubectl -n monitoring get prometheusrule monitoring-kube-prometheus-kubernetes-system-kube-proxy` и `kubectl -n monitoring get servicemonitor monitoring-kube-prometheus-kube-proxy`
- **THEN** обе команды возвращают `NotFound`; `kubectl -n monitoring get cm monitoring-kube-prometheus-proxy` также `NotFound`

#### Scenario: Алерт KubeProxyDown не появляется в Alertmanager

- **WHEN** после обновления конфигурации проверяют `curl -s localhost:9093/api/v2/alerts | jq -r '.[].labels.alertname' | sort -u`
- **THEN** `KubeProxyDown` отсутствует в активных алертах Alertmanager

## MODIFIED Requirements

### Requirement: Алерты и их маршрутизация в Alertmanager

VMAlert SHALL загружать правила алертов из `PrometheusRule` (конвертируются
оператором в `VMRule`), оценивать их по данным VictoriaMetrics и отправлять
сработавшие алерты в Alertmanager; Alertmanager SHALL принимать алерты и
отдавать их в UI/API (`https://alertmanager.homelab.lan`), внешняя доставка
уведомлений MUST быть отключена (receiver-заглушка `null` без интеграций);
стандартные правила kube-prometheus-stack для нод и control-plane активны.

#### Scenario: Правила алертов загружены

- **WHEN** выполняют `kubectl -n monitoring port-forward svc/vmalert-ruler 8080:8080` и `curl -s localhost:8080/api/v1/rules | jq -r '.status'`, а также `curl -s localhost:8080/api/v1/rules | jq -r '.data.groups[].name' | sort -u`
- **THEN** ответ `success`, а в списке групп есть `kubernetes-system`, `node-exporter`/`node.rules` или иные группы kube-prometheus-stack

#### Scenario: Тестовый алерт доходит до Alertmanager

- **WHEN** применяют тестовое правило из README, гарантированно переводящее алерт в `firing`, и запрашивают `curl -s localhost:9093/api/v2/alerts`
- **THEN** в списке есть алерт с ожидаемым `alertname` и меткой `namespace`, после проверки тестовое правило удаляют

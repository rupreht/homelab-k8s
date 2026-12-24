## ADDED Requirements

### Requirement: Telegram-уведомление идентифицирует под

Сообщение `telegram.bounded.message` SHALL включать метку `pod` алерта рядом с
`namespace` в строках FIRING и RESOLVED в формате `[namespace/pod]` (если есть
namespace) или `[pod]` (если namespace нет), а для алертов без метки `pod`
SHALL сохранять формат `[namespace]` / без скобок, чтобы по уведомлению было
понятно, какой под затронут, без изменения длины сверх лимита Telegram.

#### Scenario: Алерт с namespace и pod содержит имя пода

- **WHEN** в поде Alertmanager выполняют
  `amtool template render --template.glob='/etc/alertmanager/config/*.tmpl' --template.text='{{ template "telegram.bounded.message" . }}' --template.data=/tmp/alert-pod.json`
  с данными алерта (`alertname=CPUThrottlingHigh`, `namespace=dev-raspisatr`,
  `pod=valkey-0`, `severity=info`, `summary=Processes experience elevated CPU throttling.`)
- **THEN** вывод содержит строку вида `• CPUThrottlingHigh [dev-raspisatr/valkey-0] (info): Processes experience elevated CPU throttling.`

#### Scenario: Алерт без pod не меняет формат

- **WHEN** тот же рендер выполняют с данными алерта без метки `pod`
  (`alertname=KubeCPUQuotaOvercommit`, `severity=warning`)
- **THEN** вывод содержит `• KubeCPUQuotaOvercommit (warning): ...` без
  скобок с пустым именем пода

#### Scenario: Конфигурация Alertmanager содержит шаблон с меткой pod

- **WHEN** выполняют
  `kubectl -n monitoring get secret alertmanager-monitoring-kube-prometheus-alertmanager -o jsonpath='{.data.telegram\.tmpl}' | base64 -d | rg -c 'Labels "pod"'`
- **THEN** вывод больше `0`, а обе реплики Alertmanager в статусе `Running`
  (`kubectl -n monitoring get pods -l app.kubernetes.io/name=alertmanager`)

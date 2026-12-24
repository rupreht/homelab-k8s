## ADDED Requirements

### Requirement: Telegram-уведомление идентифицирует под и контейнер

Сообщение `telegram.bounded.message` SHALL включать метки `pod` и `container`
алерта рядом с `namespace` в строках FIRING и RESOLVED в формате
`[namespace/pod/container]` (части опускаются, если метки нет), а для алертов
без меток `pod`/`container` SHALL сохранять формат `[namespace]` / без скобок,
чтобы по уведомлению было понятно, какой под и контейнер затронут, без
изменения длины сверх лимита Telegram.

#### Scenario: Алерт с namespace, pod и container содержит под и контейнер

- **WHEN** в поде Alertmanager выполняют
  `amtool template render --template.glob='/etc/alertmanager/config/*.tmpl' --template.text='{{ template "telegram.bounded.message" . }}' --template.data=/tmp/alert-pod.json`
  с данными алерта (`alertname=CPUThrottlingHigh`, `namespace=dev-raspisatr`,
  `pod=valkey-0`, `container=metrics`, `severity=info`, `summary=Processes experience elevated CPU throttling.`)
- **THEN** вывод содержит строку вида `• CPUThrottlingHigh [dev-raspisatr/valkey-0/metrics] (info): Processes experience elevated CPU throttling.`

#### Scenario: Алерт без pod и container не меняет формат

- **WHEN** тот же рендер выполняют с данными алерта без меток `pod` и
  `container` (`alertname=KubeCPUQuotaOvercommit`, `severity=warning`)
- **THEN** вывод содержит `• KubeCPUQuotaOvercommit (warning): ...` без
  скобок с пустым именем пода

#### Scenario: Конфигурация Alertmanager содержит шаблон с метками pod и container

- **WHEN** выполняют
  `kubectl -n monitoring get secret alertmanager-monitoring-kube-prometheus-alertmanager -o jsonpath='{.data.telegram\.tmpl}' | base64 -d | rg -c 'Labels "pod"'`
  и то же с `'Labels "container"'`
- **THEN** вывод больше `0`, а обе реплики Alertmanager в статусе `Running`
  (`kubectl -n monitoring get pods -l app.kubernetes.io/name=alertmanager`)

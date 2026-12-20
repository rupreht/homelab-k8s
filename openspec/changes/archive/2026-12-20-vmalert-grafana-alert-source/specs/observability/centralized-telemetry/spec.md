# Spec Delta

## ADDED Requirements

### Requirement: Ссылка Source алертов ведёт в Grafana

Поле `generatorURL` (ссылка «Source» в UI) каждого алерта, отправляемого VMAlert
в Alertmanager, SHALL быть абсолютным URL страницы Grafana Explore
(`https://grafana.homelab.lan/explore`) с датасорсом `prometheus` и выражением
алерта; внутренний адрес VMAlert (`:8080/vmalert/alert`) MUST NOT
использоваться.

#### Scenario: generatorURL алертов указывает на Grafana Explore

- **WHEN** выполняют
  `curl -sk https://alertmanager.homelab.lan/api/v2/alerts | jq -r '.[].generatorURL' | sort -u`
- **THEN** каждое значение начинается с `https://grafana.homelab.lan/explore?`
  и содержит `datasource` со значением `prometheus`, а совпадений с
  `vmalert-ruler` или `:8080/vmalert/alert` нет

#### Scenario: VMAlert настроен на внешний URL Grafana

- **WHEN** выполняют
  `kubectl -n monitoring get vmalert ruler -o jsonpath='{.spec.extraArgs}'` и
  `kubectl -n monitoring get pod -l app.kubernetes.io/name=vmalert -o jsonpath='{.items[*].spec.containers[0].args}'`
- **THEN** в `spec.extraArgs` заданы `external.url` = `https://grafana.homelab.lan`
  и `external.alert.source` (шаблон Grafana Explore), в аргументах подов есть
  `-external.url=https://grafana.homelab.lan` и `-external.alert.source=`, а оба
  пода vmalert — `Running 2/2`

#### Scenario: Grafana отвечает на путь Explore из LAN

- **WHEN** из LAN выполняют
  `curl -sk -o /dev/null -w '%{http_code}' --resolve grafana.homelab.lan:443:192.168.88.212 'https://grafana.homelab.lan/explore?orgId=1'`
- **THEN** код ответа `302` (редирект на `/login`) или `200`, но не `404` —
  маршрут Explore в Grafana существует, а сертификат подписан `homelab-ca`

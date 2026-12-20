## ADDED Requirements

### Requirement: Скрейп метрик control-plane компонентов без ошибок

`VMAgent` SHALL успешно собирать метрики `kube-scheduler`,
`kube-controller-manager` и `kube-etcd` со всех трёх control-plane нод по
`ServiceMonitor` kube-prometheus-stack (цели на `InternalIP` нод
`10.10.200.11–13`), а Alertmanager MUST NOT содержать активных алертов
`TargetDown`, `KubeSchedulerInstanceUnreachable`,
`KubeControllerManagerInstanceUnreachable`, `etcdMembersDown`,
`etcdInsufficientMembers` в namespace `kube-system` при штатной работе
кластера.

#### Scenario: Все цели control-plane имеют up=1

- **WHEN** выполняют `kubectl -n monitoring port-forward svc/vmselect-metrics 8481:8481` и `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up%7Bnamespace%3D%22kube-system%22%2Cjob%3D~%22kube-scheduler%7Ckube-controller-manager%7Ckube-etcd%22%7D' | jq -r '.data.result[] | "\(.metric.job) \(.metric.instance) \(.value[1])"' | sort`
- **THEN** вывод содержит 9 строк (по 3 инстанса `10.10.200.11–13` для каждого из `kube-scheduler`, `kube-controller-manager`, `kube-etcd`), и у всех значение `1`

#### Scenario: В Alertmanager нет активных алертов kube-system

- **WHEN** выполняют `curl -sk 'https://alertmanager.homelab.lan/api/v2/alerts?active=true&silenced=false&inhibited=false&muted=false&filter=namespace%3D%22kube-system%22' | jq 'length'`
- **THEN** вывод `0`, а `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=ALERTS%7Bnamespace%3D%22kube-system%22%2Calertstate%3D%22firing%22%7D' | jq -r '.data.result | length'` возвращает `0` не позднее чем через 5 минут после применения

#### Scenario: Порты метрик слушают интерфейсы нод, аутентификация сохранена

- **WHEN** на каждой ноде выполняют `sudo ss -ltn | rg ':(10257|10259|2381)\s'`, затем с рабочей машины из LAN `curl -sk -o /dev/null -w '%{http_code}' https://192.168.88.11:10257/metrics`, `curl -sk -o /dev/null -w '%{http_code}' https://192.168.88.11:10259/metrics` и `curl -s -o /dev/null -w '%{http_code}' http://192.168.88.11:2381/metrics`
- **THEN** `ss` показывает прослушивание на `0.0.0.0`/`*` для `10257`, `10259`, `2381` на всех трёх нодах, запросы без bearer-токена к `kube-controller-manager` и `kube-scheduler` возвращают `401` или `403` (аутентификация/авторизация не отключены), а `etcd` `/metrics` возвращает `200`

#### Scenario: Настройка сохраняется в kubeadm-config

- **WHEN** выполняют `kubectl -n kube-system get cm kubeadm-config -o jsonpath='{.data.ClusterConfiguration}' | rg -A2 'bind-address|listen-metrics-urls'`
- **THEN** в выводе присутствуют `bind-address: 0.0.0.0` в секциях `scheduler` и `controllerManager` и `listen-metrics-urls: http://0.0.0.0:2381` в `etcd.local`, чтобы `kubeadm upgrade` генерировал static-манифесты с теми же параметрами

# Tasks

## 1. Подготовка

- [x] 1.1 Зафиксировать активные алерты и причину: запросить
  `curl -sk 'https://alertmanager.homelab.lan/api/v2/alerts?active=true&silenced=false&inhibited=false&muted=false&filter=namespace%3D%22kube-system%22' | jq -r 'length, (.[].labels.alertname)'`
  и логи `kubectl -n monitoring logs deploy/vmagent-scraper --tail=500 | rg 'connection refused'`;
  ожидаемо: 11 алертов (`TargetDown`, `etcdInsufficientMembers`,
  `etcdMembersDown`, `KubeSchedulerInstanceUnreachable` ×3,
  `KubeControllerManagerInstanceUnreachable` ×3) и `connection refused` для
  `:10257`, `:10259`, `:2381` на `10.10.200.11–13` (трассировка: proposal Why,
  design «Фактическое состояние»).
  **Выполнено**: 11 активных алертов (3× `TargetDown`, `etcdMembersDown`,
  `etcdInsufficientMembers`, 3× `KubeSchedulerInstanceUnreachable`, 3×
  `KubeControllerManagerInstanceUnreachable`); в логах `vmagent-scraper` —
  `connection refused` для всех 9 целей `kube-scheduler`/`kube-controller-manager`/`kube-etcd`.
- [x] 1.2 Проверить bind-адреса на всех нодах:
  `for n in 11 12 13; do ssh 192.168.88.$n 'sudo ss -ltn | rg ":(10257|10259|2381)\s"'; done`;
  ожидаемо: только `127.0.0.1:10257`, `127.0.0.1:10259`, `127.0.0.1:2381`
  (трассировка: design D1/D2).
  **Выполнено**: на `nuc1`–`nuc3` до изменений — только
  `127.0.0.1:2381` (etcd), `127.0.0.1:10257` (controller-manager),
  `127.0.0.1:10259` (scheduler).
- [x] 1.3 Проверить валидность целевого `ClusterConfiguration` из
  `kube-system/kubeadm-config` с добавленными `extraArgs` командой
  `kubeadm config validate --config /tmp/cc-test.yaml` на ноде; ожидаемо:
  `ok`, код возврата `0` (трассировка: design D1/D3).
  **Выполнено**: `kubeadm config validate --config /tmp/cc-new.yaml` на `nuc1`
  → `ok`, exit `0`.

## 2. Основа

- [x] 2.1 Создать `k8s/monitoring/patch-kubeadm-config-metrics.py`: идемпотентно
  добавляет `scheduler.extraArgs[bind-address=0.0.0.0]`,
  `controllerManager.extraArgs[bind-address=0.0.0.0]`,
  `etcd.local.extraArgs[listen-metrics-urls=http://0.0.0.0:2381]` в
  `ClusterConfiguration`, печатает и сохраняет бэкап
  `/tmp/kubeadm-config-<timestamp>.yaml`; проверить синтаксис:
  `python3 -m py_compile k8s/monitoring/patch-kubeadm-config-metrics.py`;
  ожидаемо: код `0`, файл создан (трассировка: design D1, D3).
  **Выполнено**: `py_compile` — `OK`; первая идемпотентность выявлена и
  исправлена (backup создаётся только при изменениях; list_end для YAML-списка
  `extraArgs`); повторный запуск → «уже обновлён (без изменений)».
- [x] 2.2 Создать `k8s/monitoring/enable-control-plane-metrics.sh`: по одной
  ноде root'ом бэкапит и патчит static-манифесты
  `kube-scheduler`/`kube-controller-manager`/`etcd` (атомарно, вне каталога
  `manifests/`), ждёт etcd healthy + 3 `started` + прослушивание `0.0.0.0` /
  `*` портов `10257/10259/2381` и ответы локальных `/livez`, `/healthz`,
  `/metrics`, поддерживает `--rollback [BACKUP_DIR]`; проверить синтаксис:
  `bash -n k8s/monitoring/enable-control-plane-metrics.sh`; ожидаемо: код `0`
  (трассировка: design D2).
  **Выполнено**: `bash -n` — `OK`; по ходу применения (инцидент на `nuc2`)
  добавлены staged-порядок (сначала scheduler/controller-manager, ожидание их
  портов, затем etcd) и таймаут 360 с.
- [x] 2.3 Применить патч `kubeadm-config`:
  `python3 k8s/monitoring/patch-kubeadm-config-metrics.py` и проверить
  `kubectl -n kube-system get cm kubeadm-config -o jsonpath='{.data.ClusterConfiguration}' | rg -A2 'bind-address|listen-metrics-urls'`;
  ожидаемо: `bind-address: 0.0.0.0` в `scheduler` и `controllerManager`,
  `listen-metrics-urls: http://0.0.0.0:2381` в `etcd.local` (трассировка: US3,
  design D3).
  **Выполнено**: `ClusterConfiguration` обновлён (бэкап
  `/tmp/kubeadm-config-orig-manual.yaml` — исходная копия); вывод `rg` содержит
  `bind-address: 0.0.0.0` ×2 и `listen-metrics-urls: http://0.0.0.0:2381`.

## 3. Сценарии

- [x] 3.1 Скопировать скрипт на все ноды:
  `for n in 11 12 13; do scp k8s/monitoring/enable-control-plane-metrics.sh 192.168.88.$n:/tmp/; done`;
  применить на `nuc1`: `ssh 192.168.88.11 'sudo bash /tmp/enable-control-plane-metrics.sh'`;
  ожидаемо: «ГОТОВО», бэкап в `/var/backups/control-plane-metrics-*`, etcd
  healthy, 3 `started`, `nuc1` `Ready` (трассировка: US1, US2).
  **Выполнено**: `nuc1` — `ГОТОВО`, бэкап
  `/var/backups/control-plane-metrics-20261220-215558`, etcd healthy, 3
  `started`, все `Ready`; `curl` с LAN: `cm=403`, `sched=403`, `etcd=200`.
- [x] 3.2 Применить на `nuc2` (`ssh 192.168.88.12 ...`) после зелёного гейта
  на `nuc1` (все static-поды `Running`, `kubectl get nodes` — `Ready`, etcd 3
  `started`); ожидаемо: «ГОТОВО», гейт зелёный (трассировка: US1, US2).
  **Выполнено**: `nuc2` — манифесты пропатчены (`bind-address`/`listen-metrics`
  на `0.0.0.0`), но первый запуск скрипта упал по таймауту 120 с: рестарт etcd
  временно уронил локальный `kube-apiserver-nuc2` (`CrashLoopBackOff` 3
  попытки) → `nuc2` `NotReady` ~3 мин; кворум etcd 2/3 сохранялся, нода
  восстановилась автоматически (все поды `Running`/`Ready`, etcd healthy).
  После этого скрипт доработан (staged-порядок, таймаут 360 с).
- [x] 3.3 Применить на `nuc3` (`ssh 192.168.88.13 ...`) после зелёного гейта
  на `nuc1`/`nuc2`; ожидаемо: «ГОТОВО», гейт зелёный, кворум etcd сохранён
  (трассировка: US1, US2).
  **Выполнено**: `nuc3` — «ГОТОВО» (staged-версия скрипта, бэкап
  `/var/backups/control-plane-metrics-20261220-220514`), также наблюдался
  краткий `NotReady` (`kube-apiserver` 3 рестарта), восстановление
  автоматическое; кворум etcd 3 `started` сохранён.
- [x] 3.4 Проверить цели и алерты: `kubectl -n monitoring port-forward
  svc/vmselect-metrics 8481:8481` и
  `curl -s 'localhost:8481/select/0/prometheus/api/v1/query?query=up%7Bnamespace%3D%22kube-system%22%2Cjob%3D~%22kube-scheduler%7Ckube-controller-manager%7Ckube-etcd%22%7D' | jq -r '.data.result[] | "\(.metric.job) \(.metric.instance) \(.value[1])"' | sort`;
  затем `curl -sk 'https://alertmanager.homelab.lan/api/v2/alerts?active=true&silenced=false&inhibited=false&muted=false&filter=namespace%3D%22kube-system%22' | jq 'length'`;
  ожидаемо: 9 строк со значением `1`, алертов `kube-system` — `0`
  (трассировка: US1, спека «Все цели control-plane имеют up=1», «В
  Alertmanager нет активных алертов kube-system»).
  **Выполнено**: 9 строк `kube-controller-manager`/`kube-etcd`/`kube-scheduler`
  (`10.10.200.11–13`) со значением `1`; `ALERTS{alertstate="firing"}` в VM для
  `kube-system` — `0`; `/api/v2/alerts` Alertmanager по `kube-system` — `0`.
- [x] 3.5 Проверить прослушивание и аутентификацию: на каждой ноде
  `sudo ss -ltn | rg ':(10257|10259|2381)\s'`; с рабочей машины
  `curl -sk -o /dev/null -w '%{http_code}\n' https://10.10.200.11:10257/metrics`,
  то же для `:10259`, и `curl -s -o /dev/null -w '%{http_code}\n' http://10.10.200.11:2381/metrics`;
  ожидаемо: `0.0.0.0`/`*` для трёх портов на всех нодах, `401`/`403` для
  scheduler/controller-manager без токена, `200` для etcd `/metrics`
  (трассировка: US2, спека «Порты метрик слушают интерфейсы нод,
  аутентификация сохранена»).
  **Выполнено**: на `nuc1`–`nuc3` `ss` показывает `*:10257`, `*:10259`,
  `*:2381`; проверка из LAN (`192.168.88.11`, т.к. `10.10.200.0/24` не
  маршрутизируется с рабочей машины): `10257=403`, `10259=403`, `2381=200`
  (сценарий спеки уточнён на LAN-адрес).
- [x] 3.6 Проверить идемпотентность: повторно запустить
  `python3 k8s/monitoring/patch-kubeadm-config-metrics.py` и на каждой ноде
  `ssh 192.168.88.$n 'sudo bash /tmp/enable-control-plane-metrics.sh'`;
  ожидаемо: «уже обновлён (без изменений)» и «уже применено (изменений нет)»,
  static-поды не перезапускаются (трассировка: design D2/D3).
  **Выполнено**: `kubeadm-config: уже обновлён (без изменений)`; на всех трёх
  нодах `уже применено (изменений нет)`, static-поды не перезапускаются.

## 4. Доводка

- [x] 4.1 Обновить `k8s/monitoring/README.md`: таблица «Файлы» (два новых
  скрипта), раздел «Установка» (порядок: патч `kubeadm-config` → скрипт по
  одной ноде), «Проверка» с фактическим выводом (9 целей `up=1`, алерты
  `kube-system` = 0), «Диагностика» (заменить строку «connection refused —
  ошибки ожидаемы» на диагностику bind-адресов и отсылку к скрипту),
  «Удаление»/откат (`--rollback`, восстановление `kubeadm-config`);
  проверить `rg -n 'enable-control-plane-metrics|patch-kubeadm-config-metrics|bind-address' k8s/monitoring/README.md`;
  ожидаемо: все три шаблона найдены (трассировка: DoD).
  **Выполнено**: README обновлён (Файлы, шаг 13 «Установка», «Проверка»
  control-plane, «Диагностика» с транзиентным `NotReady`, «Удаление» →
  «Откат метрик control-plane на 127.0.0.1»); `rg` находит все три шаблона.
- [x] 4.2 Обновить `docs/plan.md` (запись в «Текущее состояние» / «Что
  развёрнуто» о скрейпе control-plane без ошибок, дата 20.12.2026) и
  `docs/versions.md` (запись журнала проверок: kubeadm v1.36.8, chart 96.8.1,
  VictoriaMetrics v1.158.0 — новых пинов нет); проверить
  `rg -n 'control-plane|10257|10259|2381' docs/plan.md docs/versions.md`;
  ожидаемо: совпадения есть (трассировка: DoD).
  **Выполнено**: `docs/plan.md` — блок «Метрики control-plane без ошибок
  скрейпа (20.12.2026)» и строка в «Что развёрнуто»; `docs/versions.md` —
  подраздел «2026-12-20 — Метрики control-plane...» с выводами проверки;
  `rg` находит совпадения.
- [x] 4.3 Проверить откат на одной ноде (например, `nuc3`):
  `ssh 192.168.88.13 'sudo bash /tmp/enable-control-plane-metrics.sh --rollback'`,
  убедиться `ss` показывает `127.0.0.1:10257/10259/2381` и etcd healthy,
  затем повторно применить на `nuc3`; ожидаемо: откат и повторное применение
  проходят без ошибок, кворум etcd сохранён (трассировка: design «Откат»).
  **Выполнено**: на `nuc3` `--rollback` восстановил три манифеста
  (`127.0.0.1:10257/10259/2381`, etcd healthy, `nuc3` `Ready`), затем
  повторное применение (бэкап `/var/backups/control-plane-metrics-20261220-221203`)
  вернуло `0.0.0.0`, после чего все 9 целей снова `up=1` и алертов
  `kube-system` — `0`.
- [x] 4.4 Проверить `openspec validate --all --strict`; ожидаемо: все change
  и спеки валидны, код `0` (трассировка: гейт реализации).
  **Выполнено**: `openspec validate --all --strict` — `11 passed, 0 failed`,
  exit `0`.
- [x] 4.5 Закрыть задачи, закоммитить изменения в ветке
  `fix/control-plane-metrics-scraping` и заархивировать change
  (`openspec archive control-plane-metrics-scraping --yes`); ожидаемо:
  `openspec/specs/observability/centralized-telemetry/spec.md` содержит новое
  требование, change в `openspec/changes/archive/`, рабочее дерево чистое
  (трассировка: DoD).
  **Выполнено**: задачи закрыты, change заархивирован в
  `openspec/changes/archive/2026-12-21-control-plane-metrics-scraping/`,
  требование перенесено в `openspec/specs/observability/centralized-telemetry/spec.md`,
  изменения закоммичены в ветке `fix/control-plane-metrics-scraping`.

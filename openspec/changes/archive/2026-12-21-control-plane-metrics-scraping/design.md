# Design

## Целевая среда

- 3× Intel NUC (`nuc1` `10.10.200.11`, `nuc2` `10.10.200.12`, `nuc3`
  `10.10.200.13`), Debian 13.8, все control-plane + worker, kubeadm/kubelet
  v1.36.8, etcd 3.6.8-0 (static pod), кворум etcd 2/3.
- LAN `192.168.88.0/24` (Wi-Fi) + приватная сеть `10.10.200.0/24` (`eno1`);
  `InternalIP` нод и endpoints ServiceMonitor'ов — `10.10.200.11–13`.
- Monitoring: namespace `monitoring`, kube-prometheus-stack chart 96.8.1
  (ServiceMonitor'ы `monitoring-kube-prometheus-{kube-scheduler,kube-controller-manager,kube-etcd}`,
  PrometheusRule'ы kube-prometheus-stack), VictoriaMetrics v1.158.0
  (`VMAgent scraper` ×2, `VMAlert ruler` ×2, `VMCluster metrics`).
- Host-firewall на нодах нет: `nftables`/`ufw` inactive, в `nft list ruleset`
  только цепочки Cilium/KUBE-FIREWALL с `policy accept`; NetworkPolicy/Cilium
  policies, блокирующих доступ подов к `InternalIP:10257/10259/2381`, нет
  (проверено 20.12.2026).

### Фактическое состояние до изменения (2026-12-20)

- На нодах: `kube-scheduler --bind-address=127.0.0.1` (слушает
  `127.0.0.1:10259`), `kube-controller-manager --bind-address=127.0.0.1`
  (`127.0.0.1:10257`), `etcd --listen-metrics-urls=http://127.0.0.1:2381`
  (`127.0.0.1:2381`).
- `vmagent-scraper` логирует `connection refused` для
  `https://10.10.200.11–13:10257/metrics`,
  `https://10.10.200.11–13:10259/metrics`,
  `http://10.10.200.11–13:2381/metrics`.
- Alertmanager: 11 активных алертов в `kube-system` (3× `TargetDown`,
  `etcdMembersDown`, `etcdInsufficientMembers`, 3×
  `KubeSchedulerInstanceUnreachable`, 3×
  `KubeControllerManagerInstanceUnreachable`).
- `kube-system/kubeadm-config` (`ClusterConfiguration`,
  `apiVersion: kubeadm.k8s.io/v1beta4`): `scheduler: {}`,
  `controllerManager: {}`, `etcd.local` без `extraArgs`.

## Решение

### D1. Привязать метрики control-plane к `0.0.0.0` через `kubeadm-config`

В `ClusterConfiguration` (`kube-system/kubeadm-config`) добавить:

- `scheduler.extraArgs`: `name: bind-address`, `value: 0.0.0.0`;
- `controllerManager.extraArgs`: `name: bind-address`, `value: 0.0.0.0`;
- `etcd.local.extraArgs`: `name: listen-metrics-urls`,
  `value: http://0.0.0.0:2381`.

Почему так:

- kubeadm v1.36.8 (`cmd/kubeadm/app/util/arguments.go`,
  `ArgumentsToCommand`) при генерации static-манифестов **заменяет** базовый
  аргумент с тем же именем значением из `extraArgs`, поэтому дублирования
  `--listen-metrics-urls`/`--bind-address` не будет.
- kubeadm сам учитывает `bind-address` при выборе адреса probe'ов
  (`GetSchedulerProbeAddress`/`GetControllerManagerProbeAddress`:
  `0.0.0.0` → `host: ""`, т.е. PodIP в hostNetwork = `InternalIP` ноды) и
  первый URL `listen-metrics-urls` для etcd-probe (`GetEtcdProbeEndpoint`).
  После `kubeadm upgrade` манифесты перегенерируются уже с `0.0.0.0` и
  рабочими пробами.
- Правка только static-манифестов на нодах без `kubeadm-config` была бы
  потеряна при следующем `kubeadm upgrade`, поэтому меняются оба места:
  `ClusterConfiguration` (источник истины для kubeadm) + живые манифесты
  скриптом.
- Альтернатива «bind на `10.10.200.x`» отклонена: `ClusterConfiguration` один
  на все ноды, а per-node IP потребовал бы kubeadm patches/ручную правку проб
  и усложнил бы upgrade. `0.0.0.0` — штатный вариант из документации
  kube-prometheus-stack/kubeadm.
- Альтернатива «прокси/сайдкар на каждой ноде» отклонена: лишние поды и
  конфигурация, дублирование логики ServiceMonitor'ов.

### D2. Патч живых static-манифестов пер-нодовым идемпотентным скриптом

`k8s/monitoring/enable-control-plane-metrics.sh` (запуск на ноде root'ом):

- проверяет, что hostname ∈ `nuc1`/`nuc2`/`nuc3`;
- проверяет здоровье etcd до изменений (`crictl exec ... etcdctl endpoint
  health --endpoints=https://127.0.0.1:2379`);
- делает бэкап `/etc/kubernetes/manifests/{kube-scheduler,kube-controller-manager,etcd}.yaml`
  в `/var/backups/control-plane-metrics-<timestamp>/` (mode 0700);
- заменяет в манифестах:
  - `kube-scheduler.yaml`: `--bind-address=127.0.0.1` → `--bind-address=0.0.0.0`;
  - `kube-controller-manager.yaml`: `--bind-address=127.0.0.1` → `--bind-address=0.0.0.0`;
  - `etcd.yaml`: `--listen-metrics-urls=http://127.0.0.1:2381` →
    `--listen-metrics-urls=http://0.0.0.0:2381`;
- запись атомарная через временный файл в `/etc/kubernetes/` (вне каталога
  `manifests/`: kubelet читает все файлы каталога манифестов — инцидент на
  `nuc2` 20.12.2026), `chmod 0600`, `os.replace`;
- если файл уже содержит целевое значение — не перезаписывает его
  (идемпотентность, повторный запуск не перезапускает static-поды);
- ждёт: etcd локально healthy и в `member list` 3 `started`; `ss -ltn` на
  `0.0.0.0`/`*` для `10257`, `10259`, `2381`; локальные `/livez` (scheduler
  `https://127.0.0.1:10259/livez`), `/healthz` (controller-manager
  `https://127.0.0.1:10257/healthz`), `/metrics` etcd
  (`http://127.0.0.1:2381/metrics`) отвечают; таймаут ожидания 360 с
  (staged-порядок: сначала scheduler/controller-manager, ожидание их портов,
  затем etcd — см. «Риски»);
- поддерживает откат: `--rollback [BACKUP_DIR]` (по умолчанию последний
  `/var/backups/control-plane-metrics-*`) — восстанавливает три манифеста
  атомарно и ждёт возврата портов на `127.0.0.1` и здоровья etcd.

Правка проб в живых манифестах не требуется: при `0.0.0.0` probes на
`127.0.0.1` продолжают работать (loopback входит в `0.0.0.0`); после
`kubeadm upgrade` kubeadm выставит `host: ""` для scheduler/controller-manager
и `0.0.0.0` для etcd — оба варианта валидны для kubelet.

### D3. Патч `kubeadm-config`

`k8s/monitoring/patch-kubeadm-config-metrics.py` (с рабочей машины, где
настроен `kubectl`):

- читает `kube-system/kubeadm-config` (`ClusterConfiguration`), печатает и
  сохраняет бэкап в `/tmp/kubeadm-config-<timestamp>.yaml`;
- добавляет/обновляет `scheduler.extraArgs[bind-address=0.0.0.0]`,
  `controllerManager.extraArgs[bind-address=0.0.0.0]`,
  `etcd.local.extraArgs[listen-metrics-urls=http://0.0.0.0:2381]`
  (поддерживает как `scheduler: {}`, так и уже развёрнутые секции);
- идемпотентен: повторный запуск ничего не меняет и не патчит CM;
- синтаксис итогового YAML проверяется `kubeadm config validate --config`
  на ноде (выполнено на этапе design: `ok`).

### D4. Доступ и аутентификация

- `kube-controller-manager` и `kube-scheduler` используют delegated
  authentication/authorization (`--authentication-kubeconfig`,
  `--authorization-kubeconfig`), поэтому `/metrics` требует bearer-токен с
  RBAC `nonResourceURLs: [/metrics]` (ClusterRole
  `victoriametrics-scrape`, уже есть в `k8s/monitoring/victoriametrics.yaml`);
  анонимный запрос получает `401`/`403`.
- `etcd` `/metrics` на `:2381` — HTTP без аутентификации (штатный
  kubeadm-эндпоинт метрик, не клиентский `:2379`). Он будет доступен с LAN
  `192.168.88.0/24`, как и уже слушающие на всех интерфейсах
  `kube-apiserver:6443` и `kubelet:10250`. Риск принят для домашней
  лаборатории (LAN доверенный, WAN-публикации нет); ограничение доступа
  firewall'ом — вне области change, требует отдельного согласования с
  оператором.
- ServiceMonitor'ы и RBAC не меняются: scheduler/controller-manager
  скрейпятся по HTTPS с токеном `victoriametrics-scrape-token` и
  `insecureSkipVerify: true`, etcd — по HTTP.

## Пины и поставка (закрытый контур)

- Новых версий, образов, Helm-чартов и внешних загрузок нет: используются
  существующие kubeadm/kubelet v1.36.8, etcd 3.6.8-0, chart 96.8.1,
  VictoriaMetrics v1.158.0; скрипты — `bash` и `python3` из состава ОС нод /
  рабочей машины. Закрытый контур не затрагивается.

## Сетевые требования

- Входящие TCP на нодах `10.10.200.11–13` (и LAN-адреса `192.168.88.11–13`):
  `10257` (kube-controller-manager), `10259` (kube-scheduler), `2381` (etcd
  metrics).
- Доступ от подов `vmagent` (`10.42.0.0/16`) к `InternalIP` нод уже работает
  (`IPv4Forwarding=yes` на `eno1`, проверено `nc` до `:10250`/`:6443` из пода
  `vmagent-scraper`).
- DNS, LB-IP, VIP, BGP, MikroTik не меняются.

## Порядок применения

1. С рабочей машины: `python3 k8s/monitoring/patch-kubeadm-config-metrics.py`
   (патч `kubeadm-config`); проверить вывод `kubectl -n kube-system get cm
   kubeadm-config -o jsonpath='{.data.ClusterConfiguration}'`.
2. Скопировать `k8s/monitoring/enable-control-plane-metrics.sh` на все ноды
   (`/tmp/`): `for n in 11 12 13; do scp ... 192.168.88.$n:/tmp/; done`.
3. Строго по одной ноде (`nuc1` → `nuc2` → `nuc3`), на каждой:
   `ssh 192.168.88.$n 'sudo bash /tmp/enable-control-plane-metrics.sh'`;
   после каждой ноды гейт с рабочей машины:
   - `kubectl -n kube-system get pods -o wide | rg 'etcd|kube-scheduler|kube-controller-manager'`
     — все static-поды `Running`, `nucN` — `Ready`;
   - etcd: `kubectl -n kube-system exec etcd-nuc1 -- etcdctl ... member list`
     — 3 `started` (или `kubectl -n kube-system get pods` + health из
     скрипта);
   - `curl` к `/metrics` ноды отвечает (см. «Проверка»).
   Только после зелёного гейта переходить к следующей ноде (кворум etcd 2/3).
4. Проверить `up=1` для 9 целей и отсутствие алертов `kube-system` в
   Alertmanager (не позднее 5 минут).
5. Повторно запустить скрипт на всех нодах (идемпотентность: «уже применено»,
   без перезапуска подов) и `patch-kubeadm-config-metrics.py` («уже обновлён»).

## Откат

- На каждой ноде (по одной, `nuc3` → `nuc2` → `nuc1` при необходимости):
  `sudo bash /tmp/enable-control-plane-metrics.sh --rollback` — восстановит
  манифесты из последнего бэкапа `/var/backups/control-plane-metrics-*`,
  static-поды перезапустятся и вернут прослушивание `127.0.0.1`; скрипт
  дождётся здоровья etcd и портов на `127.0.0.1`. После отката 11 алертов
  `kube-system` вернутся (это ожидаемое прежнее состояние).
- `kubeadm-config`: восстановить `ClusterConfiguration` из бэкапа
  `/tmp/kubeadm-config-<timestamp>.yaml` (напечатан скриптом) командой
  `kubectl -n kube-system patch cm kubeadm-config --type merge -p "$(jq -n --rawfile c /tmp/kubeadm-config-<timestamp>.yaml '{data:{ClusterConfiguration:$c}}')"`.
- После отката остаются только каталоги бэкапов в `/var/backups/` на нодах и
  `/tmp/kubeadm-config-*.yaml` на рабочей машине (можно удалить). PV, Secret,
  ServiceMonitor'ы, RBAC, правила алертов не затрагиваются.

## Риски

- **Кворум etcd 2/3 и транзиентный рестарт локального kube-apiserver.**
  Изменение манифеста etcd перезапускает etcd на ноде; локальный
  `kube-apiserver` ходит в etcd на `127.0.0.1:2379` и на несколько секунд
  теряет соединение — его liveness/readiness-пробы могут вернуть `500`,
  kubelet перезапускает apiserver (`CrashLoopBackOff`, 2–3 попытки), из-за
  чего kubelet на ноде временно не может обновить lease/статусы и нода
  становится `NotReady` на ~2–3 минуты, после чего восстанавливается
  автоматически (наблюдалось на `nuc2` и `nuc3` 20.12.2026; кворум etcd не
  терялся). Применение строго по одной ноде с проверкой `endpoint health`/
  `member list` (3 `started`) и `Node Ready` перед следующей; одновременно две
  ноды не трогаются; в скрипте staged-порядок (scheduler/controller-manager →
  etcd) и таймаут 360 с. Если нода не вернулась в строй — остановиться и
  разобрать до продолжения.
- **TopoLVM без репликации.** Тома и поды TopoLVM не перезапускаются;
  перезапуск control-plane static-подов не затрагивает существующие PVC/поды.
  При падении ноды во время работ её локальные тома недоступны — не
  затрагивается изменением, но учитывается при выборе окна.
- **Ёмкость `nuc3`.** Новых подов/нагрузки нет, память/CPU не растут.
- **Сетевая экспозиция.** Порты `10257/10259/2381` станут доступны с LAN
  `192.168.88.0/24`. Scheduler/controller-manager защищены delegated
  authn/authz; etcd metrics HTTP без аутентификации — принятый риск LAN.
  Host-firewall не настраивается (вне области, требует согласования).
- **`kubeadm upgrade`.** Правки в `kubeadm-config` сохраняют параметры при
  апгрейде; если kubeadm изменит генерацию проб — проверить `Ready` static-
  подов после апгрейда (штатная проверка runbook апгрейда).
- **Дрейф манифестов.** Если манифест на ноде отредактирован вручную не по
  шаблону скрипта, скрипт завершится ошибкой (не найдёт ожидаемую строку) —
  безопасно, без частичной записи.

## Проверка принципов проекта

| Гейт | Статус | Комментарий |
| --- | --- | --- |
| Spec-First | OK | change с proposal/spec/design/tasks до реализации |
| Воспроизводимость и пины | OK | новых версий/образов/чартов нет; используются пины v1.36.8, chart 96.8.1, VM v1.158.0 |
| Идемпотентность и обратимость | OK | скрипты идемпотентны, `--rollback` и бэкап `kubeadm-config` |
| Проверяемость | OK | каждый сценарий спеки — команда + ожидаемый вывод; фактические выводы в README |
| Документация на русском без секретов | OK | README, plan/versions обновляются; секретов нет |
| IP-план | OK | используются существующие адреса `10.10.200.11–13`, новых подсетей нет |
| Топология (кворум etcd 2/3) | OK | по одной ноде с гейтом; одновременно две ноды не трогаются |
| Хранилище (TopoLVM) | OK | PVC/поды не перезапускаются, риск зафиксирован |
| Закрытый контур | OK | внешних загрузок нет |
| Процесс в git | OK | change в `openspec/`, коммит в ветке `fix/control-plane-metrics-scraping` |

Нарушений принципов нет; «Учёт сложности» не требуется.

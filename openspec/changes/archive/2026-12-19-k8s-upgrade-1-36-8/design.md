# Design

## Context

Мотивация — `proposal.md` (Why), контракт поведения —
`specs/cluster/k8s-version/spec.md`. Текущее состояние (проверено 19.12.2026):

- Живой кластер: 3 ноды `nuc1`/`nuc2`/`nuc3` (192.168.88.11–.13), все
  `Ready control-plane`, Kubernetes **v1.36.7**, containerd 2.4.2; etcd — 3
  участника, все `started`; кворум 2/3.
- Пакеты на нодах: `kubeadm`, `kubelet`, `kubectl` — `1.36.7-1.1`,
  `cri-tools` — `1.36.0-1.1`; все шесть пакетов (`containerd.io`, `cri-tools`,
  `kubeadm`, `kubectl`, `kubelet`, `kubernetes-cni`) в `apt-mark hold`.
- **Apt-репозиторий `pkgs.k8s.io` на нодах не настроен**:
  `/etc/apt/sources.list.d/kubernetes.list` отсутствует, keyring
  `/etc/apt/keyrings/kubernetes-apt-keyring.gpg` отсутствует,
  `apt-cache madison kubeadm` пуст. При этом `https://pkgs.k8s.io` с нод
  доступен (`302` на `Release`).
- `kubeadm-config` (ClusterConfiguration) — `kubernetesVersion: v1.36.7`,
  `controlPlaneEndpoint: 192.168.88.2:6443`, `proxy.disabled: true`,
  `apiServer.extraArgs` (аудит: `audit-log-path`,
  `audit-policy-file`, `authentication-config`), `extraVolumes` (OIDC,
  audit-policy, audit-logs), `certSANs: [kube.homelab.rupreht.ru]`.
- kube-vip v1.3.2: static-поды `kube-vip-nuc1/2/3` — `Running`,
  `vip_interface` на всех нодах совпадает с интерфейсом default route
  (`nuc1`/`nuc2` — `wlp0s20f3`, `nuc3` — `wlo1`); **лидер lease
  `plndr-cp-lock` на 19.12.2026 — `nuc2`**; `curl -k
  https://192.168.88.2:6443/livez` → `ok`.
- Репозиторий уже закрепляет **1.36.8**: `docs/versions.md`,
  `docs/bootstrap-nodes.md`, `images/onprem/build.sh` (`K8S_VERSION=v1.36.8`,
  `K8S_DEBS`), `images/common/images.list` (образы
  `registry.k8s.io/kube-apiserver|kube-controller-manager|kube-scheduler|kube-proxy:v1.36.8`,
  `etcd:3.6.8-0`, `coredns:v1.14.2`, `pause:3.10.2`). Офлайн-кэш на машине
  оператора (`images/onprem/assets/offline/`, в git не входит) содержит
  `kubeadm_1.36.8-1.1`, `kubelet_1.36.8-1.1`, `kubectl_1.36.8-1.1` и tar-образы
  1.36.8.
- `docs/upgrade-k8s-patch.md` содержит противоречие: шапка «Порядок нод:
  `nuc2` → `nuc3` → `nuc1`» (обоснование «`nuc1` — лидер kube-vip»), а раздел
  «Процедура» начинается с `nuc1` (`kubeadm upgrade apply`). Фактический лидер
  — `nuc2`, поэтому обоснование в шапке устарело.
- `/var/backups` на нодах не содержит snapshot etcd; в кластере нет
  kube-proxy (Cilium `kubeProxyReplacement=true`), `coredns` 2/2.

## Goals / Non-Goals

**Goals:**
- Перевести все три ноды на Kubernetes v1.36.8 (`1.36.8-1.1`) по одной
  control-plane, сохранив кворум etcd, VIP, OIDC/аудит/certSAN, Cilium BGP/LB
  и PVC TopoLVM.
- Привести runbook `docs/upgrade-k8s-patch.md` в соответствие с фактическим
  состоянием (порядок нод, настройка apt-репозитория/офлайн-пакетов, проверки).
- Закрыть расхождение «пины 1.36.8 — кластер 1.36.7» в `docs/plan.md` и
  `docs/versions.md`.

**Non-Goals:**
- Minor-апгрейд 1.36 → 1.37 (заблокирован до GA Cilium 1.21 и поддержки
  TopoLVM — см. `docs/versions.md`, раздел 3).
- Обновление containerd.io (2.4.2), cri-tools (1.36.0), Cilium 1.20.5,
  TopoLVM 0.43.0, kube-vip v1.3.2, Helm-релизов и образов приложений.
- Пересборка ISO/Packer-образа и офлайн-кэша (`images/*/build.sh` уже
  закрепляют 1.36.8; пересборка — отдельная задача перед добавлением ноды).
- Изменение сетевой политики, DNS, LB-IP, портов и состава namespace.

## Decisions

### 1. Целевая версия и пины

Цель — **Kubernetes v1.36.8**, пакеты `kubeadm`/`kubelet`/`kubectl`
`1.36.8-1.1`; `cri-tools` остаётся `1.36.0-1.1`, `containerd.io` — `2.4.2`.
Источник пина: `docs/versions.md` (ветка 1.36, патч 1.36.8 от 09.12.2026,
`pkgs.k8s.io/core:/stable:/v1.36/deb`), `images/onprem/build.sh`
(`K8S_VERSION="${K8S_VERSION:-v1.36.8}"`, `K8S_DEBS`),
`images/common/images.list`. Новых версий не выбираем — только приводим
кластер к уже закреплённому пину. Альтернатива «сразу 1.37» отклонена:
матрица совместимости Cilium 1.20.5 / TopoLVM 0.43.0 — верхняя граница 1.36.

### 2. Порядок нод: `nuc1` (apply) → `nuc3` → `nuc2` (лидер VIP — последним)

`kubeadm upgrade apply v1.36.8` выполняется **один раз** — на `nuc1`; на
`nuc3` и `nuc2` — `kubeadm upgrade node`. Текущий лидер kube-vip — `nuc2`,
поэтому он обновляется последним: при его рестарте VIP-лидерство перейдёт на
уже обновлённые `nuc1`/`nuc3`. За шаг трогаем ровно одну ноду: дождались
`Ready` и `livez` — переходим к следующей. Альтернатива из шапки runbook
(`nuc2` первым) отклонена: она противоречит разделу «Процедура» и ставит
рестарт текущего лидера VIP первым шагом. Runbook исправляется в задачах
change (единый порядок в шапке и процедуре, обоснование «лидер — последним»).

### 3. Поставка пакетов и образов (закрытый контур)

- **Пакеты**: основной путь — восстановить на каждой ноде apt-репозиторий
  `pkgs.k8s.io` ветки `v1.36` по `docs/bootstrap-nodes.md` (раздел 4:
  `Release.key` → `/etc/apt/keyrings/kubernetes-apt-keyring.gpg`,
  `kubernetes.list`, `apt-get update`), затем ставить точные версии
  `=1.36.8-1.1`. Запасной путь для закрытого контура (и если сеть до
  `pkgs.k8s.io` пропадёт) — скопировать `.deb` из
  `images/onprem/assets/offline/debs/` (`kubeadm_1.36.8-1.1_amd64.deb`,
  `kubelet_1.36.8-1.1_amd64.deb`, `kubectl_1.36.8-1.1_amd64.deb` и зависимости)
  в `/var/tmp/k8s-1.36.8/` на ноду и установить
  `sudo apt-get install -y /var/tmp/k8s-1.36.8/{kubeadm,kubelet,kubectl}_1.36.8-1.1_amd64.deb`.
  Порядок `apt-mark unhold` → `apt-get install` → `apt-mark hold` сохраняется
  (иначе apt откажется менять held-пакет).
- **Образы control-plane**: `registry.k8s.io/kube-apiserver`,
  `kube-controller-manager`, `kube-scheduler`, `kube-proxy` `v1.36.8`,
  `etcd:3.6.8-0`, `coredns:v1.14.2`, `pause:3.10.2`. Путь поставки без
  интернета — tar-файлы `images/onprem/assets/offline/images/` (имена
  `registry.k8s.io_*_v1.36.8.tar` и т. д.), импорт на каждой ноде:
  `sudo ctr -n k8s.io images import <tar>`; альтернатива — прямая загрузка
  kubeadm из `registry.k8s.io` (с нод доступен, `401` на `/v2/` — норма).
  Перед `kubeadm upgrade apply` проверяем `sudo crictl images` на наличие
  образов 1.36.8/etcd 3.6.8/coredns 1.14.2/pause 3.10.2, чтобы апгрейд не
  зависел от внешней сети.

### 4. Сохранность OIDC, аудита и certSAN

Параметры API-сервера живут в `kubeadm-config` (ClusterConfiguration) и
переживают `kubeadm upgrade apply`; перед апгрейдом сохраняем дамп
`kubeadm-config` в `/var/backups/kubeadm-config-v1.36.7.yaml`, после каждого
`kubeadm upgrade apply/node` проверяем: static-под `kube-apiserver` на ноде
содержит `--authentication-config`, `--audit-log-path`, `--audit-policy-file`
и volume mounts `oidc`/`audit`; `ClusterConfiguration` показывает
`kubernetesVersion: v1.36.8` и прежние `extraArgs`/`extraVolumes`/`certSANs`;
`openssl s_client` к `192.168.88.2:6443` с SNI `kube.homelab.rupreht.ru` видит
SAN `DNS:kube.homelab.rupreht.ru`; discovery Keycloak отдаёт `200`; в
`/var/log/kubernetes/audit/audit.log` появляются записи. Если параметры
потеряны — остановить апгрейд на этой ноде и восстановить `kubeadm-config` из
дампа/применить `kubectl apply` до продолжения.

### 5. Сеть, VIP и хранилище

Сетевые контракты не меняются: VIP API `192.168.88.2:6443`, LB-пул
`192.168.88.200–240`, DNS-имена и порты сервисов прежние; `vip_interface` на
всех нодах уже корректен (шаг 0 runbook — контрольная проверка, не правка).
`kubectl drain --ignore-daemonsets --delete-emptydir-data` выполняется по
одной ноде; static-поды и DaemonSet'ы остаются, поды с PVC TopoLVM
эвакуируются в `Pending` и возвращаются на «свою» ноду после `uncordon`
(тома локальные, репликации нет — ожидаемо). PVC не удаляем.

### 6. Порядок применения и откат

Порядок (детали и команды — в `tasks.md` и runbook):

1. Подготовка: проверить `Ready`/etcd/`livez`/kube-vip, порядок нод; снять
   snapshot etcd (`etcdctl snapshot save /var/backups/etcd-<дата>.db`) и дамп
   `kubeadm-config`; восстановить apt-репозиторий `v1.36` на всех нодах;
   проверить/импортировать офлайн-образы 1.36.8.
2. `nuc1`: `kubeadm upgrade apply v1.36.8` → drain → `kubelet`/`kubectl`
   `1.36.8-1.1` → `daemon-reload` + restart kubelet → `uncordon` → проверки
   версии, `Ready`, `livez`, OIDC/аудит.
3. `nuc3`: `kubeadm upgrade node` → drain → пакеты → `uncordon` → проверки.
4. `nuc2` (лидер VIP): то же, что `nuc3`; после `uncordon` — проверить
   переизбрание лидера kube-vip и `livez` через VIP.
5. Финальные проверки (спек-сценарии), фиксация в `docs/plan.md` и
   `docs/versions.md`, закрытие change.

Откат: штатного downgrade у `kubeadm` нет; страховка — snapshot etcd и возврат
прежних пакетов `1.36.7-1.1` (unhold → install → hold → restart kubelet).
При реальной аварии — восстановление etcd из snapshot на одной ноде при
остановленных остальных (процедура фиксируется в runbook) и разбор по логам
`kubectl -n kube-system logs`. Cilium/TopoLVM/Helm-релизы не меняются,
поэтому откатывать их не нужно. Остаётся после отката: snapshot etcd в
`/var/backups`, дамп `kubeadm-config`, установленные образы 1.36.8 в containerd
(безвредно), обновлённый `kubernetes.list`/keyring на нодах (нужен для будущих
апгрейдов).

### 7. Проверка принципов проекта

| Гейт `.clinerules/SDD.md` | Статус | Чем подтверждено |
| --- | --- | --- |
| Spec-First | соблюдён | change `k8s-upgrade-1-36-8`, спека `cluster/k8s-version` |
| Воспроизводимость и пины | соблюдён | версия `1.36.8-1.1` из `docs/versions.md` и `images/onprem/build.sh`, без `latest`; источник — `pkgs.k8s.io/core:/stable:/v1.36/deb` |
| Идемпотентность и обратимость | соблюдён | повторный `kubeadm upgrade node`/`plan` безопасен; установка пакетов из точных версий; откат — snapshot etcd + возврат `1.36.7-1.1` |
| Проверяемость (Evidence over claims) | соблюдён | каждый сценарий спеки — команда с ожидаемым выводом; фактические выводы фиксируются в `docs/versions.md` |
| Документация на русском, без секретов | соблюдён | артефакты и runbook на русском; секретов и токенов в change нет |
| IP-план | соблюдён | адреса не меняются: VIP `.2`, ноды `.11–.13`, LB `.200–.240` |
| Топология (кворум etcd) | соблюдён | одна нода за шаг, ожидание `Ready`/`livez` перед следующей |
| Хранилище (TopoLVM) | учтено | риск `Pending` подов с PVC при drain зафиксирован, PVC не удаляются |
| Закрытый контур | соблюдён | офлайн-`.deb` и tar-образы 1.36.8 в `images/onprem/assets/offline/`; основная поставка — восстановленный repo `v1.36` |
| Процесс в git | соблюдён | change в `openspec/changes/`, ветка `docs/k8s-upgrade-1.36.8` |

Нарушений нет, «Учёт сложности» не требуется.

## Risks / Trade-offs

- **Потеря кворума etcd** при обновлении двух нод одновременно → строго по
  одной ноде, перед следующей — `kubectl get nodes` (`Ready`) и проверка
  `etcdctl member list` / `livez`; `kubeadm upgrade apply` только один раз.
- **VIP-лидер `nuc2`** рестартует API-сервер → `nuc2` обновляется последним,
  между шагами проверяется `lease plndr-cp-lock` и `curl -k
  https://192.168.88.2:6443/livez`; при зависании VIP — не продолжать,
  разобрать `kube-vip` static-под.
- **TopoLVM без репликации**: поды с PVC (VictoriaMetrics `vmstorage`,
  Alertmanager, Loki, Tempo, `keycloak-db`) на время drain переходят в
  `Pending` и возвращаются только на свою ноду → ожидаемо, PVC не удалять,
  дождаться `Bound`/`Running` после `uncordon`; емкость `nuc3` (4 CPU /
  ~3.9 GiB) — не планировать туда дополнительную нагрузку во время drain
  других нод.
- **Потеря OIDC/аудита/certSAN** при расхождении `kubeadm-config` →
  предварительный дамп `kubeadm-config`, проверка static-пода и
  `ClusterConfiguration` после каждого шага, discovery Keycloak `200`.
- **Отсутствие apt-репозитория `pkgs.k8s.io`** на нодах → шаг восстановления
  keyring/`kubernetes.list` до `apt-get install` (или установка из офлайн-`.deb`
  как fallback); проверка `apt-cache madison kubeadm` показывает `1.36.8-1.1`.
- **Недоступность `registry.k8s.io`** в момент `kubeadm upgrade apply` →
  предварительный импорт офлайн-образов 1.36.8 в containerd на всех нодах,
  проверка `crictl images` до начала апгрейда.
- **Потеря истории метрик/логов при перезапуске подов** → не удалять PVC и не
  менять `retention`; поды с TopoLVM перезапускаются на той же ноде.
- **Даунгрейд невозможен** штатными средствами → snapshot etcd до начала,
  отдельное окно без других изменений, откат только возвратом пакетов
  `1.36.7-1.1` + восстановление etcd из snapshot при аварии.

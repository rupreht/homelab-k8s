# Design

## Context

См. proposal.md — Why. Фактическое состояние (проверено 20.12.2026):

- `k8s/kube-vip/kube-vip.yaml` — манифест static-пода `kube-vip` (kube-vip
  v1.3.2, `ghcr.io/kube-vip/kube-vip:v1.3.2`), сгенерирован официальным
  генератором; у контейнера `resources: {}`, `priorityClassName` отсутствует.
- В кластере: `kubectl -n kube-system get pods -o custom-columns=...` для
  `kube-vip-*` → `REQ <none>`, `LIM <none>`, `QOS BestEffort`,
  `priorityClassName <none>`, `spec.priority 0`; лидер — `nuc1`
  (`lease plndr-cp-lock`).
- Для сравнения kubeadm static-поды: `etcd-*` — `cpu: 100m memory: 100Mi`,
  `kube-apiserver-*` — `cpu: 250m`, `kube-controller-manager-*` — `cpu: 200m`,
  `kube-scheduler-*` — `cpu: 100m`; у всех `priorityClassName:
  system-node-critical` (`spec.priority 2000001000`).
- Фактическое потребление kube-vip (`kubectl -n kube-system top pod`):
  `kube-vip-nuc1` 5m/21Mi (лидер), `nuc2` 1m/17Mi, `nuc3` 2m/40Mi.
- Доставка манифеста: `images/onprem/build.sh` копирует
  `k8s/kube-vip/kube-vip.yaml` в offline-extras (`kube-vip/kube-vip.yaml`),
  `late-command.sh` кладёт его в `/opt/offline/kube-vip/kube-vip.yaml` (0444),
  `nuc-kube-vip` (systemd-юнит + ручной запуск) подставляет `vip_interface` из
  default route и пишет `/etc/kubernetes/manifests/kube-vip.yaml`. На нодах
  сейчас `vip_interface`: `nuc1`/`nuc2` — `wlp0s20f3`, `nuc3` — `wlo1`
  (default route на всех трёх — Wi-Fi).
- `k8s/kube-vip/rbac.yaml` — только для DaemonSet-режима, static pod работает
  под `admin.conf`; не затрагивается.

## Goals / Non-Goals

**Goals:**

- kube-vip static pod не `BestEffort`, а `Burstable` с явными requests/limits;
- приоритет `system-node-critical` (`2000001000`) — как у остальных
  control-plane static-подов;
- раскатка по одной ноде (standby первыми, лидер последним) без потери VIP/API;
- воспроизводимость: значения в `k8s/kube-vip/kube-vip.yaml` попадают в
  offline-extras новых образов и в шаблон на существующих нодах.

**Non-Goals:**

- ресурсы остальных static-подов (`etcd`, `kube-apiserver`,
  `kube-controller-manager`, `kube-scheduler`);
- правка PriorityClass в `k8s/priority-classes/`;
- LimitRange/ResourceQuota в `kube-system`;
- изменение версии/образа/флагов kube-vip.

## Decisions

### D1. Значения requests/limits: 20m/64Mi → 200m/128Mi

```yaml
    resources:
      requests:
        cpu: 20m
        memory: 64Mi
      limits:
        cpu: 200m
        memory: 128Mi
```

- requests: `cpu: 20m` — выше наблюдаемого пика 5m с запасом; `memory: 64Mi` —
  выше наблюдаемых 17–40Mi, при этом накладные расходы на саму маленькую ноду
  `nuc3` (4 CPU / ~3.9 GiB) малы: +20m/+64Mi.
- limits: `cpu: 200m` (40× от наблюдаемого пика — старт/failover не упираются в
  троттлинг), `memory: 128Mi` (≈3× от наблюдаемого максимума 40Mi — запас на
  пик при перехвате VIP, но без риска съесть память `nuc3`).
- QoS = `Burstable` (requests < limits), под не вытесняется первым как
  `BestEffort` и получает гарантированные requests при kubelet admission.
- Альтернатива с `Guaranteed` (requests == limits) отвергнута: жёсткий
  memory limit на уровне 64Mi рискует OOMKill в момент failover, а ставить
  requests 128Mi без потребности — тратить гарантии на маленькой `nuc3`.

### D2. `priorityClassName: system-node-critical`

Встроенный в Kubernetes PriorityClass (`value: 2000001000`), его использует
kubeadm для остальных control-plane static-подов — создавать/менять
PriorityClass не нужно (`k8s/priority-classes/` содержит только пользовательские
`high/medium/low-priority`). Поле задаётся в `spec` пода (не контейнера):

```yaml
spec:
  containers:
  - ...
  priorityClassName: system-node-critical
```

Static pod создаёт kubelet, priority применяется через admission; после
перезапуска `spec.priority` = `2000001000`.

### D3. Правка источника и раскатка на ноды

1. В `k8s/kube-vip/kube-vip.yaml`: `resources: {}` заменить на блок из D1,
   добавить `priorityClassName: system-node-critical` в `spec` (порядок полей:
   после `hostNetwork`/`volumes` или рядом с `containers` — на валидность не
   влияет, придерживаться алфавитного/существующего стиля).
   Официальный генератор kube-vip v1.3.2 эти поля не выводит (эмитит
   `resources: {}`), поэтому в README фиксируется: при перегенерации манифеста
   блок `resources`/`priorityClassName` нужно добавлять заново.
2. Для уже установленных нод: обновить шаблон `/opt/offline/kube-vip/kube-vip.yaml`
   (сделать записываемым, `install -m 0644`) и запустить `sudo nuc-kube-vip` —
   он подставит `vip_interface` из default route (на всех нодах сейчас Wi-Fi,
   совпадает с текущими значениями) и перезапишет
   `/etc/kubernetes/manifests/kube-vip.yaml`; kubelet перезапустит под.
   Порядок: сначала standby (`nuc2`, `nuc3`), последним лидер (`nuc1`);
   лидера определять перед каждой нодой по
   `kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}'`.
3. Новые образы `images/onprem` получат значения автоматически (`build.sh`
   копирует обновлённый `k8s/kube-vip/kube-vip.yaml`).

Откат: вернуть в `kube-vip.yaml` `resources: {}` и убрать `priorityClassName`,
обновить шаблон и манифест на нодах тем же порядком (standby → лидер) или
восстановить сохранённые копии `/etc/kubernetes/manifests/kube-vip.yaml.bak`;
остатков (PV, Secret, метки) нет, VIP/Lease не меняются.

## Риски / Trade-offs

- [Перезапуск static-пода kube-vip] → на standby VIP не затронут; на лидере
  kubelet пересоздаёт под, VIP переезжает/возвращается за ~10–20 с (Lease
  `leaseDuration 15s`). Митигация: standby первыми, лидер последним; после
  каждого шага — `kubectl -n kube-system get pods | rg '^kube-vip-'` и
  `curl -k https://192.168.88.2:6443/livez`.
- [`nuc-kube-vip` перезапишет `vip_interface`] → на всех трёх нодах default
  route идёт через Wi-Fi (`wlp0s20f3`/`wlo1`), что совпадает с требуемым
  интерфейсом VIP; после запуска сверять `vip_interface` в манифесте.
- [Memory limit 128Mi] → наблюдаемый максимум 40Mi; при OOMKill kubelet
  перезапустит под, но лимит выбран с запасом ≥3× и сценарий failover
  проверяется.
- [Генератор манифеста] → `kube-vip manifest pod` не выводит
  `priorityClassName` и печатает `resources: {}`; при будущем апгрейде версии
  значения добавляются вручную (зафиксировано в README).
- [Статические поды и admission] → `priorityClassName`/`resources` в static
  pod применяются kubelet'ом (как у kubeadm-подов); проверка — по фактическому
  `spec.priorityClassName`/`status.qosClass` подов.

## Migration Plan

1. Обновить `k8s/kube-vip/kube-vip.yaml` (D1, D2), проверить YAML
   (`kubectl apply --dry-run=client -f k8s/kube-vip/kube-vip.yaml` или
   `python3 -c 'import yaml; ...'`).
2. Для каждой standby-ноды (`nuc2`, `nuc3`), затем для лидера (`nuc1`):
   `scp k8s/kube-vip/kube-vip.yaml <node>:/tmp/kube-vip.yaml`, на ноде
   `sudo install -m 0644 /tmp/kube-vip.yaml /opt/offline/kube-vip/kube-vip.yaml`,
   `sudo nuc-kube-vip`; дождаться `kube-vip-<node>` в `Running`.
3. Проверить все сценарии спеки (requests/limits/QoS/priority, `livez`,
   `holderIdentity`, VIP на одной ноде).
4. Обновить README/`docs/plan.md`/`docs/versions.md`; архивировать change после
   ревью PR.

Откат: шаг 2 с прежним манифестом (или `*.bak`) в обратном порядке: лидер
последним не обязательно — достаточно standby → лидер; проверить `livez`.

## Проверка принципов проекта

| Гейт (.clinerules/SDD.md) | Статус |
| --- | --- |
| Идемпотентность | да: повторный `nuc-kube-vip` с тем же шаблоном даёт тот же манифест; `scp`+`install` перезаписывает детерминированно |
| Секреты вне git | да: секреты не затрагиваются |
| Пины версий | новых пинов нет (kube-vip v1.3.2, образ не меняется) |
| Закрытый контур | да: новых образов/чартов/пакетов нет, манифест уже в offline-extras |
| IP-план | да: VIP/порты/подсети не меняются |
| Ёмкость nuc3 | ок: +20m CPU / +64Mi memory в requests на ноду |
| Кворум etcd | ок: etcd/API-сервер не перезапускаются; kube-vip перезапускается по одному |
| Откат | да: возврат прежнего блока `resources`/без `priorityClassName` и раскатка по нодам |

## Open Questions

- Нужно ли следующим change'ом закрыть requests/limits и приоритет для
  остальных static-подов, у которых сейчас нет memory requests/limits
  (`kube-apiserver`, `kube-controller-manager`, `kube-scheduler`), — вне этого
  change.

# Proposal

## Why

В Alertmanager одновременно активны 11 алертов в namespace `kube-system`
(`https://alertmanager.homelab.lan/#/alerts?...filter={namespace="kube-system"}`):

- `TargetDown` ×3 (`kube-etcd`, `kube-scheduler`, `kube-controller-manager` —
  100% целей недоступны);
- `etcdInsufficientMembers` (critical, 0 членов) и `etcdMembersDown` (3 члена);
- `KubeSchedulerInstanceUnreachable` ×3 (`nuc1`/`nuc2`/`nuc3`);
- `KubeControllerManagerInstanceUnreachable` ×3 (`nuc1`/`nuc2`/`nuc3`).

Все 11 алертов имеют одну причину: в kubeadm-кластере метрики
`kube-scheduler` (`:10259`), `kube-controller-manager` (`:10257`) и `etcd`
(`:2381`) слушают только `127.0.0.1`, а ServiceMonitor'ы kube-prometheus-stack
скрейпят `InternalIP` нод `10.10.200.11–13` (приватная сеть `10.10.200.0/24`).
`vmagent` получает `connection refused` по всем девяти целям, правила
`TargetDown`/`...InstanceUnreachable`/`etcd*` постоянно firing и шумят в
Telegram, маскируя реальные проблемы; метрики control-plane (scheduler,
controller-manager, etcd) в VictoriaMetrics отсутствуют.

В `k8s/monitoring/README.md` текущее поведение описано как «ошибки ожидаемы»,
но это не соответствует цели наблюдаемости: штатные алерты kube-prometheus-stack
для control-plane должны быть зелёными, а метрики — собираться.

## What Changes

- Метрики `kube-scheduler`, `kube-controller-manager` и `etcd` на всех трёх
  control-plane нодах начинают слушать интерфейсы, доступные с `InternalIP`
  нод, чтобы ServiceMonitor'ы kube-prometheus-stack успешно скрейпили их без
  изменения целей и правил алертов.
- Изменение закрепляется в конфигурации kubeadm (чтобы переживать
  `kubeadm upgrade`) и применяется к живым static-подам идемпотентным
  пер-нодовым скриптом с бэкапом и проверкой здоровья etcd (по одной ноде,
  кворум etcd 2/3 сохраняется).
- Спека `observability/centralized-telemetry` дополняется требованием о
  успешном сборе метрик control-plane и отсутствии штатных алертов
  `kube-system`; README компонента, `docs/plan.md` и `docs/versions.md`
  обновляются (фактические выводы проверки, диагностика, порядок применения и
  отката).

## Capabilities

### New Capabilities

<!-- нет: расширяется существующая capability observability/centralized-telemetry -->

### Modified Capabilities

- `observability/centralized-telemetry`: добавляется требование «Скрейп метрик
  control-plane компонентов без ошибок» (все цели `kube-scheduler`,
  `kube-controller-manager`, `kube-etcd` имеют `up=1`; в Alertmanager нет
  активных `TargetDown`/`...InstanceUnreachable`/`etcdMembersDown`/
  `etcdInsufficientMembers` в `kube-system`; настройка сохраняется в
  `kubeadm-config`).

## Impact

- затрагиваемые пути репозитория: `k8s/monitoring/` (новые скрипты патча
  `kubeadm-config` и применения на ноде, `README.md`),
  `openspec/specs/observability/centralized-telemetry/spec.md` (через
  дельта-спеку change), `docs/plan.md`, `docs/versions.md`.
- внешние эффекты: на нодах `nuc1`–`nuc3` открываются порты метрик
  `10257/tcp`, `10259/tcp`, `2381/tcp` на всех интерфейсах (включая LAN
  `192.168.88.0/24` и приватную сеть `10.10.200.0/24`); static-поды
  `kube-scheduler`, `kube-controller-manager`, `etcd` последовательно
  перезапускаются по одной ноде; существующие ServiceMonitor'ы, правила
  алертов и RBAC скрейпа не меняются.

## Вне области

- Включение TLS/аутентификации на etcd metrics-эндпоинте `:2381` и изменение
  схемы скрейпа etcd (`http` → `https`) — отдельный change.
- Настройка host-firewall (nftables) для ограничения доступа к портам метрик
  по источникам — отдельный change (изменение доступа к сервисам требует
  согласования с оператором).
- Отключение или переписывание правил алертов kube-prometheus-stack
  (`TargetDown`, `etcdMembersDown`, `etcdInsufficientMembers`,
  `KubeSchedulerInstanceUnreachable`,
  `KubeControllerManagerInstanceUnreachable`) и ServiceMonitor'ов.
- Скрап metrics-эндпоинтов control-plane через локальный прокси/сайдкар
  (вариант без изменения bind-адресов) — отклонён в design.md.
- Изменение прочих компонентов `kube-system` (kube-apiserver, kubelet,
  CoreDNS, kube-vip) и их мониторинга.

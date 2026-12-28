# Proposal: алерт при деградации скорости линка ниже 1 Гбит/с

## Why

На `nuc1` разбирали рост `rx_dropped` на `eno1`: причиной оказались
Ethernet PAUSE-кадры (`0x8808`) от дешёвого свитча/медиаконвертера
(`00:e0:4c:…`), а не потери трафика. При этом попутно выяснилось, что
`eno1` на `nuc2` периодически согласует **100 Мбит/с** вместо 1000 Мбит/с
(I219-V умеет 1 Гбит/с; ранее в `k8s/private-network/README.md` уже
отмечалось «100 Mbps — кабель/свитч проверить отдельно»). Сейчас ни одно
правило VMAlert не замечает, что проводной линк кластера опустился на
ниже 1 Гбит/с (включая 100 Мбит/с и ниже, а также любое промежуточное
значение): метрика `node_network_speed_bytes` есть в
VictoriaMetrics, но алерта на неё нет. Деградация линка приватной сети
`10.10.200.0/24` (etcd, kube-apiserver, kubelet, VXLAN Cilium) напрямую
режет пропускную способность и повышает задержки.

## What Changes

- Новое правило `NetworkLinkSpeedLow` в группе `network-interface.rules`
  `PrometheusRule` `monitoring/network-monitoring.rules`: срабатывает, когда
  согласованная скорость проводного интерфейса (`eno1|enp.*|eth.*`) стала
  ниже 1 Гбит/с (`node_network_speed_bytes < 125000000` и `> 0`), дольше 5 минут,
  `severity: warning`, `component: network`; имя ноды из `node_uname_info`.
- Обновить комментарий-шапку `k8s/monitoring/network-alerts.yaml`,
  документацию (`k8s/monitoring/README.md`, `docs/plan.md`,
  `docs/versions.md`) и дельта-спеку `observability/network-health-alerts`.

## Capabilities

### New Capabilities

<!-- нет -->

### Modified Capabilities

- `observability/network-health-alerts`: новое требование — деградация
  скорости проводного линка ниже 1 Гбит/с поднимает алерт
  `NetworkLinkSpeedLow`.

## Impact

- затрагиваемые пути репозитория: `k8s/monitoring/network-alerts.yaml`,
  `k8s/monitoring/README.md`, `docs/plan.md`, `docs/versions.md`,
  `openspec/changes/alert-link-speed-degradation/`.
- внешние эффекты: `kubectl apply -f k8s/monitoring/network-alerts.yaml`
  обновляет `PrometheusRule` (оператор конвертирует в `VMRule`, VMAlert
  перечитывает правила; поды не перезапускаются); при деградации линка
  алерт уходит в Alertmanager → Telegram существующим receiver `alerts`.
  Образы, чарты, порты, DNS, LB-IP, сетевые настройки нод не меняются.
- доступ: не затрагивается (правило только читает метрики).

## Вне области

- Ремонт кабеля/порта/свитча и выравнивание линка `nuc2` до 1 Гбит/с —
  отдельная задача эксплуатации (вне change).
- PAUSE-кадры `0x8808` и шумный счётчик `rx_dropped`/алерт
  `NetworkInterfaceReceiveDrops` на `nuc1` — отдельная тема (не входит).
- Wi-Fi интерфейсы (`wl.*`): у них нет осмысленной «гигабитной» скорости
  в `node_network_speed_bytes`, правило смотрит только на проводные
  `eno1|enp.*|eth.*`.
- Скорости выше 1 Гбит/с (2.5G/5G/10G) — правило проверяет только факт
  «ниже гигабита», лаборатория использует 1G-порты.

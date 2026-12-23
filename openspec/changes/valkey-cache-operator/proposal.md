# Proposal

## Why

В кластере нет общего key-value хранилища для приложений: кэш, сессии, счётчики
и очереди разработчики вынуждены поднимать каждому у себя в namespace (или
обходиться без них), а единственный Redis в кластере — встроенный в Argo CD
(`argocd-redis`), недоступный приложениям и без ACL. Платформенный Valkey под
управлением оператора закрывает эту потребность один раз: один адрес
`valkey.valkey.svc:6379`, отдельный ACL-пользователь и пароль на приложение,
метрики и алерты в общем контуре наблюдения, сетевые ограничения и
воспроизводимая установка из закрытого контура.

## What Changes

- Установка Valkey-оператора (hyperspike/valkey-operator) в namespace
  `valkey-operator-system`: CRD `valkeys`/`valkeyusers`/`valkeybackups` и др.,
  образы из приватного registry по дайджесту, чарт из офлайн-набора.
- Один инстанс Valkey `valkey` в namespace `valkey` в режиме одиночного сервера
  (cluster mode выключен, одна реплика-под — решение 3 оператора, вариант C):
  PVC на TopoLVM, персистентность RDB+AOF, автогенерируемый пароль в Secret.
- Выдача доступа приложениям и dev-тенантам: пароль пользователя `default` из
  Secret `valkey` либо отдельный ACL-пользователь (`ValkeyUser`) с паролем и
  `uri` в сгенерированном Secret; сам Valkey наружу (LAN/WAN) не публикуется.
- Сетевые ограничения: политика Cilium от оператора — порт `6379` только
  подам с меткой участия в homelab (namespace приложений и `dev-*`), порт
  метрик `9121` — только из `monitoring`.
- Наблюдаемость: ServiceMonitor и PrometheusRule оператора с меткой
  `release=monitoring` (существующий VMAgent `scraper` + VMAlert `ruler`),
  RBAC на чтение метрик оператора.
- GitOps: Application `valkey` в `apps/` (ручная синхронизация, как у
  остальных приложений), манифесты в `k8s/valkey/` + README по шаблону.
- Пины в `docs/versions.md` и `images/common/images.list`, чарт в
  офлайн-набор (`images/onprem/build.sh`, `images/cloud/scripts/05-assets.sh`),
  запись в `docs/plan.md`.

### Вне области

- Отказоустойчивость (реплики, Sentinel+HAProxy, Valkey Cluster из нескольких
  шардов) — сознательно одиночный сервер; HA — отдельный change.
- Резервные копии в S3 (`ValkeyBackup`, MinIO) — отдельный change после
  `keycloak-db-backup-s3`.
- TLS внутри кластера (`spec.tls` через cert-manager, `rediss://`) — трафик
  ограничен политикой Cilium; TLS — отдельный change при необходимости.
- Публикация в LAN/WAN (LoadBalancer/LB-IP, Gateway, HTTPRoute, DNS MikroTik) —
  не требуется, доступ только изнутри кластера через ClusterIP.
- Замена `argocd-redis` / собственных Redis приложений на общий Valkey.
- Отдельный Valkey-инстанс на каждого dev-тенанта (свой CR в `dev-*`).
- Автоматическая выдача секретов приложениям (копирование Secret в их
  namespace) — секреты передаются вручную/скриптом вне этого change.

## Capabilities

### New Capabilities

- `cluster/valkey-cache`: платформенный Valkey под управлением оператора —
  установка оператора из закрытого контура, одиночный инстанс с PVC и
  персистентностью, аутентификация и ACL-пользователи на приложение, сетевые
  ограничения Cilium, метрики/алерты `release=monitoring`, GitOps-доставка,
  идемпотентность и откат.

### Modified Capabilities

<!-- нет: существующие спеки (cluster/gitops-delivery, observability/*,
     access/developer-access) не меняют требований — Valkey добавляется как
     новый потребитель их контрактов (Application в apps/, ServiceMonitor с
     release=monitoring, Namespace dev-* с меткой участия в homelab) -->

## Impact

- `k8s/valkey/` — новый компонент: `values.yaml` оператора, манифест
  `Valkey`, `ValkeyUser`, `apps/valkey/application.yaml`, README по шаблону
  `.clinerules/IaC.md`.
- `apps/valkey/application.yaml` — новый Application (ручная синхронизация).
- `images/common/images.list` — дайджесты образов оператора, Valkey и
  экспортёра; `images/onprem/build.sh`, `images/cloud/scripts/05-assets.sh` —
  чарт `valkey-operator` в офлайн-наборе.
- `docs/versions.md` (пины и журнал проверок), `docs/plan.md` (текущее
  состояние и решения) — обновляются по ходу реализации.
- Внешние эффекты: namespaces `valkey-operator-system` и `valkey`; Service
  `valkey.valkey.svc:6379` (ClusterIP, только внутри кластера); PVC 1Gi на
  TopoLVM (том закрепляется на `nuc1` или `nuc2`, `nuc3` отгорожена taint'ом
  `dedicated=blocked:NoSchedule`); ClusterRoleBinding на чтение метрик
  оператора; новые правила алертов (VMRule из PrometheusRule чарта) в общем
  Alertmanager/Telegram. LB-IP, DNS и правила MikroTik не затрагиваются.

# Migration: Keycloak StatefulSet to Deployment

## Why

Keycloak в настоящее время развёрнут через StatefulSet (чарт `codecentric/keycloakx`). При отказе ноды `nuc2` под `keycloak-0` не переместился на живую ноду автоматически — Pod остался в статусе `Terminating` на недоступной ноде.

StatefulSet не подходит для Keycloak в текущей конфигурации:
- Keycloak использует внешнюю БД (CloudNativePG), не требует стабильных сетевых идентификаторов
- Нет persistent volume для данных Keycloak (все данные в БД)
- При отказе ноды нужен быстрый переезд на живую ноду, а не ожидание восстановления

Deployment обеспечит:
- Автоматический переезд пода на живую ноду при отказе
- Простое масштабирование при необходимости
- Соответствие design.md, где указано "Deployment поднимает под на живой ноде"

## What Changes

1. **Migrate StatefulSet to Deployment** — изменить values.yaml для использования Deployment вместо StatefulSet
2. **Update chart configuration** — добавить параметры для Deployment в values.yaml
3. **Update README** — отразить изменения в инструкции по установке
4. **Verify failover** — протестировать переезд пода при отказе ноды

## Impact

- Affected specs: `openspec/specs/access/developer-access/spec.md` (сценарий потери ноды с подом IdP)
- Affected code: `k8s/keycloak/values.yaml`, `k8s/keycloak/README.md`
- Breaking: нет (под будет перезапущен, но данные в БД сохранены)
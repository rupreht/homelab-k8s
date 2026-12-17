# Design: Закрыть публичный доступ к консоли администратора IdP

## Целевая среда

- Кластер: 3× Intel NUC (kubeadm, Kubernetes v1.36.8 по пину; живой кластер v1.36.7), etcd-кворум 2/3, namespace `keycloak`.
- IdP: Keycloak 26.8.1 в `Deployment/keycloak`, Service `keycloak-http` (ClusterIP, порты 80/443/9000), TLS от `homelab-ca`.
- Вход: Cilium 1.20.5 Gateway API v1.6.3, Gateway `keycloak-gateway` в namespace `keycloak`, LB-IP `192.168.88.211` из пула `192.168.88.200–240`, HTTPRoute `keycloak` на `sso.homelab.lan`.
- Адрес и порты: `sso.homelab.lan` → `192.168.88.211`, HTTPS 443 (HTTP 80 редиректит на HTTPS через `keycloak-http-redirect`).

## Пины и поставка (закрытый контур)

- Новые образы, чарты и версии не добавляются: используются закреплённые `keycloakx 7.4.0` / Keycloak `26.8.1` (`docs/versions.md`), Cilium `1.20.5`, Gateway API v1.6.3.
- Изменяется только `k8s/keycloak/values.yaml` (правила `httpRoute.rules`) и документация; поставка в закрытом контуре не меняется.
- CRD Gateway API v1.6.3 поддерживает фильтр `URLRewrite` (`ReplacePrefixMatch`), а шаблон `keycloakx/templates/httproute.yaml` пробрасывает `httpRoute.rules[].filters` в HTTPRoute — проверено по закреплённому чарту из кэша Helm.

## Решение

Добавить в `httpRoute.rules` первое правило для префикса `/admin` с фильтром `URLRewrite`, переписывающим путь в несуществующий `/__admin_disabled__`, и оставить правило `/` без изменений:

```yaml
rules:
  - matches:
      - path:
          type: PathPrefix
          value: /admin
    filters:
      - type: URLRewrite
        urlRewrite:
          path:
            type: ReplacePrefixMatch
            replacePrefixMatch: /__admin_disabled__
  - matches:
      - path:
          type: PathPrefix
          value: /
```

Почему так:

- В Gateway API нет фильтра «deny»; `RequestRedirect` дал бы `302` и уводил бы на другую страницу, а `URLRewrite` на заведомо несуществующий путь отдаёт `404` от Keycloak — однозначный отказ в доступе без нового backend-сервиса и без дополнительных образов.
- Gateway API выбирает правило с более длинным префиксом: `/admin` (и `/admin/...`) попадает в первое правило, остальные пути (`/realms/...`, `/resources/...`, `/`) — во второе.
- Публичный HTTP-listener 80 продолжает отдавать `301` на HTTPS, поэтому `http://sso.homelab.lan/admin/` в итоге приводит на `https://sso.homelab.lan/admin/`, который отдаёт `404`.
- Admin REST API (`/admin/realms/...`) закрывается тем же префиксом `/admin`; для администратора сохраняется внутренний доступ через `kubectl -n keycloak port-forward svc/keycloak-http 18080:80` с заголовком `Host: sso.homelab.lan` (браузерная консоль также доступна через port-forward/внутренний проброс, публичный URL её не обслуживает).

## Сетевые требования

- DNS `sso.homelab.lan` → `192.168.88.211` (MikroTik static DNS) не меняется.
- LB-IP, BGP-анонс `bgp: advertise`, L2-анонсы и Gateway listeners (80/443) не меняются; новые порты не открываются.
- TLS-сертификат `sso.homelab.lan` и Secret `keycloak-tls` не меняются.
- OIDC issuer `https://sso.homelab.lan/realms/homelab` и discovery остаются доступными с нод и из LAN.
- Namespace, метки и selector'ы не меняются; правило добавляется в существующий HTTPRoute `keycloak`.

## Порядок применения

1. Обновить `k8s/keycloak/values.yaml` (правило `/admin` перед `/`).
2. Применить только HTTPRoute из values, не запуская `helm upgrade` (в релизе `keycloak` StatefulSet удалён при миграции на Deployment; `helm upgrade` вернул бы StatefulSet):

   ```bash
   helm template keycloak codecentric/keycloakx --version 7.4.0 \
     --namespace keycloak -f k8s/keycloak/values.yaml \
     --show-only templates/httproute.yaml | kubectl apply -f -
   ```

   Команда идемпотентна: повторный `kubectl apply` не меняет объект (`unchanged`).
3. Проверить HTTPRoute и ответы `/admin`/discovery (см. `tasks.md`).

## Откат

- Убрать правило `/admin` из `k8s/keycloak/values.yaml`, повторить `helm template ... --show-only templates/httproute.yaml | kubectl apply -f -` (или удалить правило из живого HTTPRoute `kubectl -n keycloak edit httproute keycloak`).
- После отката остаётся только исходный HTTPRoute `keycloak` с правилом `/`; новые объекты, Secret'ы, PVC и DNS-записи не создавались, чистить нечего. Keycloak, БД, TLS и realm не затрагиваются.

## Риски

- **Браузерная консоль администратора по публичному URL перестанет открываться.** Это цель изменения; администратор использует port-forward (`kubectl -n keycloak port-forward svc/keycloak-http 18080:80`) и Admin REST API либо внутренний проброс. Публичный `/` теперь тоже ведёт на закрытый `/admin/` (редирект Keycloak) — это ожидаемо, OIDC-вход идёт через `/realms/...`.
- **Кворум etcd, TopoLVM, ёмкость `nuc3`:** изменение не затрагивает поды, тома и control-plane; обновляется только конфигурация HTTPRoute в Cilium Envoy, рестарт нод/подов не требуется.
- **Поддержка фильтра в Cilium:** если после применения статус HTTPRoute не станет `Accepted`/`ResolvedRefs` или `/admin` не вернёт `404`, откатить правило и использовать резервный вариант — явный список разрешённых OIDC-префиксов (`/realms`, `/resources`, `/robots.txt`) без `/admin`.
- **Ложное ощущение полной изоляции:** путь закрыт на Gateway, но Keycloak Admin REST API остаётся доступен внутри кластера и через port-forward — это сознательный компромисс для работы администратора.

## Проверка принципов проекта

| Гейт | Статус | Подтверждение |
| --- | --- | --- |
| Spec-First | выполнено | созданы `proposal.md`, `specs/access/developer-access/spec.md`, `design.md`, `tasks.md` |
| Воспроизводимость и пины | выполнено | пины не меняются (`keycloakx 7.4.0`, Keycloak 26.8.1, Cilium 1.20.5, Gateway API v1.6.3) |
| Идемпотентность и обратимость | выполнено | `kubectl apply` render-шаблона идемпотентен; откат — удаление правила |
| Проверяемость | выполнено | сценарии спеки проверяются `curl` с кодами `404`/`200`/`401` и `kubectl get httproute` |
| Документация на русском, без секретов | выполнено | README/plan/versions обновляются, секретов и ключей нет |
| Кворум etcd / TopoLVM / ёмкость `nuc3` | не затронуто | нет изменений подов, томов и нод |
| Учёт сложности | не требуется | реализация одним правилом существующего HTTPRoute |

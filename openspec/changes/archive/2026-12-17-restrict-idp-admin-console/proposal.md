# Proposal: Закрыть публичный доступ к консоли администратора IdP

## Why

Консоль администратора Keycloak (`https://sso.homelab.lan/admin/`) сейчас доступна с того же адреса, что и OIDC-issuer для разработчиков: HTTPRoute `keycloak` маршрутизирует весь путь `/` в Keycloak. Публичный (общий для LAN) адрес не должен отдавать административную консоль и Admin REST API — это лишняя поверхность атаки и не соответствует разделению ролей «разработчик / администратор».

## What Changes

- Правила HTTPRoute `keycloak` перестают обслуживать путь `/admin`: запросы к `/admin` и `/admin/...` получают `404` от Keycloak, а не консоль/редирект на неё.
- OIDC-пути (`/realms/...`), форма входа и discovery продолжают работать без изменений.
- Администратор сохраняет доступ к Admin REST API и консоли внутренним способом (`kubectl port-forward` в namespace `keycloak`), без публикации отдельного хоста и без изменения DNS/LB-IP.
- Обновляются README компонента `k8s/keycloak`, `docs/plan.md` и `docs/versions.md`; в спеку `access/developer-access` добавляется требование о недоступности `/admin` с публичного адреса.

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `access/developer-access`: добавляется требование о недоступности консоли администратора IdP и Admin REST API по публичному адресу `https://sso.homelab.lan/admin` при сохранении OIDC-входа и внутреннего доступа администратора.

## Impact

- `k8s/keycloak/values.yaml` — правила `httpRoute.rules`.
- `k8s/keycloak/README.md` — порядок применения, проверка и внутренний доступ администратора.
- `docs/plan.md`, `docs/versions.md` — текущее состояние и журнал проверок.
- Живой кластер: HTTPRoute `keycloak` в namespace `keycloak` (Cilium Gateway API, LB-IP `192.168.88.211`).
- Внешние эффекты: DNS `sso.homelab.lan` → `192.168.88.211`, порты 80/443 и TLS не меняются; новые порты не открываются.

## Вне области

- Изменение аутентификации/авторизации Keycloak, realm `homelab`, клиента `kubernetes` и ролей администраторов.
- Отдельный административный hostname, второй LB-IP или отдельный Gateway, изменение TLS-сертификата и SAN.
- Отключение Admin REST API в самом Keycloak и настройка `--hostname-admin`.
- Правила firewall/NAT на MikroTik и публикация IdP в интернет (доступ извне LAN не настраивается).
- Перенос консоли администратора на другой порт или за пределы namespace `keycloak`.

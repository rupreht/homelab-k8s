# Design

## Context

См. proposal.md — Why. Состояние на 23.12.2026 (до удаления):

- Кластер: namespace `public-gateway` с Gateway `public-gateway` (LB-IP
  `192.168.88.220`, Service `cilium-gateway-public-gateway`), HTTPRoute
  `keycloak-public`, Certificate/Secret `sso-homelab-rupreht-ru`;
  cluster-scoped ClusterIssuer'ы `letsencrypt-prod`/`letsencrypt-staging`; в ns
  `keycloak` — ReferenceGrant `keycloak-http-public-gateway` (и отдельный
  `keycloak-tls` — не трогаем). Argo CD Application `public-gateway`
  (`Synced/Healthy`) трекает ровно эти 6 ресурсов.
- MikroTik: WAN-правила 443/6443 уже удалены (`close-public-ingress`); на роутере
  остались только `redirect dns-query`, `defconf: masquerade` и стандартные
  drop/accept правила.
- cert-manager v1.21.3 (ns `cert-manager`, 3 пода Running) + Secret'ы
  `cloudflare-api-token`, `letsencrypt-*-account-key` — остаются по решению
  оператора.
- Cloudflare DNS: A `sso.homelab.rupreht.ru → 92.54.127.201` (жива), возможна TXT
  `_acme-challenge.sso.homelab.rupreht.ru`.
- Keycloak: `k8s/keycloak/deployment.yaml` запускает pod с `--hostname-strict=false`
  (костыль под два входа); `k8s/keycloak/values.yaml` (helm-исторически) —
  `--hostname=https://sso.homelab.lan`. Keycloak управляется Argo CD Application
  `keycloak` (файлы `db-cluster.yaml`, `deployment.yaml`,
  `ciliumnetworkpolicy-admin-private.yaml`).

## Goals / Non-Goals

**Goals:**

- удалить `keycloak-public` и все связанные объекты (кластер, git, Argo CD,
  Cloudflare DNS);
- вернуть Keycloak к фиксированному `--hostname=https://sso.homelab.lan`;
- не затронуть LAN-входы (`sso.homelab.lan`, `argocd.homelab.lan`, `.212`), VIP
  API и cert-manager.

**Non-Goals:**

- удаление cert-manager и его Secret'ов;
- правки MikroTik (правила уже удалены) и offline-набора образов;
- перенос/удаление `kube-api-public-ingress` документации (уже снят).

## Decisions

### D1. Удаление ресурсов явными kubectl delete + удаление Application

Порядок: удалить Argo CD Application `public-gateway` (чтобы контроллер не
пытался синхронизировать удаляемое — автосинка нет, но drift-детект лишний),
затем удалить объекты: namespace `public-gateway` (каскадом уносит Gateway,
Service `.220`, HTTPRoute, Certificate, Secret), ReferenceGrant
`keycloak/keycloak-http-public-gateway`, ClusterIssuer'ы `letsencrypt-prod` и
`letsencrypt-staging` (cluster-scoped — не удаляются с namespace). Проверка:
`kubectl -n public-gateway get ...` → NotFound/namespace отсутствует,
`kubectl get clusterissuer` → пусто, `kubectl -n keycloak get referencegrant` →
только `keycloak-tls`, LB-IP `.220` больше не занят.

Альтернатива — каскадное удаление Application через `argocd app delete`:
отклонена, т.к. требует CLI-логина, а `kubectl`-удаление детерминированно и
проверяемо.

### D2. cert-manager и его Secret'ы остаются

По решению оператора `helm uninstall cert-manager` не выполняется; Secret
`cloudflare-api-token` используется для удаления DNS-записи и остаётся; ACME-ключи
остаются. Certificate/ClusterIssuer'ы удаляются (они — часть public-gateway), но
CRD и оператор живы для будущих сертификатов.

### D3. Cloudflare DNS удаляется через API из Secret'а

Токен читается из `cert-manager/cloudflare-api-token` (в git не попадает):
найти zone id `rupreht.ru`, удалить A `sso.homelab.rupreht.ru` и TXT
`_acme-challenge.sso.homelab.rupreht.ru` (если есть), проверить
`dig @1.1.1.1 +short sso.homelab.rupreht.ru` → пусто. Secret не удаляется.

### D4. Keycloak: `--hostname=https://sso.homelab.lan`

В `k8s/keycloak/deployment.yaml` заменить `--hostname-strict=false` на
`--hostname=https://sso.homelab.lan` (как в `values.yaml`); комментарий обновить:
единственный вход — LAN. Применить `kubectl apply -f k8s/keycloak/deployment.yaml`
→ один рестарт пода Keycloak (single replica, короткий разрыв OIDC); дождаться
`rollout status`, проверить discovery `issuer=https://sso.homelab.lan/realms/homelab`
и OIDC-редирект Argo CD (`/auth/login` → 303 на `sso.homelab.lan`).

Риск: если Keycloak не поднимется с новым аргументом — откатить `kubectl apply`
предыдущего манифеста (аргумент `--hostname` поддерживается Keycloak 26.8.1, в
`values.yaml` уже использовался). Откат: вернуть `--hostname-strict=false`.

### D5. Репозиторий и спеки

- Удалить `k8s/public-gateway/` и `apps/public-gateway/application.yaml`; в
  `apps/homelab-project.yaml` убрать destination `public-gateway` (namespace
  удаляется).
- `mikrotik/close-public-ingress.rsc`: оставить удаление правил kube-api 6443
  (443-правила уже удалены; блок для 443 можно сохранить как безопасный no-op или
  убрать — убрать, чтобы не путать; в комментарии указать, что 443-правила и
  public-gateway удалены 23.12.2026).
- Спеки: `network/public-ingress` — удалить требования LAN/closed и добавить
  требование «объекты публичного входа Keycloak удалены»; `cluster/gitops-delivery`
  — убрать `public-gateway` из списка Applications; `access/developer-access` —
  добавить требование фиксированного `--hostname=https://sso.homelab.lan`.
- Документация: `docs/plan.md` (убрать/переписать раздел public-gateway и IP-план
  `.220`), `docs/versions.md` (запись 23.12.2026 с командами и выводами),
  README'и (`mikrotik`, `keycloak`, `argocd`, `kube-api-public-ingress`).

## Порядок применения и откат

1. Удалить Application и объекты public-gateway в кластере, проверить LAN.
2. Удалить DNS-записи в Cloudflare, проверить `dig`.
3. Переключить Keycloak на `--hostname=https://sso.homelab.lan`, проверить
   discovery/редирект Argo CD.
4. Обновить git/спеки/доки, `openspec validate --all --strict`, архивировать
   change.

Откат: вернуть `k8s/public-gateway/` и `apps/public-gateway/application.yaml` из
истории git, `git revert` коммита; объекты в кластере восстановить
`kubectl apply -f k8s/public-gateway/` (cert-manager и токен на месте, Certificate
выпустится заново); DNS-запись вернуть в Cloudflare; при необходимости вернуть
`--hostname-strict=false`.

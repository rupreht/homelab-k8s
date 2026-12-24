# Доступ разработчиков — OIDC-аутентификация, аудит и тенанты

Конфигурация доступа разработчиков в кластер (`openspec/changes/oidc-dev-namespaces`):
structured authentication API-сервера (`--authentication-config`), аудит уровня
`Metadata`, RBAC по группам IdP, идемпотентный скрипт тенанта и шаблон kubeconfig
с `kubelogin`. Решения и порядок применения — `design.md` (решения 4–7).

## Файлы

| Файл | Назначение |
| --- | --- |
| `authentication-config.yaml` | structured authentication для API-сервера: issuer, audiences, claimMappings, claimValidationRules (шаг 4.1) |
| `audit-policy.yaml` | политика аудита: `Metadata`, `omitStages: [RequestReceived]` (шаг 4.2) |
| `rbac-admins.yaml` | ClusterRoleBinding группы `k8s-admins` → `cluster-admin` (шаг 3.1) |
| `kubeconfig-dev.template.yaml` | шаблон kubeconfig с exec-плагином `kubelogin` (шаг 4.6) |
| `tenant.sh` | идемпотентное заведение тенанта `dev-<логин>` (шаг 3.2) |
| `README.md` | этот документ |

## Предварительные требования

1. IdP Keycloak доступен по каноническому адресу
   `https://sso.homelab.rupreht.ru` (change `open-external-grafana-sso`;
   публичный Gateway `public-gateway` `.214`, Let's Encrypt; LAN-алиас
   `sso.homelab.lan` работает), realm `homelab` импортирован, клиент
   `kubernetes` — public + PKCE.
2. Оператор БД и кластер БД IdP подняты (`k8s/databases/README.md`).
3. Кластер: 3 ноды `Ready`, etcd-кворум 2/3 — API-сервер перезапускается по
   одной ноде (`nuc2` → `nuc3` → `nuc1`).
4. `kubectl` с сертификатным (break-glass) kubeconfig администратора: он
   сохраняется после включения OIDC.
5. На ноутбуке разработчика — `kubectl` и `kubelogin` (пин — `docs/versions.md`);
   TLS публичного IdP — Let's Encrypt (ISRG Root X1, доверие системного store),
   отдельная установка `homelab-ca` для IdP больше не нужна.

## Установка

Порядок: RBAC администраторов (3.1) → тенанты (3.2) → конфигурация
API-сервера и шаблон kubeconfig (4.1–4.6, после того как IdP отвечает).

```bash
# 1) RBAC администраторов: группа IdP k8s-admins → cluster-admin
kubectl apply -f k8s/access/rbac-admins.yaml

# 2) тенант разработчика (идемпотентно, повторный запуск — «unchanged»)
k8s/access/tenant.sh alice
k8s/access/tenant.sh bob
```

`tenant.sh` создаёт (или обновляет) одной командой: Namespace `dev-<логин>` с
метками Pod Security `restricted`, RoleBinding группы IdP `k8s-dev-<логин>` на
ClusterRole `edit`, ResourceQuota `tenant-quota` (квоты спеки), ResourceQuota
`deny-high-priority` и LimitRange с дефолтами `100m/256Mi` → `500m/512Mi`.
Логин валидируется по `[a-z0-9-]+`, перед apply проверяется доступ к кластеру.

## Как выдать доступ разработчику

1. **Завести пользователя и группу в IdP** (консоль IdP →
   `https://sso.homelab.lan`, realm `homelab`; пароль — вне git):
   * группы `k8s-dev-<логин>` (например `k8s-dev-alice`) уже импортированы из
     `k8s/keycloak/realm-homelab.json`; новую группу — Users → Groups → Create;
   * пользователь `<логин>` (Users → Add user), в Credentials задать пароль,
     в Groups добавить его в `k8s-dev-<логин>`.
   Для администратора: добавить пользователя в группу `k8s-admins`.
2. **Завести тенант в кластере** (админский/break-glass kubeconfig):

   ```bash
   k8s/access/tenant.sh <логин>
   ```

3. **Выдать kubeconfig** — скопировать `k8s/access/kubeconfig-dev.template.yaml`
   в `~/.kube/config-dev` (он без персональных данных; менять нужно только
   `namespace` контекста при желании). Установка `kubelogin` и доверие CA —
   шаг 4.6 / `k8s/access/README.md` (раздел про kubeconfig).
4. **Проверка**:

   ```bash
   kubectl --kubeconfig ~/.kube/config-dev auth whoami -o yaml
   kubectl --kubeconfig ~/.kube/config-dev auth can-i create pods -n dev-<логин>
   ```

## Манифест разработчика (PSA restricted)

В тенантском namespace действует Pod Security `restricted` (enforce):
привилегированные поды отклоняются с `violates PodSecurity
"restricted:latest"`. Минимальный рабочий пример (не-root, без capabilities,
`seccompProfile: RuntimeDefault`):

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: demo
  namespace: dev-alice
spec:
  securityContext:
    runAsNonRoot: true
    runAsUser: 1000
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: demo
      image: docker.io/library/registry:2.8.3
      command: ["/bin/sh", "-c", "sleep 3600"]
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop: ["ALL"]
```

Без `resources` под получает дефолты LimitRange (`100m/256Mi` запрос,
`500m/512Mi` лимит).

**Требования к образам** (чтобы под прошёл PSA и ограничения кластера):

- в образе есть непривилегированный пользователь, контейнер запускается с
  `runAsNonRoot: true` и явным `runAsUser` (не `0`);
- приложение не слушает порты < 1024 и не требует `privileged`,
  `hostNetwork`, `hostPath`, `hostPort` и дополнительных capabilities;
- образы — из закрытого контура (`images/common/images.list`, приватный
  registry `192.168.88.210:5000` или локальные образы ноды);
- `imagePullPolicy: IfNotPresent`, без плавающих тегов;
- в манифесте не полагаться на автo-дефолты ресурсов в продакшене —
  указывать requests/limits явно (квота требует их у контейнера, LimitRange
  подставляет только при отсутствии).

## Kubeconfig разработчика и kubelogin

Шаблон `k8s/access/kubeconfig-dev.template.yaml` без персональных данных:
server `https://192.168.88.2:6443` (VIP, только LAN — kubectl из WAN недоступен),
CA кластера, exec-плагин `kubectl oidc-login get-token`
(`--oidc-issuer-url=https://sso.homelab.rupreht.ru/realms/homelab`,
`--oidc-client-id=kubernetes`, `--oidc-extra-scope=groups`; change
`open-external-grafana-sso`).

Установка клиента на ноутбуке (пин — `docs/versions.md`, `v1.36.5`):

```bash
# macOS (Homebrew)
brew install kubelogin
kubectl oidc-login --version   # Ожидаемо: kubelogin version v1.36.5

# либо krew (kubectl-плагин, версия пинится)
kubectl krew install oidc-login
```

Доверие CA `homelab-ca` на ноутбуке нужно для LAN-алиасов (`sso.homelab.lan`,
`grafana.homelab.lan`, `argocd.homelab.lan`); для публичного IdP
`https://sso.homelab.rupreht.ru` используется Let's Encrypt (системный trust
store, ручная установка CA не требуется):

```bash
# macOS, один раз, требует пароля администратора
sudo security add-trusted-cert -d -r trustRoot \
  -k /Library/Keychains/System.keychain k8s/keycloak/tls/homelab-ca.crt

# Linux (Debian/Ubuntu)
sudo cp k8s/keycloak/tls/homelab-ca.crt /usr/local/share/ca-certificates/homelab-ca.crt
sudo update-ca-certificates
```

DNS: в LAN MikroTik резолвит `sso.homelab.rupreht.ru` и
`grafana.homelab.rupreht.ru` → `192.168.88.214` (`mikrotik/dns-static-sso.rsc`,
`mikrotik/dns-static-grafana-public.rsc`), `sso.homelab.lan` → `192.168.88.211`
(`mikrotik/dns-static.rsc`) — WAN-hairpin не нужен.

Использование:

```bash
cp k8s/access/kubeconfig-dev.template.yaml ~/.kube/config-dev
# по желанию: заменить namespace контекста на dev-<логин>
kubectl --kubeconfig ~/.kube/config-dev get pods -n dev-alice
```

Ожидаемо: открывается браузер с формой входа IdP, после логина команда выполняется;
токен живёт 5 минут и обновляется через сохранённую сессию IdP (10 часов простоя).

Факт 15.12.2026: сквозной вход через `kubelogin v1.36.5` (linux-бинарь на
nuc3, тот же шаблон kubeconfig) с логином `alice` → `kubectl get pods -n dev-alice`
выполнился (`No resources found in dev-alice namespace.`); на ноутбуке DNS
резолвит `sso.homelab.lan` → `192.168.88.211`, discovery с ноутбука — `200`,
CA доверен — браузерный вход работает.

## Включение OIDC и аудита на API-сервере (runbook)

Порядок — по одной control-plane ноде (`nuc2` → `nuc3` → `nuc1`), кворум etcd
2/3 сохраняется, сертификатный break-glass доступ остаётся.

На каждой ноде:

1. Скопировать конфиги (в git):

   ```bash
   scp k8s/access/authentication-config.yaml 192.168.88.<N>:/tmp/ac.yaml
   scp k8s/access/audit-policy.yaml          192.168.88.<N>:/tmp/ap.yaml
   ssh 192.168.88.<N> 'sudo install -d -m 0755 /etc/kubernetes/oidc /etc/kubernetes/audit /var/log/kubernetes/audit \
     && sudo install -m 0644 /tmp/ac.yaml /etc/kubernetes/oidc/authentication-config.yaml \
     && sudo install -m 0644 /tmp/ap.yaml /etc/kubernetes/audit/policy.yaml'
   ```

2. Сохранить копию манифеста **ВНЕ** `/etc/kubernetes/manifests` (kubelet читает
   все файлы каталога: копия с тем же именем пода внутри даёт второй статический
   под, и apiserver переключается между old/new):

   ```bash
   ssh 192.168.88.<N> 'sudo cp -a /etc/kubernetes/manifests/kube-apiserver.yaml \
     /etc/kubernetes/kube-apiserver.yaml.bak-oidc'
   ```

3. Добавить в `kube-apiserver.yaml` аргументы и `hostPath`-тома (в `command`
   контейнера и `volumeMounts`/`volumes`):

   ```text
   --authentication-config=/etc/kubernetes/oidc/authentication-config.yaml
   --audit-policy-file=/etc/kubernetes/audit/policy.yaml
   --audit-log-path=/var/log/kubernetes/audit/audit.log
   --audit-log-maxsize=100 --audit-log-maxbackup=10 --audit-log-maxage=30
   ```

   тома: `/etc/kubernetes/oidc` (ro), `/etc/kubernetes/audit` (ro),
   `/var/log/kubernetes/audit` (rw, `DirectoryOrCreate`).

4. Подменить манифест атомарно (kubelet перечитывает директорию по событию —
   `cp`+`mv`, не правка in-place):

   ```bash
   ssh 192.168.88.<N> 'sudo cp /etc/kubernetes/manifests/kube-apiserver.yaml /etc/kubernetes/manifests/kube-apiserver.new \
     && sudo mv /etc/kubernetes/manifests/kube-apiserver.new /etc/kubernetes/manifests/kube-apiserver.yaml'
   ```

5. Проверить после каждой ноды: `kubectl get --raw=/readyz` → `ok`,
   `kubectl get nodes` → 3 `Ready`, аргументы пода/контейнера содержат
   `--authentication-config`, в `/var/log/kubernetes/audit/audit.log` появились
   записи. Если зеркальный под `kube-apiserver-<нода>` в `kubectl get pod`
   отстаёт — проверить фактический контейнер на ноде (`sudo crictl inspect ...`)
   и при необходимости пересоздать зеркальный под `kubectl -n kube-system delete pod`.

6. После обхода всех нод — `kubeadm-config` (`ClusterConfiguration`), чтобы
   настройка воспроизводилась на новой ноде: `apiServer.extraArgs` (те же 6
   аргументов, значения строками) и `apiServer.extraVolumes` (три `hostPath`).

> **Ограничение:** при старте apiserver тянет discovery IdP по
> `https://sso.homelab.rupreht.ru` (в LAN резолвится в `.214`). Если перезапускаемая нода — та, где живёт под
> Keycloak, и она успевает стать `NotReady`, Cilium снимает endpoint → discovery
> может не отвечать и apiserver не инициализирует OIDC. Наблюдалось на `nuc2`
> (восстановилось после возврата readiness и повтора инициализации); надёжнее
> перед раскаткой ноды с подом IdP перевесить под IdP на другую ноду.

## Проверка

```bash
# 3.3–3.5: тенант, квоты, дефолты LimitRange, PSA, идемпотентность
kubectl -n dev-alice get rolebinding,resourcequota,limitrange
kubectl -n dev-alice get resourcequota tenant-quota -o yaml
kubectl get ns dev-alice -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}{"\n"}'
kubectl --kubeconfig <админский> apply -f <пример манифеста выше>
kubectl -n dev-alice get pod demo -o jsonpath='{.spec.containers[0].resources}{"\n"}'
k8s/access/tenant.sh alice   # повторно: всё «unchanged», поды не перезапускаются
```

Ожидаемо: `rolebinding/dev-edit` (ClusterRole/edit), две ResourceQuota,
`limitrange/tenant-limits`; метка `pod-security.../enforce` → `restricted`;
пример пода в `Running`, ресурсы — `requests 100m/256Mi`, `limits 500m/512Mi`;
привилегированный под — `Forbidden: ... violates PodSecurity
"restricted:latest"`; повторный `tenant.sh` не меняет состояние (под жив с
тем же uid и startTime, рестартов 0).

Факт 15.12.2026: всё перечисленное подтверждено на `dev-alice` и `dev-bob`
(под без ресурсов получил `{"limits":{"cpu":"500m","memory":"512Mi"},
"requests":{"cpu":"100m","memory":"256Mi"}}`; высокий приоритет отклонён
ещë и ValidatingAdmissionPolicy `restrict-high-priority`; тестовый под
удалён после проверки).

Факт 15.12.2026 (4.1–4.7, сценарии 1 и 2): все три ноды — `--authentication-config`
и аргументы аудита (проверено `crictl inspect` на каждой ноде; `kubeadm-config`
обновлён); с токеном `alice` (authorization code + PKCE): `whoami` →
`username: oidc:alice`, `groups: [k8s-dev-alice, system:authenticated]`;
`can-i create pods -n dev-alice` → `yes`; `can-i get pods -n dev-bob` → `no`;
`get pods -n dev-bob` → `Forbidden`; `can-i list nodes` → `no`; `bob` без группы
`k8s-dev-bob` → `Forbidden` (после возврата в группу — `groups: ['k8s-dev-bob']`);
администратор из `k8s-admins` → `can-i create namespaces` = `yes`; break-glass
(`kubernetes-admin`) работает; токен master-реалма (чужой issuer/audience) и
мусорный токен → `Unauthorized`.

## Аудит

Аудит API-сервера — уровень `Metadata` (k8s/access/audit-policy.yaml) в файл на
каждой control-plane ноде:

- путь: `/var/log/kubernetes/audit/audit.log` (тома: `/var/log/kubernetes/audit`,
  `/etc/kubernetes/audit`, `/etc/kubernetes/oidc` в `kube-apiserver.yaml`);
- ротация: `--audit-log-maxsize=100` (100 MiB), `--audit-log-maxbackup=10`,
  `--audit-log-maxage=30` — не более 11 файлов (`audit.log*`);
- в лог не попадают тела запросов и данные Secret'ов (`requestObject` = 0,
  уровень Metadata);
- запрос обслуживает та нода, куда его привёл VIP, — смотреть надо на той ноде,
  чей apiserver обработал запрос (или пройтись по всем трём).

Как искать:

```bash
# события пользователя (username в логе — с префиксом oidc:)
sudo grep '"username":"oidc:alice"' /var/log/kubernetes/audit/audit.log | tail -1 | jq .

# все обращения alice к pods в её namespace
sudo grep '"username":"oidc:alice"' /var/log/kubernetes/audit/audit.log \
  | jq -c 'select(.objectRef.resource=="pods" and .objectRef.namespace=="dev-alice")
    | {time, verb, code: .responseStatus.code, uri: .requestURI}'

# кто создал/удалил объект (факт и имя, без содержимого)
sudo grep '"resource":"secrets"' /var/log/kubernetes/audit/audit.log \
  | jq -c 'select(.verb=="create") | {user: .user.username, name: .objectRef.name, ns: .objectRef.namespace}'

# число файлов (ротация): должно быть ≤ 11
sudo ls -1 /var/log/kubernetes/audit/audit.log* | wc -l
```

Факт 15.12.2026 (5.2–5.3): на всех трёх нодах `grep -c 'oidc:alice'` > 0
(3 / 2 / 23), `grep -c 'requestObject'` = 0; запись alice о `pods` в
`dev-alice` — `verb: list`, `resource: pods`, `namespace: dev-alice`,
`responseStatus.code: 200`; создание Secret `audit-demo` в `dev-alice`
зафиксировано (`verb: create`, `user: oidc:alice`, `name: audit-demo`, `code: 201`)
без `requestObject` и без значения Secret (поиск значения → 0); аргументы
ротации на каждой ноде — `maxsize=100`, `maxbackup=10`, `maxage=30`; файлов
`audit.log*` — 1 (≤ 11; ротация срабатывает при достижении 100 MiB).

## Диагностика

| Симптом | Причина | Что делать |
| --- | --- | --- |
| `Unauthorized` при входе по OIDC | истёк access token (5 минут) / чужой audience / токен не от настроенного issuer / сервер IdP недоступен | повторить команду (kubelogin обновит токен по сессии IdP до 10 ч); проверить `curl https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration` → `200` с ноды; в логах apiserver — `oidc`/`authentication` |
| `Forbidden: User "oidc:alice" cannot ...` в своём namespace | нет группы `k8s-dev-<логин>` в токене | проверить членство в группе в консоли IdP (Users → группы), затем повторить вход; проверить `kubectl auth whoami -o yaml` — в `groups` должна быть `k8s-dev-<логин>` без префикса |
| `Forbidden` в чужом namespace | так и задумано: `edit` только в `dev-<логин>` | другой namespace — только через администратора |
| `ошибка сертификата` / `x509` до IdP | не доверяется `homelab-ca` (ноутбук/нода) или истёк серверный сертификат IdP | доверие CA — `k8s/keycloak/README.md`; перевыпуск — `tls/issue-cert.sh` + Secret `keycloak-tls` + рестарт пода IdP; до этого — break-glass |
| `ImagePullBackOff` в `dev-alice` | образа нет в закрытом контуре (нет в `images/common/images.list`/офлайн-наборе/registry) или образ не по PSA `restricted` | использовать образ из `images.list` или залить в приватный registry `192.168.88.210:5000`; проверить `imagePullPolicy: IfNotPresent` и тег без `latest` |
| `Error from server: ... is forbidden: violates PodSecurity` | манифест не соответствует `restricted` | пример и требования — «Манифест разработчика (PSA restricted)» выше |
| `Error from server: ... exceeded quota` | исчерпана ResourceQuota / запрет `high-priority` | проверить `kubectl -n dev-<логин> get resourcequota`; `high-priority` в тенанте запрещён |
| браузер не открывает `https://sso.homelab.lan` | DNS не резолвит `sso.homelab.lan` → `192.168.88.211` | DNS MikroTik `192.168.88.1` либо `/etc/hosts` на ноутбуке |
| Порты 8080/9000 `keycloak-http` | внутренние (9000 — health/metrics, 80 — HTTP) | разработчику нужен только `https://sso.homelab.lan` (443) |

## Удаление

```bash
# тенант разработчика (вместе с квотами, RoleBinding и подами)
kubectl delete namespace dev-<логин> --ignore-not-found
# администраторская привязка
kubectl delete clusterrolebinding k8s-admins --ignore-not-found
```

Откат конфигурации API-сервера (OIDC и аудит) — возврат
`/etc/kubernetes/manifests/kube-apiserver.yaml` из копии на каждой ноде и
восстановление `kubeadm-config`, см. `design.md` («Откат»).

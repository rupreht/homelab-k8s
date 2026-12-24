# Design

## Context

См. proposal.md — Why. Состояние на 24.12.2026:

- Кластер: cert-manager v1.21.3 в ns `cert-manager` (3 пода Running), CRD
  `ClusterIssuer`/`Certificate` установлены; `ClusterIssuer`'ов нет (удалены
  23.12.2026 change `retire-public-gateway`). Secret'ы cert-manager'а живы:
  `cloudflare-api-token` (ключ `api-token`, зона `rupreht.ru` в Cloudflare,
  NS `renan/ziggy.ns.cloudflare.com`) и ACME-ключи
  `letsencrypt-prod-account-key` / `letsencrypt-staging-account-key`.
- raspisatr: Gateway `raspisatr-gateway` в ns `gateway-system` (LB-IP
  `192.168.88.214`, listener `https-raspisatr`, `hostname:
  raspisatr.homelab.rupreht.ru`, `certificateRefs: Secret raspisatr-tls`),
  Argo CD Application `raspisatr` (путь `k8s/raspisatr`, destination
  `dev-raspisatr`, синк ручной). AppProject `homelab` разрешает
  `cert-manager.io/ClusterIssuer` в clusterResourceWhitelist и ns
  `gateway-system` в destinations.
- Secret `gateway-system/raspisatr-tls` создан руками из сертификата
  `homelab-ca` (`k8s/raspisatr/tls/issue-cert.sh`, ключи в `~/.homelab-ca`,
  вне git).
- DNS: LAN — MikroTik отдаёт `raspisatr.homelab.rupreht.ru → 192.168.88.214`
  (`mikrotik/dns-static-raspisatr.rsc`); публично в Cloudflare есть A
  `raspisatr.homelab.rupreht.ru → 92.54.127.201` (не proxied), зона
  `rupreht.ru` обслуживается Cloudflare. WAN-порт 443 на MikroTik закрыт.

## Goals / Non-Goals

**Goals:**

- действующий сертификат Let's Encrypt (prod) на `raspisatr.homelab.rupreht.ru`,
  доверенный браузерами без установки `homelab-ca`;
- автоматическое продление (cert-manager, renew до истечения);
- воспроизводимость через git (манифесты в `k8s/raspisatr`, синк Argo CD) и
  отсутствие секретов в git;
- публичный вход в кластер не открывается.

**Non-Goals:**

- HTTP-01/публичный ingress для ACME, правки MikroTik;
- staging-issuer, перевод остальных сервисов на Let's Encrypt;
- изменение приложения raspisatr или его Gateway/HTTPRoute.

## Decisions

### D1. Выпуск через DNS-01 + Cloudflare (единственный рабочий способ)

HTTP-01 недоступен: WAN-порт 443 закрыт, а LAN-адрес `192.168.88.214`
недостижим для валидаторов Let's Encrypt. DNS-01 требует только временную TXT
`_acme-challenge.raspisatr.homelab.rupreht.ru` в публичной зоне `rupreht.ru`
(Cloudflare), которую создаёт/удаляет solver cert-manager'а по API-токену из
существующего Secret'а `cert-manager/cloudflare-api-token` (ключ `api-token`).
Публичная A-запись для DNS-01 не нужна и не меняется.

Состав `ClusterIssuer` (cluster-scoped, имя `letsencrypt-prod`):

- `spec.acme.server: https://acme-v02.api.letsencrypt.org/directory`;
- `spec.acme.email: git@rupreht.ru`;
- `spec.acme.privateKeySecretRef.name: letsencrypt-prod-account-key` (ключ
  аккаунта уже в ns `cert-manager` — переиспользуется, новый аккаунт LE не
  регистрируется);
- solver `dns01.cloudflare.apiTokenSecretRef`: Secret `cloudflare-api-token`,
  ключ `api-token` (namespace Secret'а — `cert-manager`, т.к. `ClusterIssuer`
  читает solver-секреты в ns cert-manager'а).

Требование к токену: `Zone (rupreht.ru) → DNS → Edit` (проверено чтением зоны
через API; запись TXT solver проверит при первом выпуске — если прав нет,
`Certificate` уйдёт в `Ready=False` с ошибкой Cloudflare в `describe`).

### D2. Объекты в git: `k8s/raspisatr/tls/letsencrypt.yaml`

Один файл с двумя объектами (оба — в ресурсах `kustomization.yaml`):

- `ClusterIssuer letsencrypt-prod` (кластерный, Argo CD — через
  `clusterResourceWhitelist`);
- `Certificate raspisatr-tls` в ns `gateway-system`:
  `secretName: raspisatr-tls`, `dnsNames: [raspisatr.homelab.rupreht.ru]`,
  `issuerRef: {name: letsencrypt-prod, kind: ClusterIssuer}`,
  `duration: 2160h` (90 дней, как у LE), `renewBefore: 720h` (30 дней).

Gateway `gateway.yaml` не меняется: listener уже ссылается на Secret
`raspisatr-tls` в `gateway-system`. Certificate создаётся в `gateway-system`,
поэтому cert-manager пишет Secret прямо туда (cross-namespace Certificate не
нужен). Namespace `gateway-system` — вне тенантной квоты `dev-raspisatr`,
ресурсы Certificate/Secret квотой не ограничены.

Альтернатива — `Certificate` в `dev-raspisatr` + синхронизация Secret'а в
`gateway-system`: отклонена, лишний движок синхронизации без выгоды.

### D3. Переход Secret'а `gateway-system/raspisatr-tls`

`Certificate` с тем же `secretName` перезапишет ручной Secret `homelab-ca`
после успешного выпуска (сертификат в Secret'е должен иметь корректный
`tls.crt`/`tls.key` и цепочку — cert-manager кладёт `ca.crt`/цепочку сам).
Cilium Gateway перечитывает Secret без рестарта пода. Прежние файлы
`~/.homelab-ca/raspisatr/tls.crt|key` остаются вне git как fallback: откат —
удалить `Certificate`/`ClusterIssuer` и вернуть Secret командой из README
(`kubectl create secret tls ... --dry-run=client -o yaml | kubectl apply -f -`).
`issue-cert.sh` остаётся в репозитории с пометкой «fallback/аварийный».

Риск: при первом выпуске (до Ready) Gateway продолжает отдавать старый
homelab-ca-сертификат; окна недоступности нет. Если LE-выпуск не удался —
Secret не перезаписывается, откат не требуется.

### D4. Спека и документация

- Дельта `network/public-ingress`:
  - MODIFIED «Объекты публичного входа Keycloak удалены»: сценарий проверки
    `kubectl get clusterissuer` ожидает только `letsencrypt-prod` (DNS-01 для
    raspisatr), а не пустой вывод; остальные объекты public-gateway по-прежнему
    отсутствуют;
  - ADDED «Сертификат Let's Encrypt для raspisatr»: Certificate `raspisatr-tls`
    `Ready=True`, issuer сертификата в `openssl s_client` — Let's Encrypt, SAN
    `raspisatr.homelab.rupreht.ru`, продление cert-manager'ом, WAN-порты не
    открыты.
- `k8s/raspisatr/README.md`: таблица файлов (`tls/letsencrypt.yaml`), шаг 6
  бутстрапа — сертификат через cert-manager (применение манифеста, ожидание
  `Ready=True`, проверка issuer), fallback `issue-cert.sh` отдельным абзацем;
  в «Проверке» — `openssl s_client` без `-k`/`-CAfile`.
- `docs/plan.md`: строка IP-плана про `.214`/raspisatr с пометкой LE DNS-01;
  `docs/versions.md`: запись 24.12.2026 о сертификате (issuer, SAN, команды).
- Спека обновляется при архивации change (openspec archive).

## Порядок применения и откат

1. Создать ветку, артефакты change, манифест и правки README/docs; `kustomize
   build k8s/raspisatr` рендерится без ошибок; PR/мерж в `main`.
2. Применить `k8s/raspisatr/tls/letsencrypt.yaml` (или `argocd app sync
   raspisatr`): `kubectl apply -f k8s/raspisatr/tls/letsencrypt.yaml`.
3. Дождаться выпуска:
   `kubectl -n gateway-system wait certificate/raspisatr-tls --for=condition=Ready --timeout=5m`;
   `kubectl -n gateway-system describe certificate raspisatr-tls` (события
   ACME/Cloudflare); `kubectl -n cert-manager get challenges,orders`.
4. Проверить TLS: `echo | openssl s_client -connect 192.168.88.214:443
   -servername raspisatr.homelab.rupreht.ru 2>/dev/null | openssl x509 -noout
   -subject -issuer -dates -ext subjectAltName` → issuer `Let's Encrypt`,
   `notAfter` ≈ +90 дней; `curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n'
   --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214
   https://raspisatr.homelab.rupreht.ru/` → `200`/`302` и `ssl_verify_result=0`
   (без `-k`).
5. Проверить, что WAN-правил не появилось и `_acme-challenge`-TXT удалён
   (`dig +short @1.1.1.1 TXT _acme-challenge.raspisatr.homelab.rupreht.ru` →
   пусто), обновить docs, закрыть tasks, `openspec validate --all --strict`,
   архивировать change, коммит в ветку.

Откат: `kubectl delete certificate raspisatr-tls -n gateway-system` и
`kubectl delete clusterissuer letsencrypt-prod`; вернуть homelab-ca-сертификат в
Secret командой из README (`kubectl -n gateway-system create secret tls
raspisatr-tls --cert=... --key=... --dry-run=client -o yaml | kubectl apply -f -`).
Остаётся: Secret `raspisatr-tls` (homelab-ca) и ACME-ключи в `cert-manager`
(не удаляются); git-откат — revert коммита (манифест и дельта-спека).

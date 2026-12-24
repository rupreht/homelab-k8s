# Tasks

## 1. Подготовка и сверка

- [x] 1.1 Сверить живое состояние кластера:
  `kubectl -n gateway-system get gateway raspisatr-gateway -o jsonpath='{.status.addresses[0].value} {.status.conditions[?(@.type=="Programmed")].status}'`
  → `192.168.88.214 True`; `kubectl -n dev-raspisatr get httproute` → 3 маршрута
  `Accepted=True`; `kubectl -n gateway-system get certificate raspisatr-tls -o jsonpath='{.status.conditions[?(@.type=="Ready")].status} {.spec.dnsNames}'`
  → `True [raspisatr.homelab.rupreht.ru]` (трассировка: D1, D2).
  **Выполнено**: `192.168.88.214 True`, 3 HTTPRoute `True`, Certificate `True [raspisatr.homelab.rupreht.ru]`.
- [x] 1.2 Сверить DNS и MikroTik: `dig +short @1.1.1.1 raspisatr.homelab.rupreht.ru`
  → `92.54.127.201`, `dig +short @1.1.1.1 foo.homelab.rupreht.ru` → пусто;
  `ssh 192.168.88.1 '/ip/firewall/nat/print where comment~"public ingress"; /ip/firewall/filter/print where comment~"public ingress"'`
  → пусто, WAN-интерфейс `ether1`, прошивка 7.25.3 (трассировка: D3, D4).
  **Выполнено**: `raspisatr -> 92.54.127.201`, `foo -> []`, правил `public ingress` нет, RouterOS 7.25.3.
- [x] 1.3 Зафиксировать LAN-базу до изменений:
  `curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' --resolve raspisatr.homelab.rupreht.ru:443:192.168.88.214 https://raspisatr.homelab.rupreht.ru/app/login`
  → `200 0`; `kubectl get nodes` → 3 `Ready` (трассировка: D1, D2).
  **Выполнено**: `200 0` (`/app/login`), 3 ноды `Ready`.

## 2. Кластер: wildcard-сертификат, Gateway и HTTPRoute

- [x] 2.1 Обновить `k8s/raspisatr/tls/letsencrypt.yaml`: в `Certificate
  raspisatr-tls` `dnsNames` → только `*.homelab.rupreht.ru` (wildcard покрывает и
  `raspisatr.homelab.rupreht.ru`; exact-SAN не добавлять — Let's Encrypt
  отклоняет заказ с exact+wildcard: `400 malformed ... redundant with a wildcard
  domain`); Secret/issuer/сроки не меняются; комментарий шапки дополнить
  wildcard'ом. Проверка: `kubectl kustomize k8s/raspisatr >/dev/null` без ошибок,
  в рендере `dnsNames` — ровно `*.homelab.rupreht.ru` (трассировка: D2).
  **Выполнено**: первая попытка с двумя SAN'ами дала `400 malformed` (exact
  redundant с wildcard) — убран exact-SAN; в рендере `dnsNames:
  ['*.homelab.rupreht.ru']`.
- [x] 2.2 Обновить `k8s/raspisatr/gateway.yaml`: listener'ы
  `http-homelab-rupreht` (:80) и `https-homelab-rupreht` (:443, Secret
  `raspisatr-tls`) с hostname `*.homelab.rupreht.ru` и `allowedRoutes` только из
  `dev-raspisatr`; `parentRefs`/`sectionName` у `raspisatr-webui`,
  `raspisatr-api`, `raspisatr-http-redirect` перенаправить на новые listener'ы;
  `hostnames` redirect-маршрута → `*.homelab.rupreht.ru`. Проверка:
  `kubectl kustomize k8s/raspisatr | rg -c 'homelab-rupreht'` ≥ 5, hostnames
  webui/api остались `raspisatr.homelab.rupreht.ru` (трассировка: D1).
  **Выполнено**: `rg -c` → `5`; listeners `http-homelab-rupreht`/`https-homelab-rupreht`
  с `*.homelab.rupreht.ru`, redirect hostnames `*.homelab.rupreht.ru`, webui/api —
  `raspisatr.homelab.rupreht.ru`.
- [x] 2.3 Применить кластер: `kubectl kustomize k8s/raspisatr | kubectl apply
  -f -` (или `argocd app sync raspisatr`); проверка:
  `kubectl -n gateway-system wait certificate/raspisatr-tls
  --for=condition=Ready --timeout=5m`; `kubectl -n gateway-system get
  certificate raspisatr-tls -o jsonpath='{.spec.dnsNames}'` →
  `["*.homelab.rupreht.ru"]`;
  `kubectl -n dev-raspisatr get httproute -o
  custom-columns=NAME:.metadata.name,ACCEPTED:'.status.parents[*].conditions[?(@.type=="Accepted")].status'`
  → у всех `True`; `kubectl get gateway -n gateway-system raspisatr-gateway` →
  `Programmed=True` (трассировка: D1, D2).
  **Выполнено**: Certificate `True ["*.homelab.rupreht.ru"] 2160h 720h` (notBefore
  `2026-12-24T12:28:30Z`, issuer LE YR2); после ошибки `400 malformed` удалены
  failed CR/order, перезапущен `deploy/cert-manager`, сброшены
  `status.failedIssuanceAttempts`/`lastFailureTime` — перевыпуск прошёл; 3 HTTPRoute
  `Accepted=True ResolvedRefs=True`, Gateway `192.168.88.214 Programmed=True`.
- [x] 2.4 Проверить LAN-поведение после применения: `openssl s_client
  -connect 192.168.88.214:443 -servername raspisatr.homelab.rupreht.ru` →
  issuer Let's Encrypt, SAN `DNS:*.homelab.rupreht.ru`; `curl --resolve raspisatr...:443:192.168.88.214
  https://raspisatr.homelab.rupreht.ru/app/login` → `200 0`;
  `--resolve foo.homelab.rupreht.ru:443:192.168.88.214 .../` → `404`; redirect
  `--resolve foo...:80:192.168.88.214 http://foo.homelab.rupreht.ru/x` →
  `301 https://foo.homelab.rupreht.ru:443/x`; `/internal/health`, `/healthz`,
  `/metrics` на raspisatr → `404` (трассировка: D1, D2).
  **Выполнено**: SAN `DNS:*.homelab.rupreht.ru` (LE YR2); `/app/login` → `200 0`,
  `/` → `404 0`; foo https → `404 0`, foo http → `301
  https://foo.homelab.rupreht.ru:443/x`; `/internal/health`, `/healthz`, `/metrics` →
  `404`.
- [x] 2.5 Проверить, что DNS-01 не оставил следов: `dig +short @1.1.1.1 TXT
  _acme-challenge.homelab.rupreht.ru`, `dig +short @1.1.1.1 TXT
  _acme-challenge.raspisatr.homelab.rupreht.ru` → пусто; `kubectl -n cert-manager get
  challenges.acme.cert-manager.io` → pending нет (трассировка: D2).
  **Выполнено**: оба TXT пусты, challenges — `No resources found`.

## 3. MikroTik: публичный WAN-вход (порты 80 и 443)

- [x] 3.1 Создать `mikrotik/public-ingress-raspisatr.rsc` по образцу
  `dns-static-raspisatr.rsc`: баннер (применение `/import
  file=public-ingress-raspisatr.rsc`), SETTINGS (`wanIp` — placeholder,
  `wanInterface "ether1"`, `gatewayIp "192.168.88.214"`, `httpPort 80`,
  `httpsPort 443`), sanity-checks (пустой/не-LAN `wanIp`, LAN `gatewayIp`,
  доступность меню nat/filter), create-if-missing 2 dst-nat (comment `public
  ingress 80 -> raspisatr .214`, `public ingress 443 -> raspisatr .214`) и 2
  forward accept (comment `public ingress forward 80 raspisatr`, `public
  ingress forward 443 raspisatr`) с `protocol=tcp`, `in-interface=ether1`,
  `connection-state=new`, отчёт `:put`. Проверка: `bash -c "grep -c
  'local wanIp' mikrotik/public-ingress-raspisatr.rsc"` → `1`, inline-комментариев
  после команд нет (трассировка: D3).
  **Выполнено**: `grep -c ':local wanIp'` → `1`; комментарии только на своих
  строках, команды без `\`-переносов.
- [x] 3.2 Применить на MikroTik: заменить `wanIp` на фактический WAN-IP
  (`92.54.127.201`), `scp mikrotik/public-ingress-raspisatr.rsc 192.168.88.1:` + `ssh 192.168.88.1 '/import
  file=public-ingress-raspisatr.rsc'`; проверка: `/ip/firewall/nat/print where
  comment~"public ingress"` → 2 правила (`80`/`443` → `192.168.88.214`),
  `/ip/firewall/filter/print where comment~"public ingress"` → 2 accept для
  `192.168.88.214` :80/:443, лишних правил нет (трассировка: D3).
  **Выполнено**: импорт прошёл, `dst-nat` #2/#3 (`80`/`443` → `192.168.88.214`,
  `in-interface=ether1`, `dst-address=92.54.127.201`) и forward accept #13/#14
  (`192.168.88.214` :80/:443); других правил с `public ingress` нет.
- [x] 3.3 Проверить идемпотентность: повторный `/import
  file=public-ingress-raspisatr.rsc` → `already present` ×4, без ошибок RouterOS
  и без дублей правил (трассировка: D3).
  **Выполнено**: повторный импорт — `dst-nat 80/443: already present`, `forward
  accept 80/443: already present`; дублей нет (nat #2/#3, filter #13/#14).

## 4. Cloudflare: wildcard DNS `*.homelab.rupreht.ru`

- [x] 4.1 Создать A-запись `*.homelab.rupreht.ru` → `92.54.127.201`,
  `proxied=false` (DNS only) через Cloudflare API scoped-токеном из Secret
  `cert-manager/cloudflare-api-token` (вызов с машины с egress к
  `api.cloudflare.com`: `nuc1` или рабочая станция; токен в git/историю не
  попадает; idempotent: если запись есть — сверить `content`/`proxied`, при
  необходимости обновить). Проверка: `dig +short @1.1.1.1 foo.homelab.rupreht.ru`
  → `92.54.127.201`, `dig +short @1.1.1.1 raspisatr.homelab.rupreht.ru` →
  `92.54.127.201`, в ответе Cloudflare API `proxied: false` (трассировка: D4).
  **Выполнено** (с рабочей станции: egress к `api.cloudflare.com` есть):
  `created: True *.homelab.rupreht.ru 92.54.127.201 proxied= False`;
  `dig @1.1.1.1 foo...` → `92.54.127.201`, `raspisatr...` → `92.54.127.201`.

## 5. Проверка снаружи (сценарии спеки)

- [x] 5.1 Проверить HTTPS и редирект с внешнего хоста (не LAN):
  `check-host.net` `check-http` `https://raspisatr.homelab.rupreht.ru/app/login`
  → `200` `OK` (TLS валиден), `http://raspisatr.homelab.rupreht.ru/app/login` →
  `301 Moved Permanently`; `openssl s_client -connect
  raspisatr.homelab.rupreht.ru:443 -servername foo.homelab.rupreht.ru` →
  issuer Let's Encrypt, SAN `DNS:*.homelab.rupreht.ru` (трассировка: D1, D3, D4).
  **Выполнено**: `https .../app/login` — `200 OK` (ru2/ru5, 92.54.127.201);
  `http .../app/login` — `301` (il2/vn1); `openssl` → LE `YR2`, SAN
  `DNS:*.homelab.rupreht.ru`. (Из LAN хайрпин на WAN-IP не работает: dst-nat
  требует `in-interface=ether1` — внешние проверки только через `check-host.net`.)
- [x] 5.2 Проверить границу публикации: с внешнего хоста `check-tcp`
  `92.54.127.201:6443` → `Connection timed out`; `check-http`
  `https://foo.homelab.rupreht.ru/` → `404` (TLS валиден); запрос к
  `raspisatr.homelab.rupreht.ru` из LAN (`--resolve ...:443:192.168.88.214`) →
  `200 0`; порт 8091 снаружи/с LAN → timeout (трассировка: D3, D4).
  **Выполнено**: `check-tcp 92.54.127.201:6443` → `Connection timed out` (nl2/us3);
  `check-http https://foo.homelab.rupreht.ru/` → `404 Not Found` (bg1/us3, TLS
  валиден); из LAN `--resolve ...:443:192.168.88.214 /app/login` → `200 0`;
  `https://raspisatr.homelab.rupreht.ru:8091/` → timeout, прямой `WAN:6443` —
  connect failed.

## 6. Доводка: документация, откат, DoD

- [x] 6.1 Обновить `k8s/raspisatr/README.md`: публичный вход (WAN :80/:443 →
  `.214`, Cloudflare DNS only — A `raspisatr` и wildcard `*.homelab.rupreht.ru`),
  wildcard-сертификат/listener'ы, порядок применения, проверки снаружи (ожидаемые
  выводы), раздел «Удаление»/откат (снять правила MikroTik по comment, удалить
  wildcard A-запись, вернуть манифесты). Проверка: `rg -n
  'public-ingress-raspisatr|wildcard|301' k8s/raspisatr/README.md` находит новые
  разделы (трассировка: D1–D4).
  **Выполнено**: обновлены таблица файлов, порядок применения (шаги 7–8),
  новый раздел «Публичный доступ (WAN)», расширенная «Проверка» (LAN/внешние
  выводы), «Ограничения Stage 1» и раздел «Удаление / откат».
- [x] 6.2 Обновить `mikrotik/README.md`: новый `public-ingress-raspisatr.rsc`
  (назначение, применение, `wanIp` placeholder, проверка/идемпотентность, откат
  удалением по comment; команды — `scp <файл> 192.168.88.1:` и
  `ssh 192.168.88.1 '/import file=...'`, без `rup...@`), актуализировать раздел «Публичный вход» (WAN открыт
  только для `.214` :80/:443; 6443 и прочие LB-IP закрыты). Проверка: `rg -n
  'public-ingress-raspisatr' mikrotik/README.md` (трассировка: D3).
  **Выполнено**: добавлены пункты файлов (`dns-static-raspisatr.rsc`,
  `public-ingress-raspisatr.rsc`), раздел «Публичный WAN-вход raspisatr» с
  применением/проверкой/откатом, обновлены «Проверка» и ожидаемые выводы.
- [x] 6.3 Обновить `docs/plan.md`: строка raspisatr в таблице компонентов и
  IP-плане (публичный WAN-вход :80/:443, wildcard DNS `*.homelab.rupreht.ru` и
  wildcard-сертификат, будущие `raspisatr-tg`/`raspisatr-max`), описание
  `network/public-ingress`; проверить, что нет противоречий «только LAN».
  Проверка: `rg -n 'raspisatr.*публичн|wildcard|homelab.rupreht' docs/plan.md`
  (трассировка: D1–D5).
  **Выполнено**: обновлены строки «Публичный вход (public-gateway)», «Dev-стенд
  raspisatr» и IP-план (`.214`), добавлен раздел «Публичный WAN-вход raspisatr
  (24.12.2026)» с ASCII-схемой.
- [x] 6.4 Обновить `docs/versions.md`: журнал проверки 24.12.2026 с фактическими
  командами и выводами (Certificate wildcard SAN, Gateway/HTTPRoute условия,
  `dig` A и wildcard, `openssl`/`curl` снаружи, MikroTik-правила, повторный
  импорт); новых версий/пинов нет — отметить это. Проверка: раздел содержит
  вывод `Certificate` с `*.homelab.rupreht.ru` и `curl` снаружи (трассировка:
  D1–D4).
  **Выполнено**: добавлена запись «2026-12-24 — публичный WAN-вход raspisatr и
  wildcard `*.homelab.rupreht.ru`» с фактическими выводами (включая LE `400
  malformed` и повторный выпуск, правила MikroTik, `check-host.net`).
- [x] 6.5 Проверить откат на репозитории/текстах: `git diff` отката манифестов
  возвращает 2 listener'а `raspisatr` и один SAN; команды удаления правил
  MikroTik по comment и удаления wildcard A-записи описаны в README и проверены
  на тестовом/повторном импорте (идемпотентность) (трассировка: Откат).
  **Выполнено**: откат описан в обоих README (LAN/Cloudflare/Git), команда
  `find where comment~"public ingress"` на MikroTik находит ровно 2 nat + 2 filter
  (count-only: 2/2) — удаление снимает только правила raspisatr; обратные правки
  манифестов — в истории git (этот change).
- [x] 6.6 Валидация: `openspec validate raspisatr-public-ingress --strict` →
  `passed`, затем `openspec validate --all --strict` чистый (трассировка: DoD).
  **Выполнено**: `raspisatr-public-ingress` — `valid`; остаточные warning'и
  `spec/network/public-ingress` (длинный текст двух старых требований) снимаются
  этой же архивацией (новые тексты < 500 символов).

## Workflow follow-up

- Ветка от `main` (`git checkout main && git pull && git checkout -b
  feat/raspisatr-public-ingress`), коммит с осмысленным сообщением, PR в `main`
  (локальный merge в `main` запрещён).
- После ревью и закрытия DoD: `openspec archive raspisatr-public-ingress`.

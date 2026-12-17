# Tasks

## 1. Подготовка

- [x] 1.1 Зафиксировать исходное состояние (факты 17.12.2026): VIP `192.168.88.2`
      держит лидер Lease `kube-system/plndr-cp-lock`; SAN сертификата apiserver
      не содержит `kube.homelab.rupreht.ru`; `dig +short kube.homelab.rupreht.ru`
      пуст; на MikroTik есть только правила `public ingress 443 -> gateway .220`
      и `public ingress forward 443`; прошивка RouterOS 7.25.3. **Выполнено**:
      лидер `nuc2`; SAN: `DNS:kubernetes, DNS:kubernetes.default,
      DNS:kubernetes.default.svc, DNS:kubernetes.default.svc.cluster.local,
      DNS:nuc2, IP:10.96.0.1, IP:192.168.88.12, IP:192.168.88.2`; DNS пуст;
      на MikroTik — 1 dst-nat (`public ingress 443 -> gateway .220`) и 1 forward
      accept; `/system/resource/print` → `version: 7.25.3`.
- [x] 1.2 Создать `mikrotik/kube-api-public-ingress.rsc` в стиле
      `public-ingress.rsc`: баннер, `SETTINGS` (`wanIp` — пусто/placeholder,
      `wanInterface=ether1`, `vipIp=192.168.88.2`, `apiPort=6443`), sanity-check
      на пустой `wanIp`/не локальный адрес, create-if-missing правила
      `dst-nat <WAN-IP>:6443 → 192.168.88.2:6443` (comment
      `kube api 6443 -> vip .2`) и `forward accept` (comment
      `kube api forward 6443`), отчёт `:put`. **Выполнено**:
      `grep -c ':local wanIp' mikrotik/kube-api-public-ingress.rsc` → `1`;
      inline-комментариев нет.

## 2. Основа

- [x] 2.1 Создать публичную A-запись `kube.homelab.rupreht.ru` → `92.54.127.201`
      (Cloudflare, `proxied=false`, DNS only) через API scoped-токеном из Secret
      `cert-manager/cloudflare-api-token` (выполнено с ноды `nuc1`: у неё есть
      egress к `api.cloudflare.com`; токен не попал в git/историю). [US4]
      **Выполнено**: `created: True kube.homelab.rupreht.ru 92.54.127.201
      proxied= False`; `dig +short kube.homelab.rupreht.ru` → `92.54.127.201`
      (и через `@1.1.1.1` — тот же адрес).
- [x] 2.2 Идемпотентно добавить `kube.homelab.rupreht.ru` в
      `apiServer.certSANs` `kube-system/kubeadm-config`
      (`data.ClusterConfiguration`), сохранив остальные поля. [US2]
      **Выполнено**: заодно `apiServer.extraArgs` приведён из map-формата к
      списку `name`/`value` (kubeadm v1.36.7 отклонял map:
      `cannot unmarshal object into Go struct field
      APIServer.apiServer.ControlPlaneComponent.extraArgs of type []v1beta4.Arg`);
      повторный `patch` → `patched (no change)`;
      `kubectl -n kube-system get cm kubeadm-config -o jsonpath='{.data.ClusterConfiguration}' | grep -c 'kube.homelab.rupreht.ru'`
      → `1`.
- [x] 2.3 Перегенерировать сертификат kube-apiserver по одной ноде: порядок
      две standby-ноды, лидер VIP — последним (`nuc1 → nuc3 → nuc2` при лидере
      `nuc2`). На каждой ноде: бэкап `/etc/kubernetes/pki/apiserver.{crt,key}` в
      `/tmp`; удалить `apiserver.{crt,key}`; файл `ClusterConfiguration` с
      `certSANs: [kube.homelab.rupreht.ru, <нода>, <IP ноды>]`;
      `sudo kubeadm init phase certs apiserver --config
      /tmp/kubeadm-certsans-<нода>.yaml`; проверка SAN нового сертификата; рестарт
      kube-apiserver (`crictl ps --name kube-apiserver -q | xargs -r sudo crictl
      stop`); проверка `readyz` → `ok`, `kubectl get nodes` → 3 `Ready`. [US2]
      **Выполнено**: `kubeadm certs renew apiserver --config` SAN из конфига НЕ
      добавляет («based on the existing file/certificates»), а
      `init phase certs` не перезаписывает существующий файл — поэтому файл
      удалялся перед генерацией. `nuc1` (`readyz` 200, бэкап в
      `/tmp/apiserver.{crt,key}.bak`), `nuc3` (`readyz` 200, без бэкапа — SAN
      проверены до рестарта), `nuc2` (лидер, `readyz` 200, бэкап в `/tmp`).
      После каждой ноды: 3 ноды `Ready`, `curl -sk https://192.168.88.2:6443/livez`
      → `ok`; Lease остался на `nuc2`. Итог: цикл по `.11`, `.12`, `.13` —
      `openssl s_client` → SAN содержит `DNS:kube.homelab.rupreht.ru`.
- [x] 2.4 Применить `mikrotik/kube-api-public-ingress.rsc` на MikroTik (заполнить
      `wanIp=92.54.127.201` в локальной копии вне git, `scp`, `/import`). [US1]
      **Выполнено**: `Added dst-nat rule WAN:6443 -> 192.168.88.2:6443`,
      `Added forward accept rule WAN -> 192.168.88.2:6443`, `Script file loaded
      and executed successfully`; `/ip/firewall/nat/print detail where
      comment~"kube api"` — правило `dst-address=92.54.127.201 dst-port=6443
      dst-nat to-addresses=192.168.88.2 to-ports=6443`; `/ip/firewall/filter/print
      where comment~"kube api"` — `chain=forward in-interface=ether1
      dst-address=192.168.88.2 dst-port=6443 action=accept`; повторный `/import` →
      `dst-nat rule already present` / `forward rule already present`.

## 3. Сценарии

- [x] 3.1 [US1] Внешний доступ к API: с внешнего хоста (не LAN, проверено с
      `h31.netangels.ru`, публичный IP `91.201.52.209`) `curl -sS --cacert
      <CA кластера> https://kube.homelab.rupreht.ru:6443/livez` → `ok` (`200`);
      TLS проходит против кластерного CA без `-k`. **Выполнено**: `livez` →
      `ok`, `code=200`; анонимный `GET /api` → `403`.
- [x] 3.2 [US1] LAN-доступ не изменился: `curl -sk
      https://192.168.88.2:6443/livez` → `ok`; `kubectl get nodes` → 3 `Ready`;
      SAN через VIP содержит `DNS:kube.homelab.rupreht.ru`; LAN-вход Keycloak
      `curl -sk --resolve sso.homelab.lan:443:192.168.88.211 -o /dev/null -w
      '%{http_code}' https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration`
      → `200`. **Выполнено**: `vip-livez=200`, `nuc1/nuc2/nuc3 Ready`,
      `sso-lan=200`.
- [x] 3.3 [US2] TLS и kubectl по публичному hostname: внешний kubeconfig
      (`server: https://kube.homelab.rupreht.ru:6443`, CA + client cert/key из
      `admin.conf`, в git не коммитился, после проверки удалён) — `kubectl get
      --raw=/version` и `get nodes`. **Выполнено**: с внешнего хоста
      `curl --cacert homelab-ca.crt --cert kube-client.crt --key kube-client.key
      https://kube.homelab.rupreht.ru:6443/api/v1/nodes` → JSON:
      `[('nuc1', ['True']), ('nuc2', ['True']), ('nuc3', ['True'])]` (hostname
      проверен по SAN, без обхода TLS). `kubectl` по публичному hostname из LAN
      не проверяется — MikroTik dst-nat без hairpin-NAT (как и для
      `sso.homelab.rupreht.ru`), проверено с внешнего хоста.
- [x] 3.4 [US3] Аутентификация и аудит: анонимный `GET /api` → `403`; после
      аутентифицированного запроса через публичный hostname на лидере VIP
      (`nuc2`) в `/var/log/kubernetes/audit/audit.log` — запись `verb: list`,
      `requestURI: /api/v1/nodes`, `user: kubernetes-admin`,
      `sourceIPs: ["91.201.52.209"]` (реальный внешний IP); `grep -c
      requestObject` → `0`. **Выполнено**: `anon-api=403`; аудит подтверждён
      (записи `/api/v1/nodes` и анонимного `/api` с внешним IP), `requestObject`
      → `0`.
- [x] 3.5 [US1] Прочие порты/адреса закрыты: с внешнего хоста `curl -m 5
      http://kube.homelab.rupreht.ru/` (80) и `curl -m 5 https://kube.homelab.rupreht.ru:2379/`
      → timeout; `https://kube.homelab.rupreht.ru/` (443) попадает в dst-nat
      публичного Gateway `.220` и обрывается на TLS (listener только
      `sso.homelab.rupreht.ru`) — API по 443 недоступен; публичный Gateway не
      затронут (`sso.homelab.rupreht.ru` discovery → `200`). **Выполнено**:
      port 80 — timeout (код `000`), 2379 — timeout, 443 — `SSL_ERROR_SYSCALL`
      (TLS обрыв на Envoy), `sso` discovery → `200`; на MikroTik правила только
      на `192.168.88.2:6443`.
- [x] 3.6 [US1] Проверка отката и идемпотентности: удалить правила на MikroTik →
      внешний `curl -m 5 https://kube.homelab.rupreht.ru:6443/` → timeout;
      повторный `/import` → доступ вернулся; ещё раз `/import` →
      `already present`. **Выполнено**: после удаления правил с внешнего хоста
      `code=000` (timeout); `/import` → `Added ...`; внешний `livez` → `ok`
      (`200`); повторный `/import` → `already present` / `already present`.

## 4. Доводка

- [x] 4.1 Создать `k8s/kube-api-public-ingress/README.md` по шаблону IaC
      (Файлы, Предварительные требования, Схема, Установка, Проверка с
      фактическим выводом и «Ожидаемо: …», Полезные параметры, Диагностика,
      Удаление); пример внешнего kubeconfig с `server:
      https://kube.homelab.rupreht.ru:6443`, без обхода проверки TLS и без
      секретов (placeholders). [US4] **Выполнено**: `grep -c
      'https://kube.homelab.rupreht.ru:6443' k8s/kube-api-public-ingress/README.md`
      → `7`; `grep -c insecure-skip-tls-verify ...` → `0`.
- [x] 4.2 Обновить `mikrotik/README.md` (новый `.rsc`
      `kube-api-public-ingress.rsc` и раздел применения, прошивка 7.25.3),
      `k8s/kube-vip/README.md` (ссылка на публикацию API), `docs/plan.md`
      (IP-план/схема публичного входа/текущее состояние: внешний API
      `kube.homelab.rupreht.ru:6443`), `docs/versions.md` (RouterOS 7.25.3 —
      фактическая прошивка вместо 7.21.1; новых пинов нет). **Выполнено**:
      `git grep -n 'kube.homelab.rupreht.ru' -- docs k8s mikrotik` → 11+ файлов
      (README, plan, mikrotik); `git grep -n '7.25.3' -- docs/versions.md
      mikrotik/README.md` → 4 совпадения; баннеры остальных `.rsc` обновлены на
      7.25.3.
- [x] 4.3 Идемпотентность/откат зафиксированы в README фактами; `openspec
      validate --all --strict` чистый; все задачи отмечены `[x]`; спека
      синхронизирована и change заархивирован: `openspec archive
      publish-kube-api-public-ingress`. **Выполнено**: `openspec validate
      publish-kube-api-public-ingress --strict` → `is valid`; `openspec archive`
      → спеки `openspec/specs/network/kube-api-public-ingress/spec.md` и
      `openspec/specs/network/public-ingress/spec.md` обновлены, change в
      `openspec/changes/archive/2026-12-17-publish-kube-api-public-ingress/`;
      `openspec validate --all --strict` и `--archived` без ошибок.
- [x] 4.4 Коммит в ветке `feat/publish-kube-api-public-ingress` и push; PR в
      `main` (локальный merge в `main` запрещён). **Выполнено**: коммит
      `feat(kube-api-public-ingress): публикация Kubernetes API на
      kube.homelab.rupreht.ru:6443`; ветка запушена, PR открыт.

## Workflow follow-up

- Оператору: ревью и merge PR (локальный merge в `main` запрещён).
- Опционально (вне области change): allowlist источников WAN на MikroTik
  (`src-address-list` в правилах `kube api ...`), публичный OIDC-issuer для
  `kubelogin` из интернета, исправление дефекта `kube-vip` на `nuc3`.

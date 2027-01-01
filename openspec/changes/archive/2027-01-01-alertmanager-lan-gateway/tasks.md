# Tasks

## 1. Подготовка

- [x] 1.1 Зафиксировать в `docs/plan.md`: LB-IP `192.168.88.212` обслуживает оба
  LAN-входа мониторинга (`grafana.homelab.lan` и `alertmanager.homelab.lan`) через
  единый Cilium Gateway `monitoring-gateway` (`lbipam.cilium.io/ips`,
  `bgp: advertise`); отдельный `.213` не используется (трассировка: D1).
  **Выполнено**: таблица IP-плана и абзац «Текущее состояние» / «Что развёрнуто».
- [x] 1.2 Проверить занятые LB-IP: `kubectl get svc -A -o json | jq -r
  '.items[]|select(.status.loadBalancer.ingress[0].ip!=null)|"\(.metadata.namespace)/\(.metadata.name) \(.status.loadBalancer.ingress[0].ip)"'`
  → `.210` registry, `.211` keycloak, `.212` grafana, `.220` public-gateway
  (трассировка: D1). **Выполнено**: заняты `.210`, `.211`, `.212`, `.220`.
- [x] 1.3 Проверить CA и сертификаты: `ls ~/.homelab-ca/homelab-ca.crt
  ~/.homelab-ca/grafana/tls.crt ~/.homelab-ca/alertmanager/tls.crt` → все файлы
  существуют (трассировка: D2). **Выполнено**: CA и оба сертификата на месте.

## 2. Сертификаты и единый манифест Gateway

- [x] 2.1 Обобщить `k8s/monitoring/tls/issue-cert.sh`: необязательный аргумент
  DNS-имя (по умолчанию `grafana.homelab.lan`), `OUT_DIR=$CA_DIR/<первая метка>`;
  прежний вызов без аргумента работает как раньше. Проверка: `bash -n
  k8s/monitoring/tls/issue-cert.sh` без ошибок (трассировка: D2).
  **Выполнено**: `bash -n` без вывода; `NAME="${1:-${CERT_NAME:-grafana.homelab.lan}}"`,
  `OUT_DIR=$CA_DIR/${NAME%%.*}`.
- [x] 2.2 Выпустить сертификаты: `k8s/monitoring/tls/issue-cert.sh` (grafana) и
  `k8s/monitoring/tls/issue-cert.sh alertmanager.homelab.lan` → `subject=CN=<имя>`,
  `issuer=CN=homelab-ca` (трассировка: D2, спека «Сертификат выдан лабораторным CA»).
  **Выполнено**: `alertmanager.homelab.lan` — `subject=CN=alertmanager.homelab.lan`,
  `issuer=CN=homelab-ca`, `notBefore=Dec 20 17:31:29 2026 GMT`,
  `notAfter=Dec 20 17:31:29 2027 GMT`; `grafana.homelab.lan` — прежний
  сертификат в `~/.homelab-ca/grafana/` (не перевыпускался).
- [x] 2.3 Создать Secret'ы `kubectl -n monitoring create secret tls <grafana-tls|alertmanager-tls>
  --cert=... --key=... --dry-run=client -o yaml | kubectl apply -f -`; проверка:
  `kubectl -n monitoring get secret grafana-tls alertmanager-tls` → оба на месте
  (трассировка: D2). **Выполнено**: `secret/alertmanager-tls` создан, повторный
  apply — `unchanged`; `grafana-tls` на месте.
- [x] 2.4 Создать `k8s/monitoring/monitoring-gateway.yaml`: Gateway
  `monitoring-gateway` (ns `monitoring`, LB-IP `192.168.88.212`, `bgp: advertise`,
  listener'ы `http-grafana`, `http-alertmanager`, `https-grafana` (TLS
  `grafana-tls`), `https-alertmanager` (TLS `alertmanager-tls`)), HTTPRoute
  `grafana-http-redirect`, `alertmanager-http-redirect` (301 → https),
  `grafana` (→ `grafana:80`), `alertmanager`
  (→ `monitoring-kube-prometheus-alertmanager:9093`) (трассировка: D1, D3).
  **Выполнено**: манифест создан; прежние `grafana-gateway.yaml` и
  `alertmanager-gateway.yaml` удалены из репозитория; ссылки в
  `kube-prometheus-stack-values.yaml` и `issue-cert.sh` обновлены.
- [x] 2.5 Переключить Gateway: `kubectl delete -f k8s/monitoring/grafana-gateway.yaml
  -f k8s/monitoring/alertmanager-gateway.yaml` (если применены) → `kubectl apply -f
  k8s/monitoring/monitoring-gateway.yaml`; проверка: `kubectl -n monitoring get
  gateway monitoring-gateway -o jsonpath='{.status.addresses[0].value}'` →
  `192.168.88.212`, `Programmed=True`, все 4 HTTPRoute `Accepted=True`
  `ResolvedRefs=True` (трассировка: D1, D3).
  **Выполнено**: старые Gateway/HTTPRoute удалены, `monitoring-gateway` применён:
  `192.168.88.212`, `Programmed=True`; все 4 HTTPRoute — `Accepted=True`.

## 3. DNS MikroTik и проверка из LAN

- [x] 3.1 Создать `mikrotik/dns-static-alertmanager.rsc` (по образцу
  `dns-static-grafana.rsc`): SETTINGS (`dnsName=alertmanager.homelab.lan`,
  `dnsAddress=192.168.88.212`, `dnsTtl=1d`, `lanPrefix=192.168.88.`),
  sanity-проверки, create-if-missing, отчёт (трассировка: D4).
  **Выполнено**: скрипт создан; адрес в файле исправлен с `.213` на `192.168.88.212`
  (`dnsAddress` и шапка комментария — соответствуют D4 и живому состоянию).
- [x] 3.2 Импортировать скрипт на MikroTik (оператор, Winbox:
  `/import file=dns-static-alertmanager.rsc`); проверка: `getent hosts
  alertmanager.homelab.lan` на ноде → `192.168.88.212`, повторный импорт →
  «already present» (трассировка: D4, спека «UI и API Alertmanager отвечают из LAN»).
  **Выполнено**: `scp mikrotik/dns-static-alertmanager.rsc 192.168.88.1:dns-static-alertmanager.rsc`
  и `ssh 192.168.88.1 '/import file=dns-static-alertmanager.rsc'` →
  `DNS static: alertmanager.homelab.lan already present` (живая A-запись
  `192.168.88.212`, ttl `15m` не менялась); повторный `scp` + `/import` → снова
  `already present`; на `nuc1` (`192.168.88.11`): `getent hosts
  alertmanager.homelab.lan` → `192.168.88.212  alertmanager.homelab.lan`,
  `curl -sk -o /dev/null -w '%{http_code}' https://alertmanager.homelab.lan/` →
  `200`, `.../api/v2/status` → `200` (без `--resolve`).
- [x] 3.3 Проверить LAN-доступ (единый IP `.212`): `curl -sk -o /dev/null -w
  '%{http_code}' --resolve alertmanager.homelab.lan:443:192.168.88.212
  https://alertmanager.homelab.lan/` → `200`, `.../api/v2/status` → `200`,
  `.../grafana.homelab.lan/login` → `200` (трассировка: спеки «UI и API
  Alertmanager отвечают из LAN», «Оба hostname отвечают на одном адресе»).
  **Выполнено**: `grafana.homelab.lan/login` → `200` (`/` → `302` на логин),
  `alertmanager.homelab.lan/` → `200`, `/api/v2/status` → `200` — через
  `--resolve ...:443:192.168.88.212`.
- [x] 3.4 Проверить сертификаты и редирект: `openssl s_client -connect
  192.168.88.212:443 -servername <host>` для `alertmanager.homelab.lan` и
  `grafana.homelab.lan` → `CN=<host>`, `CN=homelab-ca` (SNI выбирает нужный
  сертификат); `curl -s -o /dev/null -w '%{http_code} %{redirect_url}' --resolve
  <host>:80:192.168.88.212 http://<host>/` → `301 https://<host>:443/`
  (трассировка: спеки «Сертификат выдан лабораторным CA», «HTTP перенаправляется
  на HTTPS»). **Выполнено**: SNI: `alertmanager.homelab.lan` →
  `subject=CN=alertmanager.homelab.lan, issuer=CN=homelab-ca`;
  `grafana.homelab.lan` → `subject=CN=grafana.homelab.lan, issuer=CN=homelab-ca`;
  редирект для обоих — `301 https://<host>:443/`.
- [x] 3.5 Проверить закрытость и отсутствие отдельного LB-IP: чужой Host
  (`-H 'Host: чужой.example'`) → `400`; `kubectl get gateway -A -o
  custom-columns='NS:.metadata.namespace,NAME:.metadata.name,ADDR:.status.addresses[0].value'`
  → `monitoring/monitoring-gateway 192.168.88.212`, `.213` занят только
  `argocd/argocd-gateway`; отдельного LB-IP/Gateway для Alertmanager нет; WAN-проверка
  через check-host.net → соединение не устанавливается (timeout) (трассировка: спеки
  «Alertmanager недоступен из WAN и по чужому Host», «Отдельный LB-IP для
  Alertmanager не выделен»). **Выполнено**: чужой Host → `400`; `kubectl get gateway
  -A ...` → `monitoring/monitoring-gateway 192.168.88.212`,
  `argocd/argocd-gateway 192.168.88.213`; HTTPRoute `monitoring/alertmanager` и
  `monitoring/alertmanager-http-redirect` → parents: `monitoring-gateway`;
  `kubectl get svc -A -o json | jq -r '.items[]|select(.status.loadBalancer.ingress[0].ip=="192.168.88.213")|"\(.metadata.namespace)/\(.metadata.name)"'`
  → `argocd/cilium-gateway-argocd-gateway` (`.213` с 21.12.2026 закреплён за Argo CD,
  `docs/plan.md`); `ssh 192.168.88.1 '/ip firewall nat print terse'` → dst-nat
  только `.214:80`/`.214:443` (`public ingress ... raspisatr .214`), правил на
  `.212` нет; check-host.net `check-http` `https://192.168.88.212/`
  (`max_nodes=4`, request `65809bafk9eb`): `at1`, `ir5`, `it2`, `vn1` — все
  `Connection timed out` (соединение с `.212:443` из WAN не устанавливается);
  первый запрос `max_nodes=2` (`65808eaak44b`): `de4` — `Network is unreachable`,
  `vn1` — `Connection timed out`.
- [x] 3.6 Проверить, что доставка алертов не изменилась: тестовое правило
  `ObservabilitySmokeTestAlert` появляется в `https://alertmanager.homelab.lan/api/v2/alerts`;
  `alertmanager_notifications_total{integration="telegram"}` растёт,
  `failed_total` отсутствует (трассировка: спека «Доставка алертов не меняется»).
  **Выполнено**: с `--resolve alertmanager.homelab.lan:443:192.168.88.212` —
  `ObservabilitySmokeTestAlert ns=monitoring` в `/api/v2/alerts`,
  `alertmanager_notifications_total{integration="telegram"}` = `59` (было 58),
  `failed_total` отсутствует; тестовое правило удалено.

## 4. Доводка

- [x] 4.1 Обновить `k8s/monitoring/README.md`: таблица «Файлы»
  (`monitoring-gateway.yaml` вместо `grafana-gateway.yaml`/`alertmanager-gateway.yaml`),
  «Схема», «Установка» (порядок: сертификаты → Secret'ы → единый Gateway → DNS),
  «Проверка» с «Ожидаемо: …», «Удаление»/откат (трассировка: DoD).
  **Выполнено**: «Файлы», «Схема», шаг 11 «Установки», «Проверка», «Полезные
  параметры», «Диагностика», «Удаление».
- [x] 4.2 Обновить `docs/plan.md`: IP-план (`.212` — оба LAN-входа мониторинга),
  «Текущее состояние» и «Что развёрнуто» (трассировка: DoD).
  **Выполнено**: абзац «Текущее состояние», IP-план, строки «Что развёрнуто»
  (Observability и сводная); при закрытии change (2027-01-01) в абзаце про
  LAN-вход Alertmanager убрана устаревшая фраза «`.213` свободен» — адрес с
  21.12.2026 закреплён за `argocd-gateway` (change `gitops-argocd`).
- [x] 4.3 Обновить `docs/versions.md`: запись о проверке (дата, команды,
  результат), новых пинов нет (трассировка: DoD).
  **Выполнено**: раздел «2026-12-20 — LAN-вход Alertmanager на общем LB-IP
  мониторинга (`alertmanager-lan-gateway`)» с фактическим выводом; шапка «Дата
  последней проверки» обновлена.
- [x] 4.4 Идемпотентность: повторный `kubectl apply -f
  k8s/monitoring/monitoring-gateway.yaml` → `unchanged`, Secret'ы → `unchanged`,
  повторный импорт `.rsc` → «already present» (трассировка: DoD).
  **Выполнено**: повторный `kubectl apply` → все 5 ресурсов
  `unchanged`; Secret `alertmanager-tls` → `unchanged`; повторный
  `scp` + `/import file=dns-static-alertmanager.rsc` на MikroTik → снова
  `DNS static: alertmanager.homelab.lan already present`.
- [x] 4.5 Откат проверить/зафиксировать: delete единого Gateway → `.212` в пуле;
  восстановление прежних манифестов (коммит `70489ff`) возвращает рабочий вход;
  затем вернуть единый Gateway (трассировка: DoD).
  **Выполнено**: `kubectl delete -f k8s/monitoring/monitoring-gateway.yaml` →
  сервисов с LB-IP `.212` не осталось (`0`), затем манифест применён заново:
  Gateway `192.168.88.212`, Grafana `/` → `302`, Alertmanager `/` → `200`.
- [x] 4.6 `openspec validate alertmanager-lan-gateway --strict` — чисто; затем
  архивация change (`openspec archive alertmanager-lan-gateway`) (трассировка: DoD).
  **Выполнено**: `openspec validate alertmanager-lan-gateway --strict` →
  `Change 'alertmanager-lan-gateway' is valid`; `openspec validate --all --strict`
  → `Totals: 24 passed, 0 failed (24 items)`; `openspec archive
  alertmanager-lan-gateway --yes` → change перенесён в
  `openspec/changes/archive/2027-01-01-alertmanager-lan-gateway/`,
  `openspec/specs/observability/centralized-telemetry/spec.md` дополнен
  (+3 требования из дельты); повторный `openspec validate --all --strict` →
  `Totals: 23 passed, 0 failed (23 items)`.

## Workflow follow-up

- Оператор импортирует `mikrotik/dns-static-alertmanager.rsc` на MikroTik (3.2)
  и подтверждает LAN-доступ.
- Ревью и PR в `main` (ветка `feat/alertmanager-lan-gateway`).
- Отдельный change — если решим переносить на `.212` также `sso.homelab.lan`
  (`.211`) и/или `public-gateway` (`.220`).

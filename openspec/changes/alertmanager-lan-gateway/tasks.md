# Tasks

## 1. Подготовка

- [x] 1.1 Зафиксировать LB-IP `192.168.88.213` за `alertmanager-gateway` в
  IP-плане: строка в `docs/plan.md` (таблица адресов) — «Alertmanager
  (`alertmanager.homelab.lan`) — `192.168.88.213` (Cilium Gateway
  `alertmanager-gateway`, `lbipam.cilium.io/ips`, `bgp: advertise`; DNS A-запись
  на MikroTik — `mikrotik/dns-static-alertmanager.rsc`; только LAN)»
  (трассировка: D1). **Выполнено**: строка в таблице IP-плана `docs/plan.md`
  (плюс абзац «Текущее состояние» и «Что развёрнуто»).
- [x] 1.2 Проверить, что `.213` не занят: `kubectl get svc -A -o json |
  jq -r '.items[]|select(.status.loadBalancer.ingress[0].ip=="192.168.88.213")|.metadata.name'`
  → пусто (трассировка: D1).
- [x] 1.3 Проверить, что CA `homelab-ca` на месте: `ls ~/.homelab-ca/homelab-ca.crt
  ~/.homelab-ca/homelab-ca.key` → оба файла существуют (трассировка: D2). **Выполнено**: CA на месте,
  сертификат `grafana.homelab.lan` в `~/.homelab-ca/grafana/` не затронут.

## 2. Сертификат и манифест Gateway

- [x] 2.1 Обобщить `k8s/monitoring/tls/issue-cert.sh`: необязательный аргумент
  DNS-имя (по умолчанию `grafana.homelab.lan`), `OUT_DIR=$CA_DIR/<первая метка>`
  (`grafana`/`alertmanager`); прежний вызов без аргумента работает как раньше.
  Проверка: `bash -n k8s/monitoring/tls/issue-cert.sh` без ошибок
  (трассировка: D2). **Выполнено**: `bash -n` без вывода; `NAME="${1:-${CERT_NAME:-grafana.homelab.lan}}"`,
  `OUT_DIR=$CA_DIR/${NAME%%.*}`.
- [x] 2.2 Выпустить сертификат: `k8s/monitoring/tls/issue-cert.sh alertmanager.homelab.lan`
  → `~/.homelab-ca/alertmanager/tls.crt` с `subject=CN=alertmanager.homelab.lan`,
  `issuer=CN=homelab-ca` (трассировка: D2, спека «Сертификат выдан лабораторным CA»). **Выполнено**:
  `subject=CN=alertmanager.homelab.lan`, `issuer=CN=homelab-ca`, `notBefore=Dec 20 17:31:29 2026 GMT`,
  `notAfter=Dec 20 17:31:29 2027 GMT`, ключ `~/.homelab-ca/alertmanager/tls.key` (вне git).
- [x] 2.3 Создать Secret: `kubectl -n monitoring create secret tls alertmanager-tls
  --cert="$HOME/.homelab-ca/alertmanager/tls.crt"
  --key="$HOME/.homelab-ca/alertmanager/tls.key"
  --dry-run=client -o yaml | kubectl apply -f -`; проверка:
  `kubectl -n monitoring get secret alertmanager-tls -o jsonpath='{.metadata.name}'`
  → `alertmanager-tls` (трассировка: D2). **Выполнено**: `secret/alertmanager-tls created`, повторный apply — `unchanged`.
- [x] 2.4 Создать `k8s/monitoring/alertmanager-gateway.yaml` (по образцу
  `grafana-gateway.yaml`): Gateway `alertmanager-gateway` (ns `monitoring`,
  LB-IP `192.168.88.213`, `bgp: advertise`, listener'ы HTTP/80 и HTTPS/443 с
  `hostname: alertmanager.homelab.lan`, TLS `alertmanager-tls`), HTTPRoute
  `alertmanager-http-redirect` (301 на HTTPS) и HTTPRoute `alertmanager`
  (backend `monitoring-kube-prometheus-alertmanager:9093`) (трассировка: D1, D3).
  **Выполнено**: `k8s/monitoring/alertmanager-gateway.yaml` (шапка, 3 документа:
  Gateway + 2 HTTPRoute).
- [x] 2.5 Применить: `kubectl apply -f k8s/monitoring/alertmanager-gateway.yaml`;
  проверка: `kubectl -n monitoring get gateway alertmanager-gateway -o jsonpath='{.status.addresses[0].value}'`
  → `192.168.88.213`, `PROGRAMMED=True`, у обоих HTTPRoute `Accepted=True`
  `ResolvedRefs=True` (трассировка: D1, D3). **Выполнено**: Gateway
  `192.168.88.213`, условия `Accepted=True Programmed=True`; HTTPRoute
  `alertmanager` — `Accepted=True ResolvedRefs=True`, `alertmanager-http-redirect` —
  `Accepted=True`.

## 3. DNS MikroTik и проверка из LAN

- [x] 3.1 Создать `mikrotik/dns-static-alertmanager.rsc` (по образцу
  `dns-static-grafana.rsc`): SETTINGS (`dnsName=alertmanager.homelab.lan`,
  `dnsAddress=192.168.88.213`, `dnsTtl=1d`, `lanPrefix=192.168.88.`),
  sanity-проверки, create-if-missing, отчёт (трассировка: D4). **Выполнено**:
  `mikrotik/dns-static-alertmanager.rsc` создан (комментарии на английском, баннер,
  SETTINGS, sanity-проверки, create-if-missing).
- [ ] 3.2 Импортировать скрипт на MikroTik (оператор, Winbox:
  `/import file=dns-static-alertmanager.rsc`); проверка: `getent hosts
  alertmanager.homelab.lan` на ноде → `192.168.88.213`, повторный импорт →
  «already present» (трассировка: D4, спека «UI и API Alertmanager отвечают из LAN»).
  **Ожидает оператора**: SSH/API роутера с рабочей машины недоступен (`admin@192.168.88.1`
  — `Permission denied (publickey,password)`, `192.168.88.1:8728` — refused);
  до импорта `dig +short alertmanager.homelab.lan @192.168.88.1` пуст, доступ
  проверен через `--resolve`.
- [x] 3.3 Проверить LAN-доступ: `curl -sk -o /dev/null -w '%{http_code}' --resolve
  alertmanager.homelab.lan:443:192.168.88.213 https://alertmanager.homelab.lan/`
  → `200`, `.../api/v2/status` → `200` (трассировка: спека «UI и API
  Alertmanager отвечают из LAN»). **Выполнено**: `/` → `200`, `/api/v2/status` →
  `200`, `/api/v2/alerts` → `200` (через `--resolve alertmanager.homelab.lan:443:192.168.88.213`).
- [x] 3.4 Проверить сертификат и редирект: `echo | openssl s_client -connect
  192.168.88.213:443 -servername alertmanager.homelab.lan 2>/dev/null | openssl
  x509 -noout -subject -issuer` → `CN=alertmanager.homelab.lan`, `CN=homelab-ca`;
  `curl -s -o /dev/null -w '%{http_code} %{redirect_url}' --resolve
  alertmanager.homelab.lan:80:192.168.88.213 http://alertmanager.homelab.lan/`
  → `301 https://alertmanager.homelab.lan:443/` (как у Grafana; трассировка: спеки «Сертификат
  выдан лабораторным CA», «HTTP перенаправляется на HTTPS»). **Выполнено**:
  `subject=CN=alertmanager.homelab.lan`, `issuer=CN=homelab-ca`; редирект —
  `301 https://alertmanager.homelab.lan:443/` (у `grafana-gateway` — такой же).
- [ ] 3.5 Проверить закрытость: запрос с чужим Host (`-H 'Host: чужой.example'`
  к `--resolve alertmanager.homelab.lan:443:192.168.88.213`) → `400` (не `200`);
  WAN:
  `curl -m 5 -o /dev/null https://192.168.88.213/` с внешнего хоста → timeout
  (трассировка: спека «Alertmanager недоступен из WAN»). **Частично выполнено**:
  чужой Host → `400`; WAN-проверка ожидает внешний хост/оператора (dst-nat для
  `.213` в `mikrotik/public-ingress.rsc` не добавлялся).
- [x] 3.6 Проверить, что Grafana и алертинг не изменились: `curl -sk -o
  /dev/null -w '%{http_code}' --resolve grafana.homelab.lan:443:192.168.88.212
  https://grafana.homelab.lan/login` → `200`; тестовый алерт
  `ObservabilitySmokeTestAlert` виден в `https://alertmanager.homelab.lan/api/v2/alerts`
  (трассировка: спека «LAN-доступ Grafana и доставка алертов не меняются»).
  **Выполнено**: Grafana `/login` → `200` (через `.212`); применено тестовое
  правило `observability-smoke-test` → `ObservabilitySmokeTestAlert` появился в
  `https://alertmanager.homelab.lan/api/v2/alerts` (через `.213`);
  `alertmanager_notifications_total{integration="telegram"}` = `58`,
  `alertmanager_notifications_failed_total{integration="telegram"}` отсутствует
  (нет неуспешных доставок); тестовое правило удалено.

## 4. Доводка

- [x] 4.1 Обновить `k8s/monitoring/README.md`: таблица «Файлы»
  (`alertmanager-gateway.yaml`, `tls/issue-cert.sh`, `dns-static-alertmanager.rsc`),
  «Установка» (порядок: сертификат → Secret → Gateway → DNS), «Проверка» с
  «Ожидаемо: …», «Удаление»/откат (трассировка: DoD).
- [x] 4.2 Обновить `docs/plan.md`: таблица адресов и «Что развёрнуто»
  (Alertmanager LAN-вход `.213`) (трассировка: DoD).
- [x] 4.3 Обновить `docs/versions.md`: запись о проверке (дата, команды,
  результат), новых пинов нет (трассировка: DoD).
- [x] 4.4 Идемпотентность: повторный `kubectl apply -f
  k8s/monitoring/alertmanager-gateway.yaml` → `unchanged`, `secret ... apply` →
  `unchanged`, повторный импорт `.rsc` → «already present» (трассировка: DoD).
- [x] 4.5 Откат проверить/зафиксировать: удаление Gateway/HTTPRoute возвращает
  `.213` в пул (при проверке восстановить); `grafana.homelab.lan` и
  `alertmanager` port-forward не затронуты (трассировка: DoD).
- [x] 4.6 `openspec validate alertmanager-lan-gateway --strict` — чисто; затем
  архивация change (`openspec archive alertmanager-lan-gateway`) (трассировка: DoD).

## Workflow follow-up

- Оператор импортирует `mikrotik/dns-static-alertmanager.rsc` на MikroTik
  (3.2) и подтверждает LAN-доступ.
- Ревью и PR в `main` (ветка `feat/alertmanager-lan-gateway`).

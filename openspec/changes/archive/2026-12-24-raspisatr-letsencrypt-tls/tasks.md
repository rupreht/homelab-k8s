# Tasks

## 1. Подготовка

- [x] 1.1 Проверить состояние: `kubectl -n cert-manager get pods,secret`,
  `kubectl get clusterissuer`, `kubectl -n gateway-system get gateway,secret` →
  3 пода Running, Secret'ы `cloudflare-api-token`/`letsencrypt-prod-account-key`
  на месте, `ClusterIssuer`'ов нет, Gateway `raspisatr-gateway` использует Secret
  `raspisatr-tls` (трассировка: D1, D2).
- [x] 1.2 Проверить зону и токен: `dig +short NS rupreht.ru` → Cloudflare;
  чтение зоны `rupreht.ru` API-токеном из Secret'а
  `cert-manager/cloudflare-api-token` → `success: true` (трассировка: D1).

## 2. Манифесты и документация

- [x] 2.1 Создать `k8s/raspisatr/tls/letsencrypt.yaml`: `ClusterIssuer
  letsencrypt-prod` (ACME prod, email `git@rupreht.ru`, ключ аккаунта
  `letsencrypt-prod-account-key`, DNS-01 Cloudflare `cloudflare-api-token`) +
  `Certificate raspisatr-tls` в `gateway-system` (`secretName: raspisatr-tls`,
  `dnsNames: [raspisatr.homelab.rupreht.ru]`, `duration: 2160h`,
  `renewBefore: 720h`) (трассировка: D2).
- [x] 2.2 Добавить `tls/letsencrypt.yaml` в ресурсы
  `k8s/raspisatr/kustomization.yaml`; проверка: `kustomize build k8s/raspisatr`
  рендерит оба объекта без ошибок (трассировка: D2).
- [x] 2.3 Обновить `k8s/raspisatr/README.md`: таблица файлов, шаг 6 бутстрапа
  (LE через cert-manager, ожидание Ready), fallback `issue-cert.sh`, проверка
  `openssl s_client`/`curl` без `-k`; пометить `issue-cert.sh` как fallback
  (трассировка: D3, D4).
- [x] 2.4 Обновить `docs/plan.md` (строка IP-плана `.214`/raspisatr, LE DNS-01)
  и `docs/versions.md` (запись 24.12.2026) (трассировка: D4).

## 3. Применение в кластере

- [x] 3.1 Применить манифест:
  `kubectl apply -f k8s/raspisatr/tls/letsencrypt.yaml`; проверка:
  `kubectl get clusterissuer letsencrypt-prod` → `READY=True` (трассировка: D1).
- [x] 3.2 Дождаться выпуска:
  `kubectl -n gateway-system wait certificate/raspisatr-tls --for=condition=Ready --timeout=5m`;
  при неудаче — `kubectl -n gateway-system describe certificate raspisatr-tls`
  и `kubectl -n cert-manager get challenges,orders` (права токена/ACME)
  (трассировка: D1, D3).
- [x] 3.3 Проверить Secret и TLS:
  `kubectl -n gateway-system get secret raspisatr-tls`,
  `openssl s_client -connect 192.168.88.214:443 -servername raspisatr.homelab.rupreht.ru`
  → issuer `Let's Encrypt`, SAN `raspisatr.homelab.rupreht.ru`, срок ≈ 90 дней;
  `curl` без `-k` → `200`/`302`, `ssl_verify_result=0` (трассировка: спека,
  сценарии 2–3).

## 4. Спека, проверка, git

- [x] 4.1 Проверить, что публичный вход не изменился: `dig +short @1.1.1.1 TXT
  _acme-challenge.raspisatr.homelab.rupreht.ru` → пусто, `kubectl get
  clusterissuer` → только `letsencrypt-prod`, новых WAN-правил на MikroTik нет
  (трассировка: спека, сценарий 4).
- [x] 4.2 Проверить `openspec validate raspisatr-letsencrypt-tls --strict`,
  закрыть tasks, синхронизировать/архивировать change по завершении PR
  (трассировка: D4).

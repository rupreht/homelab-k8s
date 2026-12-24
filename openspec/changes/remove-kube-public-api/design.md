# Design: удаление упоминаний `kube.homelab.rupreht.ru`

## Контекст

Публичный вход в Kubernetes API (`kube.homelab.rupreht.ru:6443`) закрыт
23.12.2026 (change `close-public-ingress`), SAN убран 21.12.2026. Фактическое
состояние проверено 25.12.2026:

- Cloudflare (зона `rupreht.ru`): A-запись `kube.homelab.rupreht.ru`
  **отсутствует** (`GET /zones/{zone}/dns_records?name=kube.homelab.rupreht.ru`
  → `result: []`, `count: 0`). Удаление записи не требуется — её уже нет.
- MikroTik: правил `kube api` нет (проверено 23.12.2026, change
  `close-public-ingress`).
- `kubeadm-config`: `certSANs` без `kube.homelab.rupreht.ru`, с `127.0.0.1`
  (21.12.2026).

Остаются только текстовые упоминания в git: спеки, runbook'и, скрипт миграции
приватной сети и план. Все они устарели и противоречат факту.

## Решение

1. **Capability `network/kube-api-public-ingress` удаляется целиком** — спека
   и каталог `k8s/kube-api-public-ingress/`. Capability описывал публикацию,
   которой больше нет; её единственный живой артефакт (`close-public-ingress.rsc`)
   остаётся в `mikrotik/` и описан в `mikrotik/README.md`.
2. **Спеки правятся минимально**: из `public-ingress` убирается проверка через
   несуществующее имя (сценарий «Остальной WAN закрыт» заменяется на проверку
   `6443` на WAN-IP по IP или просто на «WAN:6443 закрыт дефолтным правилом»);
   из `private-cluster-network` и `k8s-version` убирается требование DNS SAN —
   они должны соответствовать реальному `apiserver.crt` (SAN: LAN IP, приватные
   IP, `127.0.0.1`, DNS `kubernetes*`).
3. **`migrate-node.sh`**: из `--apiserver-cert-extra-sans` и
   `apiserver_cert_ok` убирается `cert_has_dns kube.homelab.rupreht.ru`.
   Иначе скрипт при следующей миграции перегенерирует сертификат с SAN,
   которого нет в `certSANs`, и проверка провалится.
4. **Документация**: в `docs/plan.md` удаляется раздел «Публичный Kubernetes
   API» и строка IP-плана; в `mikrotik/README.md` — упоминания имени в описании
   `close-public-ingress.rsc`; в `k8s/kube-vip/README.md` — сноска про публичный
   вход; в `k8s/private-network/README.md` — строки про SAN.
5. **`docs/versions.md` не правится**: журнал проверок — история; записи о
   закрытии WAN и удалении SAN остаются. Аналогично архив changes.

## Риски

- `migrate-node.sh` — единственное изменение, влияющее на живые ноды при
  следующей миграции; оно только убирает лишний SAN, поведение идемпотентно.
- Удаление capability из `openspec/specs/` — по правилам OpenSpec это
  REMOVED-дельта внутри change (реализуется удалением файла спеки и архивацией
  change позже).

## Проверка

- `rg -n 'kube\.homelab\.rupreht\.ru'` по репозиторию (кроме `docs/versions.md`
  и `openspec/changes/archive/`) → пусто.
- `openspec validate remove-kube-public-api --strict` → valid.
- `bash -n k8s/private-network/migrate-node.sh` → без ошибок.
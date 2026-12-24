# Proposal: удаление публичного входа Kubernetes API (`kube.homelab.rupreht.ru`)

## Why

WAN-доступ к Kubernetes API закрыт 23.12.2026 (change `close-public-ingress`):
правила MikroTik `kube api 6443 -> vip .2` и `kube api forward 6443` удалены,
публичный SAN `kube.homelab.rupreht.ru` убран из `certSANs` и `apiserver.crt`
(21.12.2026), control-plane kubeconfig'и переведены на `127.0.0.1:6443`.
A-запись `kube.homelab.rupreht.ru` в Cloudflare удалена (проверено 25.12.2026
через API зоны — записи нет). Имя `kube.homelab.rupreht.ru` больше нигде не
используется: в кластере нет объектов, ссылающихся на него, а упоминания в
репозитории устарели и противоречат текущему состоянию (спеки требуют
`certSANs` с этим SAN, runbook описывает публикацию, скрипт миграции приватной
сети добавляет DNS SAN, которого больше нет). Оставить их — значит держать в
документации и спеках сущность, которой не существует, и в следующий раз
повторить mistake с сертификатом.

## What Changes

- **Удалён capability** `network/kube-api-public-ingress`: спека
  `openspec/specs/network/kube-api-public-ingress/spec.md` и каталог
  `k8s/kube-api-public-ingress/` (runbook публикации/отката) удалены из git.
- **Спеки обновлены**:
  - `openspec/specs/network/public-ingress/spec.md` — из сценария «Остальной WAN
    закрыт» убран `curl https://kube.homelab.rupreht.ru:6443/livez`
    (имя не резолвится), заменено проверкой 6443 на VIP-имея;
  - `openspec/specs/network/private-cluster-network/spec.md` — из требований к
    SAN apiserver убран `DNS SAN kube.homelab.rupreht.ru`;
  - `openspec/specs/cluster/k8s-version/spec.md` — из требований к `certSANs`
    после апгрейда убран `kube.homelab.rupreht.ru`.
- **Runbook'и/скрипты обновлены**:
  - `k8s/private-network/migrate-node.sh` — из `--apiserver-cert-extra-sans` и
    проверки `apiserver_cert_ok` убран `kube.homelab.rupreht.ru`;
  - `k8s/private-network/README.md`, `k8s/kube-vip/README.md`,
    `mikrotik/README.md` — разделы и строки про `kube.homelab.rupreht.ru`
    удалены (история закрытия WAN сохранена в `docs/versions.md` и архиве
    changes);
  - `docs/plan.md`, `docs/upgrade-k8s-patch.md` — раздел/строки про публичный
    API удалены, IP-план и проверка апгрейда очищены от имени.
- **Не меняется**: `docs/versions.md` — это журнал проверок (история), записи о
  закрытии WAN-доступа и об удалении SAN остаются как есть; архив
  `openspec/changes/archive/` не трогается.

## Impact

- Affected specs: `network/public-ingress`, `network/private-cluster-network`,
  `cluster/k8s-version` (изменения); `network/kube-api-public-ingress`
  (удалён).
- Affected code: `k8s/private-network/migrate-node.sh` (SAN-списки), README
  `k8s/private-network/`, `k8s/kube-vip/`, `mikrotik/`, `docs/plan.md`,
  `docs/upgrade-k8s-patch.md`; удалён каталог `k8s/kube-api-public-ingress/`.
- Живой кластер, MikroTik и Cloudflare **не затрагиваются**: правила WAN уже
  удалены, SAN уже убран, DNS-записи нет. Изменение — только в git.

## Out of Scope

- Удаление истории git (коммиты с `kube.homelab.rupreht.ru`) — не требуется.
- Изменение `docs/versions.md` (журнал проверок — история, не правится).
- Правки архивных changes `openspec/changes/archive/` (история).
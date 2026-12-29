# Tasks: удаление упоминаний `kube.homelab.rupreht.ru`

## 1. Удаление capability `network/kube-api-public-ingress`

- [x] 1.1 Удалить `openspec/specs/network/kube-api-public-ingress/spec.md`
  (capability REMOVED; дельта — в `specs/network/kube-api-public-ingress/spec.md`
  этого change).
- [x] 1.2 Удалить каталог `k8s/kube-api-public-ingress/` (runbook публикации
 WAN-входа 6443).

## 2. Обновление живых спецификаций

- [x] 2.1 `openspec/specs/network/public-ingress/spec.md`: из сценария
  «Остальной WAN закрыт» убрать `curl https://kube.homelab.rupreht.ru:6443/livez`
  — заменить на проверку `https://192.168.88.2:6443/livez` с внешнего хоста
  (timeout) либо на формулировку без имени.
- [x] 2.2 `openspec/specs/network/private-cluster-network/spec.md`: из
  requirements к SAN apiserver убрать `DNS SAN kube.homelab.rupreht.ru`
  (текст требования и сценария).
- [x] 2.3 `openspec/specs/cluster/k8s-version/spec.md`: из requirements
  «После апгрейда сохранены … certSAN» и сценариев убрать
  `kube.homelab.rupreht.ru` (certSANs и проверку `openssl s_client -servername`).

## 3. Скрипт миграции приватной сети

- [x] 3.1 `k8s/private-network/migrate-node.sh`: убрать
  `cert_has_dns "${f}" kube.homelab.rupreht.ru` из `apiserver_cert_ok` и
  `kube.homelab.rupreht.ru` из `--apiserver-cert-extra-sans`; проверка:
  `bash -n k8s/private-network/migrate-node.sh` и
  `rg -n 'kube\.homelab\.rupreht\.ru' k8s/private-network/` → пусто.

## 4. README и план

- [x] 4.1 `k8s/private-network/README.md`: убрать `kube.homelab.rupreht.ru` из
  описания SAN apiserver (строки ~140, ~211).
- [x] 4.2 `k8s/kube-vip/README.md`: удалить сноску про публичный вход
  `kube.homelab.rupreht.ru:6443` (~391–393).
- [x] 4.3 `mikrotik/README.md`: убрать `kube.homelab.rupreht.ru:6443` из
  описания `close-public-ingress.rsc` (~38, ~172).
- [x] 4.4 `docs/plan.md`: удалить раздел «Публичный Kubernetes API
  (`kube.homelab.rupreht.ru:6443`)» (~297–316) и строку IP-плана про публичный
  API (~273); в строке «Текущее состояние» (~227) убрать ссылку на runbook
  `kube-api-public-ingress` и формулировку про DNS-запись.
- [x] 4.5 `docs/upgrade-k8s-patch.md`: убрать `kube.homelab.rupreht.ru` из
  проверок certSANs (~147, ~205–210).

## 5. Проверка

- [x] 5.1 `rg -n 'kube\.homelab\.rupreht\.ru'` по репозиторию — совпадения
  только в `docs/versions.md` и `openspec/changes/archive/` (история).
- [x] 5.2 `openspec validate remove-kube-public-api --strict` → valid;
  `openspec validate --all` без новых ошибок (если доступен).
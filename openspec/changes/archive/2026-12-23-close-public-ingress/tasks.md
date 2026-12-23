# Tasks

## 1. Подготовка и сверка

- [x] 1.1 Сверить живое состояние MikroTik: `ssh rupreht@192.168.88.1 '/ip/firewall/nat/print; /ip/firewall/filter/print'` → найти правила `public ingress 443 -> gateway .220`, `public ingress forward 443`, `kube api 6443 -> vip .2`, `kube api forward 6443` (трассировка: D1). **Выполнено**: все 4 правила присутствовали.
- [x] 1.2 Сверить кластер: `kubectl -n public-gateway get gateway public-gateway,httproute keycloak-public,certificate sso-homelab-rupreht-ru` → `Programmed=True`, `192.168.88.220`, `Ready=True`; `kubectl -n kube-system get cm kubeadm-config -o jsonpath='{.data.ClusterConfiguration}' | grep -c 'kube.homelab.rupreht.ru'` → `0` (трассировка: D2). **Выполнено**: Gateway/HTTPRoute/Certificate на месте, Argo CD `public-gateway` Synced/Healthy, публичного SAN в `certSANs` нет.
- [x] 1.3 Проверить LAN-доступы до изменений: `curl -sk --resolve sso.homelab.lan:443:192.168.88.211 https://sso.homelab.lan/realms/homelab/.well-known/openid-configuration` → `200`, `curl -sk https://192.168.88.2:6443/livez` → `ok`, `kubectl get nodes` → 3 `Ready` (трассировка: D2). **Выполнено**: 200 / ok / 3 Ready (`nuc1`–`nuc3`).

## 2. MikroTik: закрытие WAN-доступа

- [x] 2.1 Удалить правила на MikroTik по comment: `public ingress 443 -> gateway .220`, `kube api 6443 -> vip .2` (nat) и `public ingress forward 443`, `kube api forward 6443` (filter) (трассировка: D1). **Выполнено**: удалены 4 правила.
- [x] 2.2 Проверить отсутствие правил: `/ip/firewall/nat/print where comment~"public ingress" or comment~"kube api"` и `/ip/firewall/filter/print where comment~"public ingress" or comment~"kube api"` → пусто; в nat остались только `redirect dns-query` и `defconf: masquerade` (трассировка: D1). **Выполнено**: вывод пуст.
- [x] 2.3 Проверить сохранность LAN-доступов: `sso.homelab.lan` discovery → `200`, `argocd.homelab.lan` → `200`, `grafana.homelab.lan` → `302`, `curl -sk https://192.168.88.2:6443/livez` → `ok`, `kubectl get nodes` → 3 `Ready` (трассировка: D2). **Выполнено**: 200 / 200 / 302 / ok / 3 Ready.

## 3. Репозиторий: скрипт закрытия и документация

- [x] 3.1 Добавить `mikrotik/close-public-ingress.rsc` — идемпотентное удаление четырёх правил по comment, без `wanIp`, с отчётом; удалить `mikrotik/public-ingress.rsc` и `mikrotik/kube-api-public-ingress.rsc` (трассировка: D3). **Выполнено**: скрипт создан, create-скрипты удалены (`git rm`).
- [x] 3.2 Проверить идемпотентность `close-public-ingress.rsc`: повторный импорт на MikroTik → `already absent` для всех 4 правил, отсутствие ошибок RouterOS (трассировка: D3). **Выполнено**: повторный импорт — `already absent` ×4, остатки пусты.
- [x] 3.3 Обновить `mikrotik/README.md`, `k8s/public-gateway/README.md`, `k8s/kube-api-public-ingress/README.md`, `k8s/argocd/argocd-gateway.yaml` (комментарий): WAN-доступ закрыт, кластерные объекты сохранены, применение/откат через историю git (трассировка: D2, D3, D4). **Выполнено**: ссылки на create-скрипты заменены, разделы «Применение»/«Удаление» актуализированы.
- [x] 3.4 Обновить `docs/plan.md` (таблица компонентов, IP-план, разделы «Публичный вход» и «Публичный Kubernetes API»: WAN-доступ закрыт 23.12.2026, кластерные объекты сохранены, DNS-записи Cloudflare остаются) и `docs/versions.md` (журнал проверки 23.12.2026 с командами и ожидаемыми выводами) (трассировка: D4, D5). **Выполнено**: обновлены.
- [x] 3.5 Добавить дельты спек `network/public-ingress`, `network/kube-api-public-ingress`, `cluster/gitops-delivery` и проверить `openspec validate close-public-ingress --strict` → `passed` (трассировка: D5). **Выполнено**: валидация пройдена.

# Spec Delta

## Purpose

Публикация Kubernetes API из интернета снята: внешний вход `kube.homelab.rupreht.ru:6443`
закрыт на MikroTik (dst-nat и forward accept удалены 23.12.2026), API-сервер
доступен только из LAN через VIP `192.168.88.2:6443` и локальные адреса нод.

## REMOVED Requirements

### Requirement: Публикация Kubernetes API из WAN на порту 6443

**Reason**: WAN-доступ к API закрыт по решению оператора 23.12.2026; правила MikroTik `kube api 6443 -> vip .2` и `kube api forward 6443` удалены (в `docs/plan.md` снятие было зафиксировано 21.12.2026, но правила на роутере оставались).

**Migration**: Заменено требованием «WAN-доступ к Kubernetes API закрыт на MikroTik» (ниже); LAN-доступ через VIP `192.168.88.2:6443` сохранён.

### Requirement: Сертификат API-сервера с публичным hostname

**Reason**: `DNS:kube.homelab.rupreht.ru` удалён из `apiServer.certSANs` в `kubeadm-config` и из `apiserver.crt` на всех трёх нодах (21.12.2026); kubelet/scheduler/controller-manager переведены на `https://127.0.0.1:6443`.

**Migration**: нет — публичный hostname больше не используется; LAN-доступ идёт по VIP `192.168.88.2` / IP нод.

### Requirement: Аутентификация и аудит при публичном доступе к API

**Reason**: публичного доступа к API больше нет; аутентификация (OIDC Keycloak, клиентские сертификаты CA) и аудит `Metadata` для LAN-доступа остаются без изменений.

**Migration**: нет — требования аутентификации и аудита для LAN-доступа описаны в `access/developer-access`.

### Requirement: DNS и внешний kubeconfig

**Reason**: внешний kubeconfig с `server: https://kube.homelab.rupreht.ru:6443` не поддерживается; A-запись Cloudflare остаётся, но порт 6443 с WAN закрыт.

**Migration**: kubeconfig разработчика использует LAN-адреса (`https://192.168.88.2:6443`) — см. `k8s/access/README.md`.

## ADDED Requirements

### Requirement: WAN-доступ к Kubernetes API закрыт на MikroTik

MikroTik SHALL NOT содержать правил dst-nat `<WAN-IP>:6443 → 192.168.88.2:6443` и forward accept с WAN-интерфейса на `192.168.88.2:6443`; запросы к `kube.homelab.rupreht.ru:6443` из интернета SHALL быть недоступны (timeout). Kubernetes API SHALL оставаться доступным из LAN по `https://192.168.88.2:6443` (VIP kube-vip, kubeconfig без правок).

#### Scenario: Внешний клиент не достигает API-сервера

- **WHEN** с внешнего хоста (не LAN) выполняют `curl -m 5 -o /dev/null -w '%{http_code}' https://kube.homelab.rupreht.ru:6443/livez`
- **THEN** соединение не устанавливается (`000` / timeout), а не `200`

#### Scenario: На MikroTik нет правил публикации API

- **WHEN** на MikroTik выполняют `/ip/firewall/nat/print where comment~"kube api"` и `/ip/firewall/filter/print where comment~"kube api"`
- **THEN** оба вывода пусты

#### Scenario: LAN-доступ к API через VIP сохранён

- **WHEN** из LAN выполняют `curl -sk -o /dev/null -w '%{http_code}' https://192.168.88.2:6443/livez` и `kubectl get nodes`
- **THEN** `livez` возвращает `200`, а `kubectl` показывает 3 ноды `Ready` (`nuc1`–`nuc3`)

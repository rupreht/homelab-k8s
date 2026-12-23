# network/kube-api-public-ingress Specification

## Purpose

Публикация Kubernetes API-сервера лаборатории (VIP `192.168.88.2:6443`, kube-vip)
в интернет по публичному имени `kube.homelab.rupreht.ru:6443`: отдельное правило
MikroTik, сертификат API-сервера с публичным hostname, сохранение существующей
аутентификации и аудита.

## Requirements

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

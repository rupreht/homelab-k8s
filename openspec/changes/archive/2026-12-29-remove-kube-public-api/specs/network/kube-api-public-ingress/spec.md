# network/kube-api-public-ingress — REMOVED

## Removed Requirements

### Requirement: WAN-доступ к Kubernetes API закрыт на MikroTik

MikroTik SHALL NOT содержать правил dst-nat `<WAN-IP>:6443 → 192.168.88.2:6443` и forward accept с WAN-интерфейса на `192.168.88.2:6443`; запросы к `kube.homelab.rupreht.ru:6443` из интернета SHALL быть недоступны (timeout). Kubernetes API SHALL оставаться доступным из LAN по `https://192.168.88.2:6443` (VIP kube-vip, kubeconfig без правок).

**Удалено 25.12.2026** (change `remove-kube-public-api`): WAN-доступ закрыт
23.12.2026 (change `close-public-ingress`), A-запись `kube.homelab.rupreht.ru`
в Cloudflare удалена, имя больше не используется. Правило «WAN:6443 закрыт»
покрывается дефолтным правилом MikroTik и спекой
`network/public-ingress` («Остальной WAN закрыт»); LAN-доступ к API
`192.168.88.2:6443` описан в `network/private-cluster-network`.
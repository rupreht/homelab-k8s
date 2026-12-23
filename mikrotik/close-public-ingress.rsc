# ============================================================
#  homelab / MikroTik RouterOS 7.25.3
#  Закрытие публичного WAN-входа Kubernetes API (6443 -> kube-vip VIP)
# ------------------------------------------------------------
#  Apply:  Winbox -> New Terminal -> /import file=close-public-ingress.rsc
#
#  Удаляет правила публичного входа Kubernetes API, созданные прежним
#  скриптом kube-api-public-ingress.rsc (удалён из репозитория, чтобы его
#  повторный импорт не открыл доступ заново):
#    nat:    "kube api 6443 -> vip .2"  (WAN:6443 -> 192.168.88.2:6443)
#    filter: "kube api forward 6443"
#
#  Правила публичного Gateway (WAN:443 -> .220, sso.homelab.rupreht.ru) и сами
#  объекты public-gateway удалены 23.12.2026 (change close-public-ingress и
#  retire-public-gateway); скрипт их не создаёт и не требует wanIp.
#
#  Идемпотентно: удаление по comment, повторный импорт -> already absent.
#
#  Кластерные настройки kube-apiserver не затрагиваются; LAN-доступы
#  *.homelab.lan и VIP 192.168.88.2:6443 продолжают работать. После удаления
#  dst-nat правил WAN-трафик на 6443 отбрасывается дефолтным правилом
#  "drop all from WAN not DSTNATed".
#
#  RouterOS 7 notes:
#    - "#" comment must be on its own line.
# ============================================================

# 1) dst-nat правило
:local nat6443 [/ip/firewall/nat find where comment="kube api 6443 -> vip .2"]
:if ([:len $nat6443] > 0) do={
    /ip/firewall/nat remove $nat6443
    :put "Removed dst-nat: kube api 6443 -> vip .2"
} else={
    :put "Already absent dst-nat: kube api 6443 -> vip .2"
}

# 2) forward accept правило
:local fwd6443 [/ip/firewall/filter find where comment="kube api forward 6443"]
:if ([:len $fwd6443] > 0) do={
    /ip/firewall/filter remove $fwd6443
    :put "Removed forward accept: kube api forward 6443"
} else={
    :put "Already absent forward accept: kube api forward 6443"
}

# 3) report
:put "WAN public ingress closed. Check with:"
/ip/firewall/nat/print where comment~"public ingress" or comment~"kube api"
/ip/firewall/filter/print where comment~"public ingress" or comment~"kube api"

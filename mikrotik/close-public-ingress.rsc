# ============================================================
#  homelab / MikroTik RouterOS 7.25.3
#  Закрытие публичного WAN-входа (443 -> public-gateway, 6443 -> kube-vip)
# ------------------------------------------------------------
#  Apply:  Winbox -> New Terminal -> /import file=close-public-ingress.rsc
#
#  Удаляет правила публичного входа, созданные прежними скриптами
#  public-ingress.rsc и kube-api-public-ingress.rsc (которые удалены из
#  репозитория, чтобы их повторный импорт не открыл доступ заново):
#    nat:    "public ingress 443 -> gateway .220"  (WAN:443 -> 192.168.88.220:443)
#            "kube api 6443 -> vip .2"             (WAN:6443 -> 192.168.88.2:6443)
#    filter: "public ingress forward 443"
#            "kube api forward 6443"
#
#  Идемпотентно: удаление по comment, повторный импорт -> already absent.
#  wanIp не требуется (в отличие от create-скриптов) — скрипт только закрывает.
#
#  Кластерные объекты (Gateway public-gateway .220, HTTPRoute, Certificate)
#  и настройки kube-apiserver не затрагиваются; LAN-доступы *.homelab.lan и
#  VIP 192.168.88.2:6443 продолжают работать. После удаления dst-nat правил
#  WAN-трафик на 443/6443 отбрасывается дефолтным правилом
#  "drop all from WAN not DSTNATed".
#
#  RouterOS 7 notes:
#    - "#" comment must be on its own line.
# ============================================================

# 1) dst-nat правила
:local nat443 [/ip/firewall/nat find where comment="public ingress 443 -> gateway .220"]
:if ([:len $nat443] > 0) do={
    /ip/firewall/nat remove $nat443
    :put "Removed dst-nat: public ingress 443 -> gateway .220"
} else={
    :put "Already absent dst-nat: public ingress 443 -> gateway .220"
}

:local nat6443 [/ip/firewall/nat find where comment="kube api 6443 -> vip .2"]
:if ([:len $nat6443] > 0) do={
    /ip/firewall/nat remove $nat6443
    :put "Removed dst-nat: kube api 6443 -> vip .2"
} else={
    :put "Already absent dst-nat: kube api 6443 -> vip .2"
}

# 2) forward accept правила
:local fwd443 [/ip/firewall/filter find where comment="public ingress forward 443"]
:if ([:len $fwd443] > 0) do={
    /ip/firewall/filter remove $fwd443
    :put "Removed forward accept: public ingress forward 443"
} else={
    :put "Already absent forward accept: public ingress forward 443"
}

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

# ============================================================
#  homelab / MikroTik RouterOS 7.25.3
#  Public Kubernetes API: WAN dst-nat -> kube-vip VIP
# ------------------------------------------------------------
#  Apply:  Winbox -> New Terminal -> /import file=kube-api-public-ingress.rsc
#  Run AFTER the apiserver certificate has SAN kube.homelab.rupreht.ru
#  and the public DNS A record kube.homelab.rupreht.ru -> WAN-IP exists
#  (runbook: k8s/kube-api-public-ingress/README.md).
#
#  Opens ONLY WAN:6443 -> 192.168.88.2:6443 (kube-vip API VIP).
#  Port 443 stays with the public Cilium Gateway (sso.homelab.rupreht.ru).
#  NAT targets the VIP (not a node IP): kube-vip ARP failover keeps working.
#
#  RouterOS 7 notes:
#    - "#" comment must be on its own line; a trailing comment breaks the
#      import with "expected end of command (line N column M)".
#    - create-if-missing guards make re-import safe (idempotent).
# ============================================================

# ---------------- SETTINGS (edit before import) -------------
# MikroTik WAN address (public IP of ether1). Do not commit the real value:
# fill it in the local copy from /ip/address/print.
:local wanIp ""
# WAN interface (public).
:local wanInterface "ether1"
# API server VIP held by kube-vip (docs/plan.md).
:local vipIp "192.168.88.2"
# Kubernetes API port.
:local apiPort 6443
# ------------------------------------------------------------

# 0) sanity checks
:if ([:len $wanIp] = 0) do={
    :put "ERROR: wanIp is empty. Set it in SETTINGS before import."
    :error "wanIp empty"
}
:if ([:len [/ip/address/find where address~$wanIp]] = 0) do={
    :put ("ERROR: " . $wanIp . " is not configured on this router. Check /ip/address/print.")
    :error "wanIp not local"
}
:if ($vipIp = $wanIp) do={
    :put "ERROR: vipIp equals wanIp."
    :error "vipIp equals wanIp"
}

# 1) dst-nat: WAN:6443 -> VIP:6443 (idempotent by comment)
:local natRuleId [/ip/firewall/nat find where comment="kube api 6443 -> vip .2"]
:if ([:len $natRuleId] = 0) do={
    /ip/firewall/nat add chain=dstnat protocol=tcp dst-address=$wanIp dst-port=$apiPort \
        action=dst-nat to-addresses=$vipIp to-ports=$apiPort \
        comment="kube api 6443 -> vip .2"
    :put ("Added dst-nat rule WAN:" . [:tostr $apiPort] . " -> " . $vipIp . ":" . [:tostr $apiPort])
} else={
    :put "dst-nat rule already present"
}

# 2) forward accept: only WAN -> VIP:6443 (idempotent by comment)
:local fwdRuleId [/ip/firewall/filter find where comment="kube api forward 6443"]
:if ([:len $fwdRuleId] = 0) do={
    /ip/firewall/filter add chain=forward in-interface=$wanInterface \
        protocol=tcp dst-address=$vipIp dst-port=$apiPort \
        action=accept comment="kube api forward 6443"
    :put ("Added forward accept rule WAN -> " . $vipIp . ":" . [:tostr $apiPort])
} else={
    :put "forward rule already present"
}

# 3) report
:put "Public Kubernetes API configured. Check with:"
/ip/firewall/nat/print detail where comment="kube api 6443 -> vip .2"
/ip/firewall/filter/print where comment="kube api forward 6443"
:put ("External check: https://kube.homelab.rupreht.ru:" . [:tostr $apiPort] . "/livez")

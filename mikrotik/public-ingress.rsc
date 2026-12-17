# ============================================================
#  homelab / MikroTik RouterOS 7.21.1
#  Public ingress: WAN dst-nat -> public Gateway LB-IP
# ------------------------------------------------------------
#  Apply:  Winbox -> New Terminal -> /import file=public-ingress.rsc
#  Run AFTER the public Gateway is created in the cluster
#  (k8s/public-gateway/gateway.yaml) and its /32 is announced via BGP.
#
#  Opens ONLY WAN:443 -> 192.168.88.220:443 (public Cilium Gateway).
#  Port 80 is NOT opened: Let's Encrypt DNS-01 validation goes through
#  the Cloudflare API, no inbound 80 needed.
#
#  RouterOS 7 notes:
#    - "#" comment must be on its own line; a trailing comment breaks the
#      import with "expected end of command (line N column M)".
#    - create-if-missing guards make re-import safe (idempotent).
# ============================================================

# ---------------- SETTINGS (edit before import) -------------
# WAN-адрес MikroTik (публичный IP ether1). В git не коммитим реальное
# значение — подставьте фактический из /ip/address/print.
:local wanIp ""
# WAN-интерфейс (публичный).
:local wanInterface "ether1"
# LB-IP публичного Gateway (из пула 192.168.88.200-240, k8s/public-gateway).
:local gatewayLbIp "192.168.88.220"
# ------------------------------------------------------------

# 0) sanity checks
:if ([:len $wanIp] = 0) do={
    :put "ERROR: wanIp is empty. Set it in SETTINGS before import."
    :error "wanIp empty"
}

# 1) dst-nat: WAN:443 -> public Gateway LB-IP:443 (idempotent by comment)
:local natRuleId [/ip/firewall/nat find where comment="public ingress 443 -> gateway .220"]
:if ([:len $natRuleId] = 0) do={
    /ip/firewall/nat add chain=dstnat protocol=tcp dst-address=$wanIp dst-port=443 \
        action=dst-nat to-addresses=$gatewayLbIp to-ports=443 \
        comment="public ingress 443 -> gateway .220"
    :put "Added dst-nat rule WAN:443 -> $gatewayLbIp:443"
} else={
    :put "dst-nat rule already present"
}

# 2) forward accept: only WAN -> gateway LB-IP:443 (idempotent by comment)
:local fwdRuleId [/ip/firewall/filter find where comment="public ingress forward 443"]
:if ([:len $fwdRuleId] = 0) do={
    /ip/firewall/filter add chain=forward in-interface=$wanInterface \
        protocol=tcp dst-address=$gatewayLbIp dst-port=443 \
        action=accept comment="public ingress forward 443"
    :put "Added forward accept rule WAN -> $gatewayLbIp:443"
} else={
    :put "forward rule already present"
}

# 3) report
:put "Public ingress configured. Check with:"
/ip/firewall/nat/print where comment="public ingress 443 -> gateway .220"
/ip/firewall/filter/print where comment="public ingress forward 443"
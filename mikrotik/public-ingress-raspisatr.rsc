# ============================================================
#  homelab / MikroTik RouterOS 7.25.3
#  Public WAN ingress for raspisatr: WAN :80 and :443 -> gateway 192.168.88.214
# ------------------------------------------------------------
#  Apply:  Winbox -> New Terminal -> /import file=public-ingress-raspisatr.rsc
#  or:     scp mikrotik/public-ingress-raspisatr.rsc 192.168.88.1: && \
#          ssh 192.168.88.1 '/import file=public-ingress-raspisatr.rsc'
#
#  Why: change raspisatr-public-ingress (2026-12-24). Cilium Gateway
#  public-gateway (LB-IP 192.168.88.214, ex-raspisatr-gateway) serves
#  *.homelab.rupreht.ru with a
#  Let's Encrypt wildcard cert; DNS in Cloudflare is DNS only (proxied=false), so
#  HTTP :80 is DNAT'ed too and Envoy answers 301 -> HTTPS. Only .214:80 and
#  .214:443 are published; the default "drop all from WAN not DSTNATed" rule keeps
#  6443 and all other LB-IPs (.2/.211/.212/.213) closed.
#
#  Idempotent: create-if-missing by comment; re-import -> "already present".
#  Rollback: remove the rules by comment (see mikrotik/README.md), e.g.
#    /ip/firewall/nat remove [find where comment~"public ingress"]
#    /ip/firewall/filter remove [find where comment~"public ingress"]
#
#  RouterOS notes:
#    - "#" comment must be on its own line; a trailing comment breaks the
#      import with "expected end of command (line N column M)".
# ============================================================

# ---------------- SETTINGS (edit before import) -------------
# Public WAN IP of ether1 (placeholder - set the real WAN IP before import;
# do not commit the real value to git)
:local wanIp ""
# WAN interface
:local wanInterface "ether1"
# LB-IP of Gateway public-gateway (Cilium LB IPAM pool 192.168.88.200-240)
:local gatewayIp "192.168.88.214"
# Published ports (80 = HTTP->HTTPS redirect on Envoy, 443 = HTTPS)
:local httpPort 80
:local httpsPort 443
# ------------------------------------------------------------

# 0) sanity checks: firewall menus exist, WAN IP is set and is not LAN,
#    gateway IP belongs to LAN
:do { /ip/firewall/nat/print } on-error={
    :put "ERROR: /ip/firewall/nat is not available. Aborting."
    :error "firewall nat menu missing"
}
:do { /ip/firewall/filter/print } on-error={
    :put "ERROR: /ip/firewall/filter is not available. Aborting."
    :error "firewall filter menu missing"
}
:if ([:len $wanIp] = 0) do={
    :put "ERROR: wanIp is empty. Set the real WAN IP in SETTINGS before import. Aborting."
    :error "wanIp empty"
}
:if ([:find $wanIp "192.168.88."] = 0) do={
    :put ("ERROR: wanIp " . $wanIp . " is inside the LAN 192.168.88.0/24. Aborting.")
    :error "wanIp inside LAN"
}
:if ([:find $gatewayIp "192.168.88."] != 0) do={
    :put ("ERROR: gatewayIp " . $gatewayIp . " is outside the LAN 192.168.88.0/24. Aborting.")
    :error "gatewayIp outside LAN"
}
:if ($httpPort = $httpsPort) do={
    :put "ERROR: httpPort and httpsPort must differ. Aborting."
    :error "ports equal"
}

# 1) dst-nat: <WAN-IP>:80  -> 192.168.88.214:80  (create-if-missing)
:local natHttpComment "public ingress 80 -> raspisatr .214"
:if ([:len [/ip/firewall/nat find where comment=$natHttpComment]] = 0) do={
    /ip/firewall/nat add chain=dstnat action=dst-nat protocol=tcp in-interface=$wanInterface dst-address=$wanIp dst-port=$httpPort to-addresses=$gatewayIp to-ports=$httpPort comment=$natHttpComment
    :put ("dst-nat: " . $wanIp . ":" . $httpPort . " -> " . $gatewayIp . ":" . $httpPort . " added")
} else={
    :put ("dst-nat " . $httpPort . ": already present")
}

# 2) dst-nat: <WAN-IP>:443 -> 192.168.88.214:443 (create-if-missing)
:local natHttpsComment "public ingress 443 -> raspisatr .214"
:if ([:len [/ip/firewall/nat find where comment=$natHttpsComment]] = 0) do={
    /ip/firewall/nat add chain=dstnat action=dst-nat protocol=tcp in-interface=$wanInterface dst-address=$wanIp dst-port=$httpsPort to-addresses=$gatewayIp to-ports=$httpsPort comment=$natHttpsComment
    :put ("dst-nat: " . $wanIp . ":" . $httpsPort . " -> " . $gatewayIp . ":" . $httpsPort . " added")
} else={
    :put ("dst-nat " . $httpsPort . ": already present")
}

# 3) forward accept: WAN -> gateway .214 :80 (create-if-missing)
:local fwdHttpComment "public ingress forward 80 raspisatr"
:if ([:len [/ip/firewall/filter find where comment=$fwdHttpComment]] = 0) do={
    /ip/firewall/filter add chain=forward action=accept protocol=tcp in-interface=$wanInterface dst-address=$gatewayIp dst-port=$httpPort connection-state=new comment=$fwdHttpComment
    :put ("forward accept: " . $gatewayIp . ":" . $httpPort . " added")
} else={
    :put ("forward accept " . $httpPort . ": already present")
}

# 4) forward accept: WAN -> gateway .214 :443 (create-if-missing)
:local fwdHttpsComment "public ingress forward 443 raspisatr"
:if ([:len [/ip/firewall/filter find where comment=$fwdHttpsComment]] = 0) do={
    /ip/firewall/filter add chain=forward action=accept protocol=tcp in-interface=$wanInterface dst-address=$gatewayIp dst-port=$httpsPort connection-state=new comment=$fwdHttpsComment
    :put ("forward accept: " . $gatewayIp . ":" . $httpsPort . " added")
} else={
    :put ("forward accept " . $httpsPort . ": already present")
}

# 5) report
:put "Public ingress rules (comment ~ public ingress):"
/ip/firewall/nat/print where comment~"public ingress"
/ip/firewall/filter/print where comment~"public ingress"
:put "Check from outside: curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' https://raspisatr.homelab.rupreht.ru/app/login"

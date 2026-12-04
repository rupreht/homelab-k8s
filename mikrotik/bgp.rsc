# ============================================================
#  homelab / MikroTik RouterOS 7.21.1
#  BGP peering: MikroTik (AS 64512) <-> Cilium nodes (AS 64513)
# ------------------------------------------------------------
#  Apply:  Winbox -> New Terminal -> /import file=bgp.rsc
#  Run AFTER the nodes are up and Cilium BGP Control Plane is enabled.
#
#  RouterOS 7 notes:
#    - local ASN + router-id  -> /routing/bgp/instance (property "as")
#    - peer  ASN              -> /routing/bgp/connection (property "remote.as")
#    - eBGP                   -> local.role=ebgp
#    - "#" comment must be on its own line; a trailing comment breaks the
#      import with "expected end of command (line N column M)".
# ============================================================

# ---------------- SETTINGS (edit before import) -------------
:local routerAS  64512
:local nodesAS   64513
:local routerID  "192.168.88.1"
# name of the BGP instance (created below if missing); "instance" is a
# mandatory argument of /routing/bgp/connection in RouterOS 7
:local bgpInstance "default"

:local n1ip "192.168.88.11"
:local n2ip "192.168.88.12"
:local n3ip "192.168.88.13"
# ------------------------------------------------------------

# 0) sanity checks
:if ([:len $n1ip] = 0) do={
    :put "ERROR: n1ip is empty. Aborting."
    :error "n1ip empty"
}
:if ([:len $n2ip] = 0) do={
    :put "ERROR: n2ip is empty. Aborting."
    :error "n2ip empty"
}
:if ([:len $n3ip] = 0) do={
    :put "ERROR: n3ip is empty. Aborting."
    :error "n3ip empty"
}

# 1) default BGP instance (local AS + router-id); create if missing
:if ([:len [/routing/bgp/instance find where name=$bgpInstance]] = 0) do={
    /routing/bgp/instance add name=$bgpInstance as=$routerAS router-id=$routerID
    :put ("Created BGP instance \"" . $bgpInstance . "\" AS " . $routerAS)
} else={
    /routing/bgp/instance set [find where name=$bgpInstance] as=$routerAS router-id=$routerID
    :put ("Updated BGP instance \"" . $bgpInstance . "\" AS " . $routerAS)
}

# 2) (re)create eBGP sessions to the nodes (idempotent)
#    nuc1/nuc2 are mandatory, nuc3 is added only when n3ip is set.
#    Remove is guarded: "remove" with an empty id list throws on RouterOS.
:local connId [/routing/bgp/connection find where name~"^nuc"]
:if ([:len $connId] > 0) do={
    /routing/bgp/connection remove $connId
}
/routing/bgp/connection add name=nuc1 instance=$bgpInstance remote.address=$n1ip remote.as=$nodesAS local.role=ebgp
/routing/bgp/connection add name=nuc2 instance=$bgpInstance remote.address=$n2ip remote.as=$nodesAS local.role=ebgp
/routing/bgp/connection add name=nuc3 instance=$bgpInstance remote.address=$n3ip remote.as=$nodesAS local.role=ebgp

# 3) report
:put "BGP connections configured. Check sessions with:"
/routing/bgp/session print

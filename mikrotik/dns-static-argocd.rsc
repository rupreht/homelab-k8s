# ============================================================
#  homelab / MikroTik RouterOS 7.25.3
#  Static DNS A-record: argocd.homelab.lan -> 192.168.88.213 (Argo CD, LAN)
# ------------------------------------------------------------
#  Apply:  Winbox -> New Terminal ->  /import file=dns-static-argocd.rsc
#  Edit the SETTINGS block below BEFORE importing.
#
#  Why: nodes and laptops resolve names through this router
#  (nameserver 192.168.88.1). Argo CD is published as a Cilium Gateway
#  listener on 192.168.88.213 from the LB pool 192.168.88.200-240, LAN only
#  (no dst-nat in WAN — Argo CD is the internal GitOps control plane and is
#  not exposed to the internet). Without the record https://argocd.homelab.lan
#  does not resolve.
#
#  RouterOS note: a "#" comment must occupy its own line. A trailing
#  comment after a command breaks the import with
#  "expected end of command (line N column M)".
# ============================================================

# ---------------- SETTINGS (edit before import) -------------
# DNS name of Argo CD
:local dnsName "argocd.homelab.lan"
# LB-IP from the Cilium LB IPAM pool 192.168.88.200-240 (docs/plan.md)
:local dnsAddress "192.168.88.213"
# Static record TTL
:local dnsTtl "1d"
# LAN prefix the address must belong to (sanity check)
:local lanPrefix "192.168.88."
# ------------------------------------------------------------

# 0) sanity checks: the static DNS menu must exist and the address must be LAN
:do { /ip/dns/static/print } on-error={
    :put "ERROR: /ip/dns/static is not available (RouterOS too old?). Aborting."
    :error "dns static menu missing"
}
:if ([:find $dnsAddress $lanPrefix] != 0) do={
    :put ("ERROR: " . $dnsAddress . " is outside the LAN 192.168.88.0/24 (docs/plan.md). Aborting.")
    :error "dns address outside LAN"
}

# 1) create the record if it is missing (idempotent)
:if ([:len [/ip/dns/static/find where name=$dnsName]] = 0) do={
    /ip/dns/static/add name=$dnsName address=$dnsAddress ttl=$dnsTtl comment="homelab argocd"
    :put ("DNS static: " . $dnsName . " -> " . $dnsAddress . " added")
} else={
    :put ("DNS static: " . $dnsName . " already present")
}

# 2) report
:put "DNS static records for Argo CD:"
/ip/dns/static/print where name=$dnsName
:put "Check from a node:  getent hosts argocd.homelab.lan"

# ============================================================
#  homelab / MikroTik RouterOS 7.25.3
#  Static DNS A-record: hubble.homelab.lan -> 192.168.88.212 (Hubble UI, LAN)
# ------------------------------------------------------------
#  Apply:  Winbox -> New Terminal ->  /import file=dns-static-hubble.rsc
#  Edit the SETTINGS block below BEFORE importing.
#
#  Why: nodes and laptops resolve names through this router
#  (nameserver 192.168.88.1). Hubble UI is published as a Cilium Gateway
#  listener on 192.168.88.212 from the LB pool 192.168.88.200-240, LAN only
#  (no dst-nat in WAN — Hubble UI has no authentication and is not exposed
#  to the internet). Without the record https://hubble.homelab.lan does not
#  resolve.
#
#  RouterOS note: a "#" comment must occupy its own line. A trailing
#  comment after a command breaks the import with
#  "expected end of command (line N column M)".
# ============================================================

# ---------------- SETTINGS (edit before import) -------------
# DNS name of Hubble UI
:local dnsName "hubble.homelab.lan"
# LB-IP from the Cilium LB IPAM pool 192.168.88.200-240 (docs/plan.md)
:local dnsAddress "192.168.88.212"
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
    /ip/dns/static/add name=$dnsName address=$dnsAddress ttl=$dnsTtl comment="homelab hubble"
    :put ("DNS static: " . $dnsName . " -> " . $dnsAddress . " added")
} else={
    :put ("DNS static: " . $dnsName . " already present")
}

# 2) report
:put "DNS static records for Hubble UI:"
/ip/dns/static/print where name=$dnsName
:put "Check from a node:  getent hosts hubble.homelab.lan"

# ============================================================
#  homelab / MikroTik RouterOS 7.21.1
#  Static DNS A-record: sso.homelab.lan -> 192.168.88.211 (Keycloak IdP)
# ------------------------------------------------------------
#  Apply:  Winbox -> New Terminal ->  /import file=dns-static.rsc
#  Edit the SETTINGS block below BEFORE importing.
#
#  Why: nodes and laptops resolve names through this router
#  (nameserver 192.168.88.1). The IdP (Keycloak) is published as a Cilium
#  LoadBalancer service on 192.168.88.211 from the LB pool
#  192.168.88.200-240 (docs/plan.md). Without the record the OIDC issuer
#  https://sso.homelab.lan/realms/homelab does not resolve, and neither the
#  API server (certificateAuthority / issuer.url) nor kubectl/kubelogin work.
#
#  RouterOS note: a "#" comment must occupy its own line. A trailing
#  comment after a command breaks the import with
#  "expected end of command (line N column M)".
# ============================================================

# ---------------- SETTINGS (edit before import) -------------
# DNS name of the IdP (OIDC issuer host)
:local dnsName "sso.homelab.lan"
# LB-IP from the Cilium LB IPAM pool 192.168.88.200-240 (docs/plan.md)
:local dnsAddress "192.168.88.211"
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
    /ip/dns/static/add name=$dnsName address=$dnsAddress ttl=$dnsTtl comment="homelab idp"
    :put ("DNS static: " . $dnsName . " -> " . $dnsAddress . " added")
} else={
    :put ("DNS static: " . $dnsName . " already present")
}

# 2) report
:put "DNS static records for the IdP:"
/ip/dns/static/print where name=$dnsName
:put "Check from a node:  getent hosts sso.homelab.lan"

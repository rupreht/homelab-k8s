# ============================================================
#  homelab / MikroTik RouterOS 7.25.3
#  Static DNS A-record: raspisatr.homelab.rupreht.ru -> 192.168.88.214
#  (raspisatr dev-стенд, LAN)
# ------------------------------------------------------------
#  Apply:  Winbox -> New Terminal ->  /import file=dns-static-raspisatr.rsc
#  или:    scp mikrotik/dns-static-raspisatr.rsc 192.168.88.1: && \
#          ssh 192.168.88.1 '/import file=dns-static-raspisatr.rsc'
#
#  Why: ноды и ноутбуки резолвят имена через роутер (nameserver 192.168.88.1).
#  raspisatr опубликован на публичном Gateway public-gateway
# (k8s/gateway-api/public-gateway.yaml, ex-raspisatr-gateway) на
#  LB-IP 192.168.88.214 из пула 192.168.88.200-240, только LAN; без записи
#  https://raspisatr.homelab.rupreht.ru не открывается. Домен — зона
#  homelab.rupreht.ru (решение Q7 raspisatr/design k8s-deploy), не
#  *.homelab.lan.
#
#  RouterOS note: a "#" comment must occupy its own line. A trailing
#  comment after a command breaks the import with
#  "expected end of command (line N column M)".
# ============================================================

# ---------------- SETTINGS (edit before import) -------------
# DNS name of raspisatr
:local dnsName "raspisatr.homelab.rupreht.ru"
# LB-IP from the Cilium LB IPAM pool 192.168.88.200-240 (docs/plan.md)
:local dnsAddress "192.168.88.214"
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
    /ip/dns/static/add name=$dnsName address=$dnsAddress ttl=$dnsTtl comment="homelab raspisatr"
    :put ("DNS static: " . $dnsName . " -> " . $dnsAddress . " added")
} else={
    :put ("DNS static: " . $dnsName . " already present")
}

# 2) report
:put "DNS static records for raspisatr:"
/ip/dns/static/print where name=$dnsName
:put "Check from a node:  getent hosts raspisatr.homelab.rupreht.ru"

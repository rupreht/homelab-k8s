# ============================================================
#  homelab / MikroTik RouterOS 7.25.3
#  Static DNS A-record: grafana.homelab.rupreht.ru -> 192.168.88.214
#  (публичная Grafana, LAN)
# ------------------------------------------------------------
#  Apply:  Winbox -> New Terminal ->  /import file=dns-static-grafana-public.rsc
#  или:    scp mikrotik/dns-static-grafana-public.rsc 192.168.88.1: && \
#          ssh 192.168.88.1 '/import file=dns-static-grafana-public.rsc'
#
#  Why: change open-external-grafana-sso. Публичная Grafana
#  https://grafana.homelab.rupreht.ru отдаётся Gateway public-gateway на
#  LB-IP 192.168.88.214 (Let's Encrypt wildcard *.homelab.rupreht.ru). Ноды,
#  поды (CoreDNS форвардит на 192.168.88.1) и ноутбуки в LAN должны резолвить
#  имя в .214, а не в WAN-IP (WAN-hairpin на MikroTik не работает).
#  LAN-запись grafana.homelab.lan -> .212 (dns-static-grafana.rsc) остаётся.
#
#  RouterOS note: a "#" comment must occupy its own line. A trailing
#  comment after a command breaks the import with
#  "expected end of command (line N column M)".
# ============================================================

# ---------------- SETTINGS (edit before import) -------------
# DNS name of Grafana public endpoint
:local dnsName "grafana.homelab.rupreht.ru"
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

# 1) create the record if missing, or fix a stale address (idempotent)
:local ids [/ip/dns/static/find where name=$dnsName]
:if ([:len $ids] = 0) do={
    /ip/dns/static/add name=$dnsName address=$dnsAddress ttl=$dnsTtl comment="homelab grafana public"
    :put ("DNS static: " . $dnsName . " -> " . $dnsAddress . " added")
} else={
    :foreach i in=$ids do={
        :local cur [/ip/dns/static/get $i address]
        :if ($cur != $dnsAddress) do={
            /ip/dns/static/set $i address=$dnsAddress ttl=$dnsTtl comment="homelab grafana public"
            :put ("DNS static: " . $dnsName . " updated " . $cur . " -> " . $dnsAddress)
        } else={
            :put ("DNS static: " . $dnsName . " already present")
        }
    }
}

# 2) report
:put "DNS static records for Grafana public name:"
/ip/dns/static/print where name=$dnsName
:put "Check from a node:  getent hosts grafana.homelab.rupreht.ru"

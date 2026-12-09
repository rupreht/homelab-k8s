# ============================================================
#  homelab / MikroTik RouterOS 7.21.1
#  NTP server for the LAN: time source for the Kubernetes nodes (chrony)
# ------------------------------------------------------------
#  Apply:  Winbox -> New Terminal ->  /import file=ntp.rsc
#  Edit the SETTINGS block below BEFORE importing.
#
#  Why: nodes run chrony with "server 192.168.88.1 iburst"
#  (images/onprem/late-command.sh, images/cloud/scripts/01-base.sh).
#  The RouterOS NTP server is disabled by default, so without this
#  script the nodes have no time source in the closed lab network.
#  etcd is sensitive to clock skew between nodes (TLS, leases).
#
#  RouterOS note: a "#" comment must occupy its own line. A trailing
#  comment after a command breaks the import with
#  "expected end of command (line N column M)".
#
#  The server answers only to the LAN prefix below, so nodes cannot be
#  used as reflective NTP amplifiers from outside.
# ============================================================

# ---------------- SETTINGS (edit before import) -------------
# LAN prefix allowed to query the NTP server
:local ntpNetwork "192.168.88.0/24"
# "yes" -- serve the router's own clock when no upstream NTP is usable.
# In a closed contour there is no upstream: keep "yes".
:local useLocalClock "yes"
# ------------------------------------------------------------

# 0) sanity checks: the NTP server menu must exist on this RouterOS build
:do { /system/ntp/server/print } on-error={
    :put "ERROR: /system/ntp/server is not available (RouterOS too old?). Aborting."
    :error "ntp server menu missing"
}

# 1) enable the NTP server (idempotent)
/system/ntp/server/set enabled=yes use-local-clock=$useLocalClock

# 2) allow exactly one LAN prefix (create-if-missing)
:if ([:len [/system/ntp/server/find where address=$ntpNetwork]] = 0) do={
    /system/ntp/server/add address=$ntpNetwork
    :put ("NTP server: allowed network " . $ntpNetwork . " added")
} else={
    :put ("NTP server: allowed network " . $ntpNetwork . " already present")
}

# 3) report
:put "NTP server state:"
/system/ntp/server/print
:put "Check from a node:  chronyc sources -v; chronyc tracking"

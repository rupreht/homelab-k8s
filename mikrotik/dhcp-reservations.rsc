# ============================================================
#  homelab / MikroTik RouterOS 7.21.1
#  DHCP IP reservations for the Kubernetes lab (Intel NUC: nuc1/nuc2/nuc3)
# ------------------------------------------------------------
#  Apply:  Winbox -> New Terminal ->  /import file=dhcp-reservations.rsc
#  Edit the SETTINGS block below BEFORE importing.
#
#  RouterOS note: a "#" comment must occupy its own line. A trailing comment
#  after a command is not supported and breaks the import with
#  "expected end of command (line N column M)". Keep comments above the code.
#
#  Address plan:
#    192.168.88.1        gateway (MikroTik)
#    192.168.88.2        k8s API VIP (kube-vip)  -> reserved, NOT served by DHCP
#    192.168.88.11       nuc1 (Debian 13.8)       -> static lease
#    192.168.88.12       nuc2 (Debian 13.8)       -> static lease
#    192.168.88.13       nuc3 (Debian 13.8)       -> static lease
#    192.168.88.100-199  dynamic DHCP pool
#    192.168.88.200-240  LB pool (Cilium)         -> reserved, NOT served by DHCP
#
#  nuc3 MAC is known (1c:1b:b5:65:ec:1c) and filled in below, so importing
#  this script also creates the static lease .13 for nuc3. Set n3mac to ""
#  to skip nuc3 entirely.
#  After import an already-running node keeps its old lease until it renews
#  (reboot or "dhclient -r/-v") -- see README, section "node re-IP".
# ============================================================

# ---------------- SETTINGS (edit before import) -------------
# RouterOS has no trailing comments: every "#" below starts its own line,
# otherwise /import fails with "expected end of command".

# name of the DHCP server (check: /ip/dhcp-server/print)
:local dhcpServer "dhcp"
# name of the address pool (check: /ip/pool/print; stock firmware: dhcp_pool0)
:local poolName   "pool"
# dynamic range; MUST exclude .2 (API VIP), .11-13 (nodes) and .200-240 (LB pool)
:local poolRanges "192.168.88.100-192.168.88.199"

# node MACs: on the node -> cat /sys/class/net/<iface>/address
:local n1mac "38:00:25:8e:86:18"
:local n2mac "04:ea:56:89:ef:ef"
# nuc3 MAC (known as of 02.12.2026); empty = reservation is skipped
:local n3mac "1c:1b:b5:65:ec:1c"
:local n1ip  "192.168.88.11"
:local n2ip  "192.168.88.12"
:local n3ip  "192.168.88.13"
# ------------------------------------------------------------

# 0) sanity checks
:if ([:len [/ip/pool find where name=$poolName]] = 0) do={
    :put ("ERROR: address pool \"" . $poolName . "\" not found. Edit poolName. Aborting.")
    :error "pool not found"
}
:if ([:len [/ip/dhcp-server find where name=$dhcpServer]] = 0) do={
    :put ("ERROR: DHCP server \"" . $dhcpServer . "\" not found. Edit dhcpServer. Aborting.")
    :error "dhcp server not found"
}
:if ($n1mac = "AA:BB:CC:DD:EE:11") do={
    :put "ERROR: n1mac is still the placeholder. Put the real MAC of nuc1. Aborting."
    :error "n1mac placeholder"
}
:if ($n2mac = "AA:BB:CC:DD:EE:22") do={
    :put "ERROR: n2mac is still the placeholder. Put the real MAC of nuc2. Aborting."
    :error "n2mac placeholder"
}
# nuc3 is optional: the check fires only when n3mac is filled (non-empty)
:if ([:len $n3mac] > 0) do={
    :if ($n3mac = "AA:BB:CC:DD:EE:33") do={
        :put "ERROR: n3mac is still the placeholder. Put the real MAC of nuc3 or leave it empty. Aborting."
        :error "n3mac placeholder"
    }
}

# 1) shrink the dynamic pool so reserved IPs are never handed out
/ip/pool set [find where name=$poolName] ranges=$poolRanges
:put ("Pool \"" . $poolName . "\" ranges set to " . $poolRanges)

# 2) remove any existing lease (dynamic or stale static) for our MACs
#    "remove" with an empty id list throws on RouterOS, hence the :len guards.
:local n1ids [/ip/dhcp-server/lease find where mac-address=$n1mac]
:if ([:len $n1ids] > 0) do={ /ip/dhcp-server/lease remove $n1ids }
:local n2ids [/ip/dhcp-server/lease find where mac-address=$n2mac]
:if ([:len $n2ids] > 0) do={ /ip/dhcp-server/lease remove $n2ids }
:if ([:len $n3mac] > 0) do={
    :local n3ids [/ip/dhcp-server/lease find where mac-address=$n3mac]
    :if ([:len $n3ids] > 0) do={ /ip/dhcp-server/lease remove $n3ids }
}

# 3) create static reservations
#    RouterOS 7 removed "add-arp" from the lease menu (it was a ROS 6 option);
#    ARP entries for the nodes are learned/created dynamically by the system.
/ip/dhcp-server/lease add address=$n1ip mac-address=$n1mac server=$dhcpServer comment="nuc1 k8s"
/ip/dhcp-server/lease add address=$n2ip mac-address=$n2mac server=$dhcpServer comment="nuc2 k8s"
/ip/dhcp-server/lease add address=$n3ip mac-address=$n3mac server=$dhcpServer comment="nuc3 k8s"

# 4) report
:put "Static DHCP reservations created:"
/ip/dhcp-server/lease print where comment~"k8s"

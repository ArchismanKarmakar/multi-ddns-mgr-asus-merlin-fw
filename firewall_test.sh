#!/bin/bash
# The firewall rules in a real kernel, with real connections, in a network
# namespace of their own. Run as root:   unshare -n firewall_test.sh
#
# needs: iptables iproute2 netcat-openbsd python3
HERE=$(dirname "$(readlink -f "$0")"); W=$(mktemp -d); mkdir -p "$W/run"
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "${W:?}"' EXIT
[ "$(ip -o link | grep -vc "LOOPBACK\|NOARP")" = 0 ] || { echo "run it as: unshare -n $0" >&2; exit 2; }
pass=0 fail=0
ip link set lo up; ip addr add 198.51.100.1/32 dev lo; ip addr add 10.9.9.9/32 dev lo; ip addr add 198.51.100.9/32 dev lo
for p in 443 8443 80 23460 9000; do python3 -c "
import socket
s=socket.create_server(('', $p))
while 1: c,_=s.accept(); c.close()" & done; sleep 1
fw() { MULTIDDNS_LIB=1 MULTIDDNS_BASE="$W" MULTIDDNS_RUN="$W/run" sh -c 'nvram() { :; }; logger() { :; }; . "$0/multiddns.sh"; defaults; ENABLED=1; '"$1"'; fw_apply; get fw.state' "$HERE"; }
# t WANTED WHAT FROM-PORT ADDRESS PORT
n=0
t() { local r=dropped; nc -z -w1 -s 198.51.100.9 ${3:+-p "$3"} "$4" "$5" 2>/dev/null && r=open
	if [ "$r" = "$1" ]; then pass=$((pass + 1)); echo "  ok    $2: $r"; else fail=$((fail + 1)); echo "  FAIL  $2: $r"; fi; }
before=$(iptables -S; ip6tables -S)
iptables -A INPUT -p tcp --dport 9000 -j ACCEPT; echo "state: $(fw :)"; iptables -S | sed 's/^/        /'
t open    "ours, HTTPS to a public address" 23400 198.51.100.1 443
t dropped "ours, to a private address" 23401 10.9.9.9 443
t dropped "ours, not HTTPS" 23402 198.51.100.1 80
t dropped "ours, another HTTPS port" 23403 198.51.100.1 8443
t dropped "somebody connecting to our ports" "" 198.51.100.1 23460
t open    "others, HTTPS" "" 198.51.100.1 443
t open    "others, to a private address" "" 10.9.9.9 443
t open    "others, HTTP" "" 198.51.100.1 80
t open    "others, port just below ours" 23399 10.9.9.9 80
t open    "others, port just above ours" 23600 10.9.9.9 80
fw 'S1_PROVIDER=custom S1_URL=https://x:8443/' >/dev/null
t open    "ours, the port of an update URL" 23404 198.51.100.1 8443
fw FIREWALL=0 >/dev/null; iptables -D INPUT -p tcp --dport 9000 -j ACCEPT
if [ "$before" = "$(iptables -S; ip6tables -S)" ]; then pass=$((pass + 1)); echo "  ok    off: every rule is as it was"; else fail=$((fail + 1)); echo "  FAIL  rules are left"; iptables -S; fi
echo; echo "$pass passed, $fail failed"; [ "$fail" = 0 ]

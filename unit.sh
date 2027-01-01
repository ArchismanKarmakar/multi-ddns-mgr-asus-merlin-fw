#!/bin/sh
# Unit tests for the control script: settings, and what is let through. No root needed.
# Usage: unit.sh   (or: busybox sh unit.sh)
HERE=$(dirname "$(readlink -f "$0")")
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export MULTIDDNS_LIB=1 MULTIDDNS_BASE="$T" MULTIDDNS_RUN="$T/run" MULTIDDNS_SCRIPTS="$T/scripts"
nvram() { :; }
logger() { :; }
. "$HERE/multiddns.sh"
mkdir -p "$T/run"
pass=0 fail=0
eq() {
	if [ "$2" = "$3" ]; then pass=$((pass + 1))
	else fail=$((fail + 1)); echo "FAIL $1: expected '$3', got '$2'"; fi
}
ok()  { if ( eval "$2" ) >/dev/null 2>&1; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL $1"; fi; }
nok() { if ( eval "$2" ) >/dev/null 2>&1; then fail=$((fail + 1)); echo "FAIL $1"; else pass=$((pass + 1)); fi; }

for h in a.b name.dedyn.io _x.example.org A-1.example; do ok "host $h" "is_host '$h'"; done
for h in '' a .a.b a..b a.b. -a.b 'a b.c' 'a;b.c' '$(id).b' 'a/b.c'; do nok "host '$h'" "is_host '$h'"; done
for k in ENABLED FIREWALL S1_TOKEN S8_HOST4; do ok "key $k" "is_key $k"; done
for k in PATH S0_ON S9_ON S1_X S1_ON_ S11_ON '' 'S1_ON;id'; do nok "key '$k'" "is_key '$k'"; done

defaults
set_svc() { svc_empty 1; for kv in "$@"; do eval "S1_${kv%%=*}=\${kv#*=}"; done; }
p() { eq "$1" "$(svc_problem 1)" "$2"; }
set_svc PROVIDER=desec HOST4=a.b HOST6=a.b TOKEN=t; p "good" ""
set_svc PROVIDER=desec HOST4=a.b; p "no token" "enter the token"
set_svc PROVIDER=desec TOKEN=t; p "no host" "enter a host name"
set_svc PROVIDER=evil HOST4=a.b TOKEN=t; p "provider" "unknown provider evil"
set_svc PROVIDER=noip HOST4=a.b TOKEN=t; p "no user" "enter the user name and password"
set_svc PROVIDER=custom HOST4=a.b URL=http://x/; p "HTTP" "the update URL must start with https://"
set_svc PROVIDER=custom HOST4=a.b URL=https://x/; p "HTTPS" ""
set_svc PROVIDER=freedns HOST4=a.b HOST6=a.b TOKEN=t; p "FreeDNS" "FreeDNS has a token for each record: add IPv4 and IPv6 as two services"
set_svc PROVIDER=desec HOST4=a.b "TOKEN=$(printf 'a\tb')"; p "control characters" "only plain ASCII characters are possible"
set_svc PROVIDER=desec HOST4=a.b "TOKEN=$(printf '%0401d' 0)"; p "length" "a setting is too long"
for v in 'FORCE_DAYS=31' 'VERIFY_MIN=4' 'VERIFY_MIN=x' 'FIREWALL=2' 'IP4_SOURCE=lan' 'ENABLED='; do
	nok "global $v" "defaults; ${v%%=*}='${v#*=}'; [ -z \"\$(global_problem)\" ]"
done

defaults
set_svc PROVIDER=custom HOST4=a.b URL=https://x:8443/a ON=1
S2_PROVIDER=custom S2_URL='https://u:1@y:9443?z=:1' S2_ON=0 S3_PROVIDER=custom S3_URL=https://z/:7
eq "ports of update URLs, only if they are on" "$(https_ports | tr '\n' ' ')" "443 8443 "

# Any character comes through the page and the file as it is
odd='a b&c%"$(id)`x`\;=#'"'"
eq "encoding" "$(urldec "$(printf '%s' 'a%20b%26c%25%22%24%28id%29%60x%60%5C%3B%3D%23%27')")" "$odd"
defaults; set_svc PROVIDER=desec HOST4=a.b "TOKEN=$odd"; conf_write; defaults; conf_load
eq "settings file" "$S1_TOKEN" "$odd"
eq "private" "$(ls -l "$CONF" | cut -c1-10)" "-rw-------"
printf 'ENABLED=1\nS1_PROV' > "$CONF"; conf_load; eq "damaged: the last good one" "$S1_TOKEN$ENABLED" "${odd}0"
grep -q '^# end' "$CONF" && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL repaired"; }
printf 'FIREWALL=guard\n# end\n' > "$CONF"; conf_load; eq "older setting" "$FIREWALL" 1

echo "$pass passed, $fail failed"; [ "$fail" = 0 ]

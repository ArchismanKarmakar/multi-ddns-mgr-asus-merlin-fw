#!/bin/sh
#
# Multi DDNS Manager (ArchismanCoder) for Asuswrt-Merlin
# https://github.com/ArchismanKarmakar/multi-ddns-mgr-asus-merlin-fw
#
# The firmware keeps updating its own DDNS (ASUS or other), untouched. This keeps
# any number of other names at other providers up to date next to it, IPv4 and
# IPv6. Every service runs by itself: own state, own retries, in parallel. None
# of them waits for another one or for the firmware's.
#
# It is an entry in the server list of the router's DDNS page. The page is
# patched in memory (bind mount); nothing of the firmware is changed.
#
# Targets the BusyBox ash shipped with the firmware. No Entware needed.
#
# shellcheck shell=dash disable=SC3043,SC2034,SC2153,SC2154

VERSION="0.1.0"
PROJECT="multi-ddns-mgr-asus-merlin-fw"
NAME="multiddns"
TITLE="Multi DDNS Manager (ArchismanCoder)"

# Overridable so that the test suite can run the real script in a sandbox.
BASE_DIR="${MULTIDDNS_BASE:-/jffs/addons/$PROJECT}"
SCRIPTS_DIR="${MULTIDDNS_SCRIPTS:-/jffs/scripts}"
RUN_DIR="${MULTIDDNS_RUN:-/tmp/$NAME}"
OLD_DIR="${MULTIDDNS_OLD:-/jffs/addons/ddnsmgr}"	# what this was called before
CONF="$BASE_DIR/$NAME.conf"
SELF="$BASE_DIR/$NAME.sh"
INADYN_CACHE="${MULTIDDNS_INADYN:-/var/cache/inadyn}"

# Web UI (Asuswrt-Merlin addons API)
WWW="${MULTIDDNS_WWW:-/www}"
SETTINGS="${MULTIDDNS_SETTINGS:-/jffs/addons/custom_settings.txt}"
PAGE="Advanced_ASUSDDNS_Content.asp"
WEB_DIR="$WWW/user/$NAME"

HOOKS="services-start wan-event service-event"
GLOBALS="ENABLED IP4_SOURCE IP6_SOURCE WATCH_ASUS FORCE_DAYS"
FIELDS="PROVIDER HOST4 HOST6 USERNAME TOKEN URL MATCH"	# of a service
SLOTS="1 2 3 4 5 6 7 8"
PROVIDERS="desec cloudflare duckdns dynv6 dynu noip he ipv64 ydns freemyip freedns dyn custom"

VERIFY_EVERY=900	# look up the DNS records this often (seconds)
RESEND_EVERY=1800	# and send again at most this often if they are wrong
FATAL_WAIT=3600		# try a refused login again after this long
LOCK_MAX=600		# a lock this old was left behind

# ---------------------------------------------------------------- helpers --

now() { date +%s; }
have() { which "$1" >/dev/null 2>&1; }
is_uint() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; return 0; }
die() { logger -t "$NAME" "ERROR: $*"; echo "$NAME: error: $*" >&2; exit 1; }
# One line of state per file. Read without starting a process.
get() { local l; [ -f "$RUN_DIR/$1" ] && IFS= read -r l < "$RUN_DIR/$1" && printf '%s\n' "$l"; }
put() { printf '%s\n' "$2" > "$RUN_DIR/$1"; }
# clear FILE...: remove files from the run directory
clear() { local f; for f in "$@"; do rm -f "${RUN_DIR:?}/${f:?}"; done; }

# log TEXT: to the system log and to the list on the page
log() {
	logger -t "$NAME" "$*"
	[ -t 1 ] && echo "$NAME: $*"
	printf '%s  %s\n' "$(date '+%d %b %H:%M:%S')" "$*" >> "$RUN_DIR/history"
	return 0
}
history_trim() {
	[ -f "$RUN_DIR/history" ] && [ "$(wc -l < "$RUN_DIR/history")" -gt 60 ] || return 0
	tail -n 40 "$RUN_DIR/history" > "$RUN_DIR/history.$$" && mv "$RUN_DIR/history.$$" "$RUN_DIR/history"
}

# lock_take NAME SECONDS: one lock for each service, so that one that hangs
# never holds up another. $$ is the main process, which waits for all of them.
lock_take() {
	local dir="$RUN_DIR/$1.lock" n=0 pid t
	while ! mkdir "$dir" 2>/dev/null; do
		pid="" t=""; [ ! -f "$dir/info" ] || read -r pid t < "$dir/info"
		is_uint "$t" || t=$(date -r "$dir" +%s 2>/dev/null || echo 0)
		if [ $(( $(now) - t )) -ge "$LOCK_MAX" ] || { [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; }; then
			rm -rf "${dir:?}"; continue
		fi
		[ "$n" -lt "$2" ] || return 1
		n=$((n + 1)); sleep 1
	done
	echo "$$ $(now)" > "$dir/info"
}
lock_drop() { rm -rf "${RUN_DIR:?}/$1.lock"; }

is_ip4() {
	echo "$1" | awk -F. 'NF != 4 { exit 1 } { for (i = 1; i <= 4; i++) if ($i !~ /^[0-9]+$/ || $i > 255) exit 1 }'
}
is_ip6() { case "$1" in *[!0-9a-fA-F:]*|'') return 1 ;; *:*:*) return 0 ;; esac; return 1; }

# Not reachable from the internet: private, CGNAT, loopback, link-local
is_private4() {
	case "$1" in
		0.*|10.*|127.*|169.254.*|192.168.*) return 0 ;;
		172.1[6-9].*|172.2[0-9].*|172.3[01].*) return 0 ;;
		100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) return 0 ;;
	esac
	return 1
}

# full6 ADDR: written out, to compare two spellings of an address
full6() {
	echo "$1" | awk '{
		$0 = tolower($0); n = split($0, half, "::")
		a = split(half[1], l, ":"); b = n > 1 ? split(half[2], r, ":") : 0
		if (half[1] == "") a = 0
		if (n > 1 && half[2] == "") b = 0
		s = ""
		for (i = 1; i <= a; i++) s = s ":" substr("0000" l[i], length(l[i]) + 1)
		for (i = a + b; i < 8 && n > 1; i++) s = s ":0000"
		for (i = 1; i <= b; i++) s = s ":" substr("0000" r[i], length(r[i]) + 1)
		print substr(s, 2)
	}'
}

# ---------------------------------------------------------- configuration --

defaults() {
	local n k
	ENABLED=0 IP4_SOURCE=auto IP6_SOURCE=auto WATCH_ASUS=1 FORCE_DAYS=7
	for n in $SLOTS; do for k in $FIELDS; do eval "S${n}_$k="; done; done
}

# is_key NAME: a setting, or S<slot>_<field> of a service
is_key() {
	local n
	case " $GLOBALS " in *" $1 "*) return 0 ;; esac
	case "$1" in S[0-9]_*) ;; *) return 1 ;; esac
	n="${1%%_*}"; n="${n#S}"
	is_slot "$n" || return 1
	case " $FIELDS " in *" ${1#*_} "*) return 0 ;; esac
	return 1
}
is_slot() { case " $SLOTS " in *" ${1:-none} "*) return 0 ;; esac; return 1; }

conf_load() {
	local line
	defaults
	[ -f "$CONF" ] || return 0
	while IFS= read -r line || [ -n "$line" ]; do
		case "$line" in ''|'#'*) continue ;; *=*) ;; *) continue ;; esac
		is_key "${line%%=*}" && eval "${line%%=*}=\${line#*=}"
	done < "$CONF"
	return 0
}

conf_write() {
	local n k val
	mkdir -p "$BASE_DIR"
	( umask 077
	{
		echo "# $TITLE. TOKEN is a password: keep this file to yourself."
		for k in $GLOBALS; do eval "val=\$$k"; printf '%s=%s\n' "$k" "$val"; done
		for n in $(services); do
			for k in $FIELDS; do eval "val=\$S${n}_$k"; printf 'S%s_%s=%s\n' "$n" "$k" "$val"; done
		done
	} > "$CONF.new" ) && chmod 600 "$CONF.new" && mv "$CONF.new" "$CONF"
}

# services: the slots in use
services() { local n p; for n in $SLOTS; do eval "p=\$S${n}_PROVIDER"; [ -z "$p" ] || echo "$n"; done; }
free_slot() { local n p; for n in $SLOTS; do eval "p=\$S${n}_PROVIDER"; [ -n "$p" ] || { echo "$n"; return; }; done; return 1; }
# svc_load SLOT: its fields as PROVIDER, HOST4, ... and its number as S
svc_load() { local k; S="$1"; for k in $FIELDS; do eval "$k=\$S${1}_$k"; done; }
svc_empty() { local k; for k in $FIELDS; do eval "S${1}_$k="; done; }
svc_name() { echo "$PROVIDER ${HOST4:-$HOST6}"; }

is_host() {
	case "$1" in ''|*[!A-Za-z0-9._-]*|.*|-*|*..*|*.) return 1 ;; *.*) return 0 ;; esac
	return 1
}

# global_problem, svc_problem SLOT: what is wrong, nothing if all is fine
global_problem() {
	case "$ENABLED$WATCH_ASUS" in [01][01]) ;; *) echo "ENABLED and WATCH_ASUS must be 0 or 1"; return ;; esac
	case "$IP4_SOURCE" in auto|wan|web) ;; *) echo "IP4_SOURCE must be auto, wan or web"; return ;; esac
	case "$IP6_SOURCE" in auto|lan|wan) ;; *) echo "IP6_SOURCE must be auto, lan or wan"; return ;; esac
	is_uint "$FORCE_DAYS" && [ "$FORCE_DAYS" -le 30 ] || echo "FORCE_DAYS must be 0 to 30"
}
svc_problem() {
	local v S $FIELDS
	svc_load "$1"
	case " $PROVIDERS " in *" ${PROVIDER:-none} "*) ;; *) echo "unknown provider $PROVIDER"; return ;; esac
	for v in "$USERNAME" "$TOKEN" "$URL" "$MATCH"; do
		case "$v" in *[!\ -~]*) echo "only plain ASCII characters are possible"; return ;; esac
	done
	[ -z "$HOST4" ] || is_host "$HOST4" || { echo "bad host name for IPv4"; return; }
	[ -z "$HOST6" ] || is_host "$HOST6" || { echo "bad host name for IPv6"; return; }
	[ -n "$HOST4$HOST6" ] || { echo "enter a host name"; return; }
	case "$PROVIDER" in
		custom)
			case "$URL" in https://?*|http://?*) ;; '') echo "enter the update URL" ;;
				*) echo "the update URL must start with https:// or http://" ;; esac ;;
		noip|ydns|dyn) [ -n "$USERNAME" ] && [ -n "$TOKEN" ] || echo "enter the user name and password" ;;
		freedns)
			[ -z "$HOST4" ] || [ -z "$HOST6" ] || { echo "FreeDNS has a token for each record: add IPv4 and IPv6 as two services"; return; }
			[ -n "$TOKEN" ] || echo "enter the token" ;;
		*) [ -n "$TOKEN" ] || echo "enter the token" ;;
	esac
}

# -------------------------------------------------------------- addresses --

lan_if() { local i; i=$(nvram get lan_ifname); echo "${i:-br0}"; }

wan_unit() {
	local u
	for u in 0 1 2 3; do [ "$(nvram get "wan${u}_primary")" = 1 ] && { echo "$u"; return; }; done
	echo 0
}

web_ip4() {
	local u ip
	# The answer is kept for five minutes: other people's servers
	if [ "$(( $(now) - $(get web4.time || echo 0) ))" -lt 300 ] && [ -z "$FRESH" ]; then get web4; return; fi
	for u in https://api.ipify.org https://ipv4.icanhazip.com https://checkip.amazonaws.com; do
		ip=$(curl -4 -s --connect-timeout 8 --max-time 15 "$u" 2>/dev/null | tr -d ' \r\n')
		if is_ip4 "$ip" && ! is_private4 "$ip"; then
			put web4 "$ip"; now > "$RUN_DIR/web4.time"
			echo "$ip"; return
		fi
	done
}

# my_ip4: the address the internet sees, nothing while there is no connection
my_ip4() {
	local ip; ip=$(nvram get "wan$(wan_unit)_ipaddr")
	is_ip4 "$ip" && [ "$ip" != 0.0.0.0 ] || return 0
	case "$IP4_SOURCE" in
		wan) echo "$ip" ;;
		web) web_ip4 ;;
		*) if is_private4 "$ip"; then web_ip4; else echo "$ip"; fi ;;
	esac
}

# A public address of an interface that will stay: not temporary, not on its way out
if_ip6() {
	[ -n "$1" ] || return 0
	ip -6 addr show dev "$1" scope global 2>/dev/null | awk '
		$1 == "inet6" && !/deprecated|tentative|temporary|dadfailed/ {
			split($2, a, "/"); if (a[1] ~ /^[23]/) { print a[1]; exit }
		}'
}

wan6_if() { ip -6 route show default 2>/dev/null | sed -n 's/^default .*dev \([^ ]*\).*/\1/p' | sed -n 1p; }

my_ip6() {
	local ip="" wan; wan=$(wan6_if)
	[ -n "$wan" ] || return 0
	[ "$IP6_SOURCE" = wan ] || ip=$(if_ip6 "$(lan_if)")
	[ -n "$ip" ] || [ "$IP6_SOURCE" = lan ] || ip=$(if_ip6 "$wan")
	echo "$ip"
}

# dns_get HOST A|AAAA: the public DNS answer. "none" if there is no such record,
# nothing if it could not be asked. Over HTTPS, so that neither the router's
# cache nor a filter gets in between.
dns_get() {
	local u out type=1; [ "$2" = AAAA ] && type=28
	for u in https://cloudflare-dns.com/dns-query https://dns.google/resolve; do
		out=$(curl -s --connect-timeout 8 --max-time 15 -H 'accept: application/dns-json' "$u?name=$1&type=$2" 2>/dev/null | tr -d ' \r\n\t')
		case "$out" in *'"Status":0'*|*'"Status":3'*) ;; *) continue ;; esac
		out=$(echo "$out" | sed 's/},{/}\n{/g' | sed -n "s/.*\"type\":$type,.*\"data\":\"\([^\"]*\)\".*/\1/p" | sort | sed -n 1p)
		echo "${out:-none}"
		return
	done
}

same_ip() { [ "$1" = "$2" ] || { is_ip6 "$1" && is_ip6 "$2" && [ "$(full6 "$1")" = "$(full6 "$2")" ]; }; }

# -------------------------------------------------------------- providers --

# Settings go to curl on its standard input: arguments can be read by every
# process, and the token is a password.
q() { printf '%s' "$1" | sed 's/[\\"]/\\&/g'; }
opt() { printf '%s = "%s"\n' "$1" "$(q "$2")"; }
arg() { printf 'data-urlencode = "%s"\n' "$(q "$1=$2")"; }

# http: sends REQ. Sets CODE and BODY, returns curl's result.
http() {
	local rc
	CODE=$(printf '%s\n' "$REQ" | curl -sS -K - --connect-timeout 10 --max-time 30 -A "$NAME/$VERSION (Asuswrt-Merlin)" \
		-o "$RUN_DIR/$S.body" -w '%{http_code}' 2>"$RUN_DIR/$S.curl"); rc=$?
	if [ "$rc" = 6 ]; then
		# The router's own DNS does not work: ask a public one
		CODE=$(printf '%s\n' "$REQ" | curl -sS -K - --doh-url https://1.1.1.1/dns-query --connect-timeout 10 --max-time 30 \
			-A "$NAME/$VERSION (Asuswrt-Merlin)" -o "$RUN_DIR/$S.body" -w '%{http_code}' 2>"$RUN_DIR/$S.curl"); rc=$?
	fi
	BODY=$(head -c 6000 "$RUN_DIR/$S.body" 2>/dev/null | tr -d '\r\000')
	clear "$S.body"
	[ "$rc" = 0 ] || ERR="no connection: $(sed -n '1s/^curl: ([0-9]*) //p' "$RUN_DIR/$S.curl")"
	return "$rc"
}

# Results: 0 done, 1 try again soon, 2 pointless until something is changed.
# ERR says why. An empty address means: leave that record alone.
result() { ERR="$2"; return "$1"; }
answer() { printf '%s' "$BODY" | tr '\n' ' ' | cut -c1-120; }

refused() {
	case "$CODE" in
		401|403) result 2 "the provider refused the login ($CODE)" ;;
		429) result 1 "the provider asks for fewer updates (429)" ;;
		4*) result 2 "the provider refused the update ($CODE): $(answer)" ;;
		*) result 1 "the provider had a problem ($CODE): $(answer)" ;;
	esac
}

# The answers of the dyndns2 protocol
dyndns2() {
	case "$BODY" in
		'good 127.0.0.1'*) result 2 "the provider ignored the update" ;;
		good*|nochg*) return 0 ;;
		badauth*) result 2 "wrong user name or password" ;;
		nohost*|notfqdn*|numhost*) result 2 "the provider does not know this host name" ;;
		abuse*|!donator*|badagent*) result 2 "the provider refused the update: $(answer)" ;;
		911*|dnserr*) result 1 "the provider has a problem: $(answer)" ;;
		*) refused ;;
	esac
}

push_desec() {
	REQ=$(opt url https://update.dedyn.io/; echo get; opt header "Authorization: Token $TOKEN"
	  arg hostname "$1"; arg myipv4 "${2:-preserve}"; arg myipv6 "${3:-preserve}")
	http || return 1
	[ "$CODE" = 404 ] && { result 2 "deSEC does not know this host name"; return; }
	case "$CODE $BODY" in '200 good'*) return 0 ;; esac
	refused
}

push_dynv6() {
	REQ=$(opt url https://dynv6.com/api/update; echo get; arg hostname "$1"; arg token "$TOKEN"
	  [ -z "$2" ] || arg ipv4 "$2"; [ -z "$3" ] || arg ipv6 "$3")
	http || return 1
	case "$BODY" in *'addresses updated'*|*'addresses unchanged'*) return 0 ;; esac
	refused
}

push_duckdns() {
	# With an empty "ip" DuckDNS takes the address we connect from. An IPv6
	# address is fine in "ip" as well.
	REQ=$(opt url https://www.duckdns.org/update; echo get; arg domains "${1%.duckdns.org}"; arg token "$TOKEN"
	  arg ip "${2:-$3}"; [ -z "$2" ] || [ -z "$3" ] || arg ipv6 "$3")
	http || return 1
	case "$BODY" in OK*) return 0 ;; KO*) result 2 "DuckDNS refused the update: check the host name and token"; return ;; esac
	refused
}

push_dynu() {
	REQ=$(opt url https://api.dynu.com/nic/update; echo get; arg hostname "$1"; arg myip "${2:-no}"; arg myipv6 "${3:-no}"
	  [ -z "$USERNAME" ] || arg username "$USERNAME"; arg password "$TOKEN")
	http || return 1
	dyndns2
}

push_noip() {
	local ips="$2"; [ -z "$3" ] || ips="${ips:+$ips,}$3"
	REQ=$(opt url https://dynupdate.no-ip.com/nic/update; echo get; opt user "$USERNAME:$TOKEN"
	  arg hostname "$1"; arg myip "$ips")
	http || return 1
	dyndns2
}

# Providers that take one address at a time
push_he() {
	local ip
	for ip in $2 $3; do
		REQ=$(opt url https://dyn.dns.he.net/nic/update; echo get; arg hostname "$1"; arg password "$TOKEN"; arg myip "$ip")
		http || return 1
		dyndns2 || return
	done
}

push_ydns() {
	local ip
	for ip in $2 $3; do
		REQ=$(opt url https://ydns.io/api/v1/update/; echo get; opt user "$USERNAME:$TOKEN"; arg host "$1"; arg ip "$ip")
		http || return 1
		dyndns2 || return
	done
}

push_freemyip() {
	local ip
	for ip in $2 $3; do
		REQ=$(opt url https://freemyip.com/update; echo get; arg domain "$1"; arg token "$TOKEN"; arg myip "$ip")
		http || return 1
		case "$BODY" in OK*) ;; ERROR*) result 2 "freemyip.com refused the update: check the host name and token"; return ;; *) refused; return ;; esac
	done
}

push_freedns() {
	local u="$TOKEN"
	# The token, or the whole update URL that the FreeDNS page shows
	case "$u" in *'update.php?'*) u="${u##*'update.php?'}" ;; esac
	# It goes in as it is: FreeDNS takes the query itself for the token
	case "$u" in *[!A-Za-z0-9+/=_.:-]*) result 2 "this is not a FreeDNS update token"; return ;; esac
	REQ=$(opt url "https://freedns.afraid.org/dynamic/update.php?$u&address=${2:-$3}"; echo globoff)
	http || return 1
	case "$BODY" in
		*Updated*|*'has not changed'*) return 0 ;;
		*ERROR*) result 2 "FreeDNS refused the update: $(answer)"; return ;;
	esac
	refused
}

push_ipv64() {
	REQ=$(opt url https://ipv64.net/nic/update; echo get; arg key "$TOKEN"; arg domain "$1"; arg output min
	  [ -z "$2" ] || arg ip "$2"; [ -z "$3" ] || arg ip6 "$3")
	http || return 1
	dyndns2
}

push_dyn() {
	local ips="$2"; [ -z "$3" ] || ips="${ips:+$ips,}$3"
	REQ=$(opt url https://members.dyndns.org/v3/update; echo get; opt user "$USERNAME:$TOKEN"
	  arg hostname "$1"; arg myip "$ips")
	http || return 1
	dyndns2
}

CF=https://api.cloudflare.com/client/v4
# cf PATH [METHOD JSON]
cf() {
	REQ=$(opt url "$CF/$1"; opt header "Authorization: Bearer $TOKEN"
	  [ -z "$2" ] || { opt request "$2"; opt header 'Content-Type: application/json'; opt data "$3"; })
	http
}
cf_id() { printf '%s' "$BODY" | grep -o '"id": *"[a-f0-9]\{32\}"' | sed -n '1s/.*"\([a-f0-9]*\)"$/\1/p'; }
cf_ok() { case "$BODY" in *'"success":true'*|*'"success": true'*) return 0 ;; esac; refused; }

cf_one() { # HOST TYPE IP
	local zone id d="$1"
	zone=$(get "$S.zone.$1")
	while [ -z "$zone" ]; do
		case "$d" in *.*) ;; *) result 2 "the token cannot see a Cloudflare zone for $1"; return ;; esac
		cf "zones?name=$d" || return 1
		cf_ok || return
		zone=$(cf_id); d="${d#*.}"
	done
	put "$S.zone.$1" "$zone"
	cf "zones/$zone/dns_records?type=$2&name=$1" || return 1
	cf_ok || { clear "$S.zone.$1"; cf_ok; return; }
	# A proxied name answers with Cloudflare's addresses: nothing to verify
	case "$BODY" in *'"proxied":true'*|*'"proxied": true'*) : > "$RUN_DIR/$S.proxied.$1" ;; *) clear "$S.proxied.$1" ;; esac
	id=$(cf_id)
	if [ -n "$id" ]; then
		cf "zones/$zone/dns_records/$id" PATCH "{\"content\":\"$3\"}" || return 1
	else
		cf "zones/$zone/dns_records" POST "{\"type\":\"$2\",\"name\":\"$1\",\"content\":\"$3\",\"ttl\":60,\"proxied\":false}" || return 1
	fi
	cf_ok
}

push_cloudflare() {
	if [ -n "$2" ]; then cf_one "$1" A "$2" || return; fi
	if [ -n "$3" ]; then cf_one "$1" AAAA "$3" || return; fi
	return 0
}

urlenc() {
	printf '%s' "$1" | awk 'BEGIN { for (i = 1; i < 128; i++) ord[sprintf("%c", i)] = i }
		{ for (i = 1; i <= length($0); i++) { c = substr($0, i, 1); printf "%s", (c ~ /[A-Za-z0-9._~-]/) ? c : sprintf("%%%02X", ord[c]) } }'
}
urldec() {
	printf '%s' "$1" | awk '{
		while (i = index($0, "%")) {
			h = tolower(substr($0, i + 1, 2))
			n = (index("0123456789abcdef", substr(h, 1, 1)) - 1) * 16 + index("0123456789abcdef", substr(h, 2, 1)) - 1
			printf "%s%c", substr($0, 1, i - 1), n
			$0 = substr($0, i + 3)
		}
		printf "%s", $0
	}'
}
# fill TEXT NAME VALUE: replace every {NAME}
fill() {
	local t="$1" out=""
	while :; do
		case "$t" in *"{$2}"*) out="$out${t%%"{$2}"*}$3"; t="${t#*"{$2}"}" ;; *) break ;; esac
	done
	printf '%s' "$out$t"
}

push_custom() {
	local u="$URL"
	u=$(fill "$u" host "$(urlenc "$1")"); u=$(fill "$u" ip4 "$2"); u=$(fill "$u" ip6 "$3")
	u=$(fill "$u" user "$(urlenc "$USERNAME")"); u=$(fill "$u" token "$(urlenc "$TOKEN")")
	REQ=$(opt url "$u"; echo globoff; case "$URL" in *'{user}'*|*'{token}'*) ;; *) [ -z "$USERNAME" ] || opt user "$USERNAME:$TOKEN" ;; esac)
	http || return 1
	if [ -n "$MATCH" ]; then
		printf '%s' "$BODY" | grep -qiE -- "$MATCH" && return 0
		case "$CODE" in 2*) result 1 "unexpected answer: $(answer)"; return ;; esac
	else
		case "$BODY" in badauth*|nohost*|notfqdn*|abuse*|911*|dnserr*|'good 127.0.0.1'*) dyndns2; return ;; KO*) result 2 "refused: $(answer)"; return ;; esac
		case "$CODE" in 2*) return 0 ;; esac
	fi
	refused
}

# --------------------------------------------------------------- a service --
# Everything here works on the service that svc_load has loaded. Its state is in
# files that start with its number.

# fail_wait: how long to wait after the N-th failure in a row
fail_wait() { case "$1" in 1) echo 60 ;; 2) echo 120 ;; 3|4) echo 300 ;; *) echo 900 ;; esac; }

# want N HOST IP: does the record for IPv4 (N=4) or IPv6 (N=6) have to be sent?
want() {
	local age
	[ -n "$2" ] && [ -n "$3" ] || return 1
	[ -n "$FRESH" ] && return 0
	[ "$(get "$S.sent$1")" = "$PROVIDER $2 $3" ] || return 0
	age=$(( $(now) - $(get "$S.time$1" || echo 0) ))
	[ "$FORCE_DAYS" = 0 ] || [ "$age" -lt $((FORCE_DAYS * 86400)) ] || return 0
	[ -f "$RUN_DIR/$S.wrong$1" ] && [ "$age" -ge "$RESEND_EVERY" ]
}

push() { "push_$PROVIDER" "$@"; }

sent() { # N HOST IP
	if [ "$(get "$S.sent$1")" = "$PROVIDER $2 $3" ]; then
		[ ! -f "$RUN_DIR/$S.wrong$1" ] || log "$PROVIDER: $2 was wrong in the DNS, sent $3 again"
	else log "$PROVIDER: $2 is now $3"; fi
	put "$S.sent$1" "$PROVIDER $2 $3"
	put "$S.time$1" "$(now)"
	clear "$S.wrong$1"
	put "$S.verify" $(( $(now) + 120 ))	# look at the result in two minutes
}

# svc_update IP4 IP6: send what has changed
svc_update() {
	local ip4="$1" ip6="$2" do4="" do6="" t rc=0 n key
	t=$(now)
	want 4 "$HOST4" "$ip4" && do4="$ip4"
	want 6 "$HOST6" "$ip6" && do6="$ip6"
	if [ -z "$do4$do6" ]; then clear "$S.fails" "$S.next" "$S.error"; return 0; fi
	# After a failure wait a while, unless the addresses are new
	key="$PROVIDER $HOST4 $ip4 $HOST6 $ip6"
	if [ -z "$FRESH" ] && [ "$(get "$S.tried")" = "$key" ] && [ "$t" -lt "$(get "$S.next" || echo 0)" ]; then return 1; fi
	[ "$(get "$S.tried")" = "$key" ] || clear "$S.fails"
	put "$S.tried" "$key"

	ERR=""
	if [ "$HOST4" = "$HOST6" ]; then
		# One name for both. Some providers drop what is not mentioned.
		push "$HOST4" "$ip4" "$ip6" || rc=$?
		if [ "$rc" = 0 ]; then
			[ -z "$ip4" ] || sent 4 "$HOST4" "$ip4"
			[ -z "$ip6" ] || sent 6 "$HOST6" "$ip6"
		fi
	else
		if [ -n "$do4" ]; then
			push "$HOST4" "$ip4" "" || rc=$?
			[ "$rc" != 0 ] || sent 4 "$HOST4" "$ip4"
		fi
		if [ -n "$do6" ]; then
			n=0; push "$HOST6" "" "$ip6" || n=$?
			[ "$n" != 0 ] || sent 6 "$HOST6" "$ip6"
			[ "$n" -le "$rc" ] || rc=$n
		fi
	fi
	if [ "$rc" = 0 ]; then clear "$S.fails" "$S.next" "$S.error"; return 0; fi
	n=$(get "$S.fails" || echo 0); n=$((n + 1)); put "$S.fails" "$n"
	if [ "$rc" = 2 ]; then put "$S.next" $((t + FATAL_WAIT)); else put "$S.next" $((t + $(fail_wait "$n"))); fi
	[ "$(get "$S.error")" = "$ERR" ] && [ -z "$FRESH" ] || log "$(svc_name): not updated: $ERR"
	put "$S.error" "$ERR"
	return 1
}

# check_dns FILE HOST TYPE IP: records the answer. Fails if it is not IP.
check_dns() {
	local a
	[ -n "$2" ] || { clear "$1"; return 0; }
	a=$(dns_get "$2" "$3")
	[ -n "$a" ] || return 0		# could not ask, says nothing
	put "$1" "$a"
	[ -z "$4" ] || same_ip "$a" "$4"
}

verify_one() { # N HOST TYPE IP
	if check_dns "$S.dns$1" "$2" "$3" "$4" || [ -f "$RUN_DIR/$S.proxied.$2" ]; then clear "$S.wrong$1"
	# Only once we have sent it ourselves
	elif [ "$(get "$S.sent$1")" = "$PROVIDER $2 $4" ]; then : > "$RUN_DIR/$S.wrong$1"; fi
}

# due NAME: is it time to ask the DNS again?
due() {
	local t; t=$(now)
	[ -n "$FRESH" ] || [ "$t" -ge "$(get "$1.verify" || echo 0)" ] || return 1
	put "$1.verify" $((t + VERIFY_EVERY))
}

svc_run() { # SLOT IP4 IP6
	svc_load "$1"
	lock_take "$S" "${WAIT:-0}" || return 0	# still busy from a minute ago
	trap 'clear "$S.body"; lock_drop "$S"; exit 1' INT TERM HUP
	svc_update "$2" "$3"
	if due "$S"; then
		verify_one 4 "$HOST4" A "$2"
		verify_one 6 "$HOST6" AAAA "$3"
	fi
	lock_drop "$S"
}

# ----------------------------------------------------- the firmware's own DDNS --
# Only ever looked at. If the DNS has an old address for it, the firmware is told
# to update it, the same as its own watchdog does.

asus_host() { [ "$(nvram get ddns_enable_x)" = 1 ] && nvram get ddns_hostname_x; }

asus_run() { # IP4
	local host n t
	lock_take asus "${WAIT:-0}" || return 0
	trap 'lock_drop asus; exit 1' INT TERM HUP
	host=$(asus_host)
	if ! is_host "$host"; then clear asus.dns4 asus.dns6 asus.bad asus.verify
	else
		[ "$(get asus.name)" = "$host" ] || { put asus.name "$host"; clear asus.dns4 asus.dns6 asus.bad asus.verify; }
		! due asus || asus_check "$host" "$1"
	fi
	lock_drop asus
}

asus_check() { # HOST IP4
	local n t
	check_dns asus.dns6 "$1" AAAA ""
	if check_dns asus.dns4 "$1" A "$2"; then
		[ ! -f "$RUN_DIR/asus.bad" ] || log "router's own DDNS: $1 is right again"
		clear asus.bad
		return 0
	fi
	# With load balancing it may well be the other connection's address
	[ "$(nvram get wans_mode)" != lb ] || return 0
	n=$(get asus.bad || echo 0); n=$((n + 1)); put asus.bad "$n"
	# Twice in a row, so that it has had its chance
	[ "$WATCH_ASUS" = 1 ] && [ "$n" -ge 2 ] || return 0
	t=$(now); [ $((t - $(get asus.kick || echo 0))) -ge 3600 ] || return 0
	put asus.kick "$t"
	log "router's own DDNS: $1 says $(get asus.dns4) instead of $2, telling the firmware to update it"
	# Without its cache file the firmware updates even if it thinks nothing has changed
	rm -f "${INADYN_CACHE:?}/${1:?}.cache"
	service restart_ddns >/dev/null 2>&1
}

# -------------------------------------------------------------- all of them --

# do_check: from cron every minute. Costs nothing if nothing has changed.
do_check() {
	local ip4 ip6 n
	[ "$ENABLED" = 1 ] || return 0
	ip4=$(my_ip4); ip6=$(my_ip6)
	put ip4 "$ip4"; put ip6 "$ip6"
	if [ -n "$ip4$ip6" ]; then
		for n in $(services); do ( svc_run "$n" "$ip4" "$ip6" ) & done
		( asus_run "$ip4" ) &
		wait
	fi
	history_trim
	for n in $(services); do [ ! -f "$RUN_DIR/$n.error" ] || return 1; done
	return 0
}
check_now() { WAIT=90; do_check; }
send_all() { local n; FRESH=1; check_now; n=$?; FRESH=""; return "$n"; }

# forget SLOT...: start afresh after new settings
forget() {
	local n f
	for n in "$@"; do
		for f in "$RUN_DIR/$n".*; do [ ! -f "$f" ] || clear "${f##*/}"; done
	done
}

# ----------------------------------------------------------------- switch --

cron_on() { cru a "$NAME" "* * * * * $SELF check"; }

do_enable() {
	ENABLED=1; conf_write
	scripts_on; hooks_install; cron_on
	check_now
	return 0	# a provider that is down is not a wrong setting
}

do_disable() {
	ENABLED=0; conf_write
	cru d "$NAME" 2>/dev/null
	# shellcheck disable=SC2086
	forget $SLOTS asus
	return 0
}

scripts_on() {
	[ "$(nvram get jffs2_scripts)" != 1 ] || return 0
	nvram set jffs2_scripts=1
	nvram commit
	log "custom scripts have been enabled (jffs2_scripts=1)"
}

hooks_remove() {
	local h f
	for h in $HOOKS; do
		f="$SCRIPTS_DIR/$h"
		[ -f "$f" ] || continue
		sed -i "/# $NAME\$/d" "$f"
		# Remove the file only if nothing but the shebang is left
		grep -qv '^#!\|^[[:space:]]*$' "$f" || rm -f "${SCRIPTS_DIR:?}/${h:?}"
	done
}

hooks_install() {
	local h f tmp="$RUN_DIR/hook.tmp" line
	mkdir -p "$SCRIPTS_DIR"
	hooks_remove
	for h in $HOOKS; do
		f="$SCRIPTS_DIR/$h"
		line="[ -x $SELF ] && $SELF hook $h \"\$@\" & # $NAME"
		[ -s "$f" ] || echo '#!/bin/sh' > "$f"
		# Goes right below the shebang: existing scripts may end in "exit"
		if sed -n 1p "$f" | grep -q '^#!'; then { sed -n 1p "$f"; echo "$line"; sed 1d "$f"; } > "$tmp"
		else { echo '#!/bin/sh'; echo "$line"; cat "$f"; } > "$tmp"; fi
		cat "$tmp" > "$f"
		chmod 755 "$f"
	done
	clear hook.tmp
}

# ------------------------------------------------------------------ web UI --

web_supported() { nvram get rc_support | grep -q am_addons && [ -f "$WWW/$PAGE" ]; }

# Our copy of the page off, the firmware's back
web_release() {
	while grep -q "/user/$NAME/$NAME.js" "$WWW/$PAGE"; do umount "$WWW/$PAGE" 2>/dev/null || return 1; done
	return 0
}

# web_mount: add one line to the firmware's DDNS page. It is made from the page
# of the running firmware at every start, so it follows firmware updates.
web_mount() {
	local tag copy="$RUN_DIR/$PAGE"
	web_supported && [ -f "$BASE_DIR/$NAME.js" ] || return 1
	mkdir -p "$WEB_DIR" || return 1
	cmp -s "$BASE_DIR/$NAME.js" "$WEB_DIR/$NAME.js" || cp "$BASE_DIR/$NAME.js" "$WEB_DIR/$NAME.js"
	# Browsers keep scripts: a changed one needs a new address
	tag=$(md5sum < "$BASE_DIR/$NAME.js" | cut -c1-8)
	! grep -q "$NAME.js?v=$tag" "$WWW/$PAGE" || return 0
	web_release || return 1
	if ! grep -q 'id="ddns_server_x"' "$WWW/$PAGE" || [ "$(grep -c '</body>' "$WWW/$PAGE")" != 1 ]; then
		log "this firmware's DDNS page is not known, use the command line"; return 1
	fi
	sed "s#</body>#<script>var ${NAME}_settings = <% get_custom_settings(); %>;</script><script src=\"/user/$NAME/$NAME.js?v=$tag\"></script></body>#" \
		"$WWW/$PAGE" > "$copy.new" && chmod 644 "$copy.new" && mv "$copy.new" "$copy" || return 1
	mount -o bind "$copy" "$WWW/$PAGE"
}

web_unmount() {
	[ ! -f "$WWW/$PAGE" ] || web_release
	clear "$PAGE"
	rm -f "${WEB_DIR:?}/$NAME.js" "${WEB_DIR:?}/status.json"
	[ ! -d "$WEB_DIR" ] || rmdir "$WEB_DIR" 2>/dev/null
	return 0
}

# js TEXT: a JSON string. "<" would be run as a template by the web server.
js() {
	case "$1" in
		*[!A-Za-z0-9\ .:,_/=-]*) printf '"%s"' "$(printf '%s' "$1" | tr -d '\000-\037' | sed 's/[\\"<>]//g')" ;;
		*) printf '"%s"' "$1" ;;
	esac
}

web_status() {
	local out="$RUN_DIR/status.$$" sep="" line k v n S $FIELDS
	[ -d "$WEB_DIR" ] || return 0
	{
		printf '{"version":"%s","time":%s,"ip4":%s,"ip6":%s,"settings":{' "$VERSION" "$(now)" "$(js "$(get ip4)")" "$(js "$(get ip6)")"
		for k in $GLOBALS; do eval "v=\$$k"; printf '%s"%s":%s' "$sep" "$k" "$(js "$v")"; sep=,; done
		printf '},"asus":{"host":%s,"server":%s,"dns4":%s,"dns6":%s,"ipv6":%s},"services":[' "$(js "$(asus_host)")" \
			"$(js "$(nvram get ddns_server_x)")" "$(js "$(get asus.dns4)")" "$(js "$(get asus.dns6)")" "$(js "$(nvram get ddns_ipv6_update)")"
		sep=""
		for n in $(services); do
			svc_load "$n"
			printf '%s{"id":%s,"dns4":%s,"dns6":%s,"time4":%s,"time6":%s,"error":%s' "$sep" "$n" "$(js "$(get "$n.dns4")")" "$(js "$(get "$n.dns6")")" \
				"$(get "$n.time4" || echo 0)" "$(get "$n.time6" || echo 0)" "$(js "$(get "$n.error")")"
			[ ! -f "$RUN_DIR/$n.proxied.${HOST4:-$HOST6}" ] || printf ',"proxied":1'
			# The token itself never leaves the router
			printf ',"token":%s' "$([ -n "$TOKEN" ] && echo 1 || echo 0)"
			for k in $FIELDS; do
				[ "$k" != TOKEN ] || continue
				eval "v=\$$k"
				# As in a request, so that any character survives
				printf ',"%s":"%s"' "$k" "$(urlenc "$v")"
			done
			printf '}'; sep=,
		done
		printf '],"history":['; sep=""
		[ ! -f "$RUN_DIR/history" ] || while IFS= read -r line; do printf '%s%s' "$sep" "$(js "$line")"; sep=,; done < "$RUN_DIR/history"
		printf '],"result":%s}\n' "$(get result.json || echo null)"
	} > "$out"
	# First a copy on the same file system, then into place in one go
	cp "$out" "$WEB_DIR/status.$$" && mv "$WEB_DIR/status.$$" "$WEB_DIR/status.json"
	rm -f "$out"
}

web_result() { put result.json "{\"req\":\"$1\",\"error\":$(js "$2")}"; web_status; }

# web_apply: take over what the page has stored in custom_settings.txt.
#   REQUEST;KEY=value;...               settings
#   REQUEST;...;SLOT=n;PROVIDER=...     and a service, SLOT=new for a new one
#   REQUEST;ACTION=refresh|update|uninstall|remove<n>
# with everything unusual written as %XX.
web_apply() {
	local val req kv key p rest slot="" changed="" was="$ENABLED"
	val=$(sed -n "s/^${NAME}_cfg //p" "$SETTINGS" 2>/dev/null | sed -n 1p)
	[ -n "$val" ] || { web_status; return 0; }
	sed -i "/^${NAME}_cfg /d" "$SETTINGS"
	req="${val%%;*}"; rest="${val#*;}"
	is_uint "$req" || return 0
	case "$val" in *[!A-Za-z0-9_.%=\;~-]*) web_result "$req" "unexpected characters in the request"; return 1 ;; esac
	case "$rest" in
		ACTION=refresh) web_result "$req" ""; return 0 ;;
		ACTION=update)
			if [ "$ENABLED" = 1 ]; then send_all; web_result "$req" ""
			else web_result "$req" "Multi DDNS Manager is switched off"; fi
			return 0 ;;
		ACTION=uninstall) do_uninstall >/dev/null; return 0 ;;
		ACTION=remove*) do_remove "${rest#ACTION=remove}"; web_result "$req" ""; return 0 ;;
		ACTION=*) web_result "$req" "unknown action"; return 1 ;;
	esac
	while [ -n "$rest" ]; do
		kv="${rest%%;*}"
		case "$rest" in *\;*) rest="${rest#*;}" ;; *) rest="" ;; esac
		key="${kv%%=*}"
		if [ "$key" = SLOT ]; then
			slot="${kv#*=}"; [ "$slot" != new ] || slot=$(free_slot)
			is_slot "$slot" || { conf_load; web_result "$req" "no more services are possible"; return 1; }
			changed="$slot"; continue
		fi
		[ -z "$slot" ] || key="S${slot}_$key"
		is_key "$key" || { conf_load; web_result "$req" "unknown setting"; return 1; }
		p=$(urldec "${kv#*=}"; echo .); p="${p%.}"
		eval "$key=\$p"
	done
	p=$(global_problem); [ -n "$p" ] || [ -z "$changed" ] || p=$(svc_problem "$changed")
	if [ -n "$p" ]; then conf_load; web_result "$req" "$p"; return 1; fi
	[ -z "$changed" ] || forget "$changed"
	if [ "$ENABLED" = 1 ]; then do_enable
	elif [ "$was" = 1 ]; then do_disable
	else conf_write; fi
	# What the provider said about the service that was saved
	p=""; [ -z "$changed" ] || p=$(get "$changed.error")
	put result.json "{\"req\":\"$req\",\"error\":\"\",\"slot\":${changed:-0},\"provider\":$(js "$p")}"
	web_status
}

# ----------------------------------------------------- install and commands --

# take_over: settings of ddnsmgr, as this was called before. Both would update the same names.
take_over() {
	local line k
	[ -f "$OLD_DIR/ddnsmgr.sh" ] || return 0
	if [ ! -f "$CONF" ] && [ -f "$OLD_DIR/ddnsmgr.conf" ]; then
		while IFS= read -r line || [ -n "$line" ]; do
			k="${line%%=*}"
			case " $GLOBALS " in *" $k "*) eval "$k=\${line#*=}"; continue ;; esac
			case " $FIELDS " in *" $k "*) eval "S1_$k=\${line#*=}" ;; esac
		done < "$OLD_DIR/ddnsmgr.conf"
		if [ -n "$(global_problem)" ]; then defaults
		elif [ -n "$(svc_problem 1)" ]; then svc_empty 1
		else echo "The settings of ddnsmgr have been taken over."; fi
	fi
	sh "$OLD_DIR/ddnsmgr.sh" uninstall >/dev/null 2>&1
	rm -rf "${OLD_DIR:?}"
}

do_install() {
	local src f
	[ "$(nvram get jffs2_on)" = 0 ] && die "enable the JFFS partition first (Administration > System)"
	have curl || die "this firmware has no curl"
	mkdir -p "$BASE_DIR"
	src=$(readlink -f "$0")
	if [ "$src" != "$(readlink -f "$SELF" 2>/dev/null)" ]; then
		cp "$src" "$SELF.new" && mv "$SELF.new" "$SELF" || die "could not copy to $SELF"
		f="${src%/*}/$NAME.js"; [ ! -f "$f" ] || cp "$f" "$BASE_DIR/$NAME.js"
	fi
	chmod 755 "$SELF"
	take_over
	[ -f "$CONF" ] || conf_write
	scripts_on; hooks_install
	[ "$ENABLED" != 1 ] || cron_on
	echo "$TITLE $VERSION installed."
	if web_mount; then echo "Web page: Advanced Settings > WAN > DDNS. Choose \"$TITLE\" in the server list."
	else echo "It could not be added to the web page, use the command line."; fi
	web_status
	[ "$ENABLED" = 1 ] || echo "It is off. Set it up on the page, or see: $SELF help"
}

do_uninstall() {
	cru d "$NAME" 2>/dev/null
	hooks_remove
	web_unmount
	rm -rf "${BASE_DIR:?}" "${RUN_DIR:?}"
	echo "$TITLE removed. The router's own DDNS was not touched."
}

# assign PREFIX KEY=VALUE...: HOST= is short for HOST4= and HOST6=
assign() {
	local pre="$1" kv k; shift
	for kv in "$@"; do
		case "$kv" in ENABLED=*) die "use enable or disable" ;; *=*) ;; *) die "expected KEY=VALUE, not $kv" ;; esac
		k="${kv%%=*}"
		if [ -n "$pre" ] && [ "$k" = HOST ]; then eval "${pre}HOST4=\${kv#*=} ${pre}HOST6=\${kv#*=}"; continue; fi
		[ "$k" = "${k#S[0-9]_}" ] && is_key "$pre$k" || die "unknown setting $k"
		eval "$pre$k=\${kv#*=}"
	done
}

ask_token() { # SLOT
	local t
	printf 'Token or password (not shown): '
	stty -echo 2>/dev/null; IFS= read -r t; stty echo 2>/dev/null; echo
	[ -n "$t" ] || die "nothing entered, nothing changed"
	eval "S${1}_TOKEN=\$t"
}

svc_save() { # SLOT
	local p; p=$(svc_problem "$1"); [ -z "$p" ] || die "$p. Nothing was changed."
	conf_write; forget "$1"
	[ "$ENABLED" != 1 ] || check_now
}

do_add() {
	local n t; n=$(free_slot) || die "no more services are possible"
	[ $# -gt 0 ] || die "usage: add PROVIDER=... HOST=... (see: $SELF help)"
	assign "S${n}_" "$@"
	eval "t=\$S${n}_TOKEN\$S${n}_URL"; [ -n "$t" ] || ask_token "$n"
	svc_save "$n"
	echo "Service $n added."
}

do_set() {
	local p
	if is_slot "$1"; then
		eval "p=\$S${1}_PROVIDER"; [ -n "$p" ] || die "there is no service $1"
		p="$1"; shift; [ $# -gt 0 ] || die "usage: set $p KEY=VALUE ..."
		assign "S${p}_" "$@"; svc_save "$p"; return 0
	fi
	[ $# -gt 0 ] || die "usage: set [SERVICE] KEY=VALUE ..."
	assign "" "$@"
	p=$(global_problem); [ -z "$p" ] || die "$p. Nothing was changed."
	conf_write
	[ "$ENABLED" != 1 ] || check_now
	return 0
}

do_remove() {
	local p; is_slot "$1" || return 1
	eval "p=\$S${1}_PROVIDER"; [ -n "$p" ] || return 1
	svc_empty "$1"; conf_write; forget "$1"
}

do_settings() {
	local k v n
	for k in $GLOBALS; do eval "v=\$$k"; echo "$k=$v"; done
	for n in $(services); do
		echo "Service $n:"
		for k in $FIELDS; do eval "v=\$S${n}_$k"; [ "$k" != TOKEN ] || v=${v:+(set)}; [ -z "$v" ] || echo "  $k=$v"; done
	done
}

ago() { [ -z "$1" ] || echo " $(( ($(now) - $1) / 60 )) min ago"; }
do_status() {
	local n f h a S $FIELDS
	echo "$TITLE $VERSION - $([ "$ENABLED" = 1 ] && echo enabled || echo disabled)"
	echo "This connection: $(my_ip4) $(my_ip6)"
	h=$(asus_host)
	if [ -n "$h" ]; then echo "Router's own: $h ($(nvram get ddns_server_x)), the DNS says $(get asus.dns4) $(get asus.dns6)"
	else echo "Router's own: off (WAN > DDNS)"; fi
	for n in $(services); do
		svc_load "$n"
		echo "Service $n: $PROVIDER"
		for f in 4 6; do
			eval "h=\$HOST$f"; [ -n "$h" ] || continue
			a=$(get "$n.sent$f")
			echo "  IPv$f $h: sent ${a##* }$(ago "$(get "$n.time$f")"), the DNS says $(get "$n.dns$f")"
		done
		[ ! -f "$RUN_DIR/$n.error" ] || echo "  last error: $(get "$n.error")"
	done
	[ ! -f "$RUN_DIR/history" ] || { echo "Recent:"; tail -n 8 "$RUN_DIR/history" | sed 's/^/  /'; }
}

usage() {
	cat <<-EOF
	$TITLE $VERSION - more DDNS services next to the router's own

	  status                 addresses, all services, recent events
	  enable | disable       the switch
	  add KEY=VALUE ...      add a service, asks for the token if it is not given
	  set N KEY=VALUE ...    change service N
	  token N                enter its token or password, without showing it
	  remove N
	  set KEY=VALUE ...      change a general setting
	  settings               show all settings
	  update                 send everything again now
	  install | uninstall

	PROVIDER    $PROVIDERS
	HOST        host name for IPv4 and IPv6. Or HOST4 and HOST6, for one or different names
	USERNAME    for noip, ydns, dyn
	URL         for custom, with {host} {ip4} {ip6} {user} {token}

	General: IP4_SOURCE auto|wan|web, IP6_SOURCE auto|lan|wan, WATCH_ASUS 0|1, FORCE_DAYS 0-30
	EOF
}

main() {
	local cmd="${1:-help}" hook
	[ $# -gt 0 ] && shift
	umask 022
	mkdir -p "$RUN_DIR" && chmod 700 "$RUN_DIR"
	FRESH="" WAIT=0
	conf_load
	case "$cmd" in
		install) do_install ;;
		uninstall) do_uninstall ;;
		enable) do_enable; web_status; do_status ;;
		disable) do_disable; web_status ;;
		update) [ "$ENABLED" = 1 ] || die "it is switched off"; send_all; hook=$?; web_status; do_status; return "$hook" ;;
		check) do_check; hook=$?; web_status; return "$hook" ;;
		add) do_add "$@"; web_status ;;
		set) do_set "$@"; web_status ;;
		token) is_slot "$1" || die "usage: token N"; ask_token "$1"; svc_save "$1"; web_status ;;
		remove) do_remove "$1" || die "there is no service $1"; web_status ;;
		settings) do_settings ;;
		status) do_status ;;
		hook)
			hook="$1"; shift
			case "$hook" in
				services-start) [ "$ENABLED" != 1 ] || cron_on; web_mount; do_check; web_status ;;
				wan-event) [ "$2" = connected ] && [ "$ENABLED" = 1 ] && { cron_on; sleep 3; check_now; web_status; } ;;
				# Every service the firmware restarts ends up here
				service-event) [ "$2" != "$NAME" ] || web_apply ;;
			esac ;;
		version) echo "$VERSION" ;;
		help|-h|--help) usage ;;
		*) usage; exit 1 ;;
	esac
}

# The tests load this file for its functions only.
[ "${MULTIDDNS_LIB:-0}" = 1 ] || main "$@"

#!/bin/sh
#
# multiddns - Multi DDNS Manager (ArchismanCoder) for Asuswrt-Merlin
# https://github.com/ArchismanKarmakar/multi-ddns-mgr-asus-merlin-fw
#
#  * Keeps DDNS names at several providers up to date at the same time, IPv4 and
#    IPv6, next to the router's own DDNS. Each has a switch.
#  * The router's own (ASUS) DDNS is shown, and left to the firmware.
#  * Firewall rules for the connections that it makes itself, and no others.
#
# This script is the command line, the web page's other half and the installer.
# The work is done by a small daemon, multiddnsd, written in C.
#
# Targets the BusyBox ash shipped with the firmware. No Entware needed.
#
# shellcheck shell=dash disable=SC3043,SC2034,SC2153,SC2154

VERSION="0.1.0"
PROJECT="multi-ddns-mgr-asus-merlin-fw"
NAME="multiddns"
TITLE="Multi DDNS Manager (ArchismanCoder)"
# The multiddnsd that belongs to this script, set by build.sh. Installing looks
# for it, so that a mix of old and new files can never end up on the router.
BIN_MD5="9d1dbe93032f4204c496e14ead29ffa8"
BIN_MD5="${MULTIDDNS_BIN_MD5:-$BIN_MD5}"
URL_NEW="${MULTIDDNS_URL:-https://github.com/ArchismanKarmakar/$PROJECT/archive/refs/heads/main.tar.gz}"

# Overridable so that the test suite can run the real script in a sandbox.
BASE_DIR="${MULTIDDNS_BASE:-/jffs/addons/$PROJECT}"
SCRIPTS_DIR="${MULTIDDNS_SCRIPTS:-/jffs/scripts}"
RUN_DIR="${MULTIDDNS_RUN:-/tmp/$NAME}"
OLD_DIR="${MULTIDDNS_OLD:-/jffs/addons/ddnsmgr}"	# what this was called before
CONF="$BASE_DIR/$NAME.conf"
SELF="$BASE_DIR/$NAME.sh"
BIN="$BASE_DIR/${NAME}d"

# Web UI (Asuswrt-Merlin addons API)
WWW="${MULTIDDNS_WWW:-/www}"
SETTINGS="${MULTIDDNS_SETTINGS:-/jffs/addons/custom_settings.txt}"
PAGE="Advanced_ASUSDDNS_Content.asp"
WEB_DIR="$WWW/user/$NAME"

HOOKS="services-start firewall-start service-event"
GLOBALS="ENABLED IP4_SOURCE IP6_SOURCE FORCE_DAYS VERIFY_MIN FIREWALL"
FIELDS="ON PROVIDER HOST4 HOST6 USERNAME TOKEN URL MATCH"	# of a service
SLOTS="1 2 3 4 5 6 7 8"
PROVIDERS="desec cloudflare duckdns dynv6 dynu noip he ipv64 ydns freemyip freedns dyn custom"

# ---------------------------------------------------------------- helpers --

log() { logger -t "$NAME" "$*"; [ -t 1 ] && echo "$NAME: $*"; return 0; }
die() { logger -t "$NAME" "ERROR: $*"; echo "$NAME: error: $*" >&2; exit 1; }
have() { which "$1" >/dev/null 2>&1; }
is_uint() { case "$1" in ''|*[!0-9]*|??????????*) return 1 ;; esac; return 0; }
# One line of state per file. Read without starting a process.
get() { local l; [ -f "$RUN_DIR/$1" ] && IFS= read -r l < "$RUN_DIR/$1" && printf '%s\n' "$l"; }
put() { printf '%s\n' "$2" > "$RUN_DIR/$1"; }
# clear FILE...: remove files from the run directory
clear() { local f; for f in "$@"; do rm -f "${RUN_DIR:?}/${f:?}"; done; }

# lock_take [SECONDS]: one at a time may change settings or rules
lock_take() {
	local n=0 pid
	while ! mkdir "$RUN_DIR/lock" 2>/dev/null; do
		pid=$(cat "$RUN_DIR/lock/pid" 2>/dev/null)
		# Left behind by a killed process
		if [ "$n" -ge 2 ] && { [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; }; then rm -rf "${RUN_DIR:?}/lock"; continue; fi
		[ "$n" -lt "${1:-150}" ] || return 1
		n=$((n + 1)); sleep 1
	done
	echo "$$" > "$RUN_DIR/lock/pid"
	trap 'rm -rf "${RUN_DIR:?}/lock"' EXIT
	trap 'exit 1' INT TERM HUP
}

# ---------------------------------------------------------- configuration --

defaults() {
	local n k
	ENABLED=0 IP4_SOURCE=auto IP6_SOURCE=auto FORCE_DAYS=7 VERIFY_MIN=15 FIREWALL=1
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
	local line file="$CONF"
	defaults
	# The last line is always there, except after a power cut in the wrong moment
	[ ! -f "$CONF" ] || grep -q '^# end' "$CONF" || [ ! -f "$CONF.good" ] || file="$CONF.good"
	[ -f "$file" ] || return 0
	while IFS= read -r line || [ -n "$line" ]; do
		case "$line" in ''|'#'*) continue ;; *=*) ;; *) continue ;; esac
		is_key "${line%%=*}" && eval "${line%%=*}=\${line#*=}"
	done < "$file"
	case "$FIREWALL" in off) FIREWALL=0 ;; guard|strict) FIREWALL=1 ;; esac	# as it was called once
	[ "$file" = "$CONF" ] || { log "the settings were damaged, using the last good ones"; conf_write; }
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
		echo "# end"
	} > "$CONF.new" ) && chmod 600 "$CONF.new" && cp -p "$CONF.new" "$CONF.good" && mv "$CONF.new" "$CONF" ||
		die "could not write $CONF, is /jffs full?"
}

# services: the slots in use. active: those that are switched on
services() { local n p; for n in $SLOTS; do eval "p=\$S${n}_PROVIDER"; [ -z "$p" ] || echo "$n"; done; }
active() { local n o; for n in $(services); do eval "o=\$S${n}_ON"; [ "$o" = 0 ] || echo "$n"; done; }
free_slot() { local n p; for n in $SLOTS; do eval "p=\$S${n}_PROVIDER"; [ -n "$p" ] || { echo "$n"; return; }; done; return 1; }
is_service() { is_slot "$1" && services | grep -qx "$1"; }
# svc_load SLOT: its fields as PROVIDER, HOST4, ...
svc_load() { local k; for k in $FIELDS; do eval "$k=\$S${1}_$k"; done; }
svc_empty() { local k; for k in $FIELDS; do eval "S${1}_$k="; done; }

is_host() {
	case "$1" in ''|*[!A-Za-z0-9._-]*|.*|-*|*..*|*.) return 1 ;; *.*) [ "${#1}" -le 253 ]; return ;; esac
	return 1
}

# global_problem, svc_problem SLOT: what is wrong, nothing if all is fine
global_problem() {
	case "$ENABLED$FIREWALL" in [01][01]) ;; *) echo "ENABLED and FIREWALL must be 0 or 1"; return ;; esac
	case "$IP4_SOURCE" in auto|wan|web) ;; *) echo "IP4_SOURCE must be auto, wan or web"; return ;; esac
	case "$IP6_SOURCE" in auto|lan|wan) ;; *) echo "IP6_SOURCE must be auto, lan or wan"; return ;; esac
	is_uint "$FORCE_DAYS" && [ "$FORCE_DAYS" -le 30 ] || { echo "FORCE_DAYS must be 0 to 30"; return; }
	is_uint "$VERIFY_MIN" && [ "$VERIFY_MIN" -ge 5 ] && [ "$VERIFY_MIN" -le 60 ] || echo "VERIFY_MIN must be 5 to 60"
}
svc_problem() {
	local v ON PROVIDER HOST4 HOST6 USERNAME TOKEN URL MATCH
	svc_load "$1"
	case "$ON" in ''|0|1) ;; *) echo "ON must be 0 or 1"; return ;; esac
	case " $PROVIDERS " in *" ${PROVIDER:-none} "*) ;; *) echo "unknown provider $PROVIDER"; return ;; esac
	for v in "$USERNAME" "$TOKEN" "$URL" "$MATCH"; do
		case "$v" in *[!\ -~]*) echo "only plain ASCII characters are possible"; return ;; esac
	done
	[ "${#USERNAME}" -le 200 ] && [ "${#TOKEN}" -le 400 ] && [ "${#URL}" -le 900 ] && [ "${#MATCH}" -le 200 ] || { echo "a setting is too long"; return; }
	[ -z "$HOST4" ] || is_host "$HOST4" || { echo "bad host name for IPv4"; return; }
	[ -z "$HOST6" ] || is_host "$HOST6" || { echo "bad host name for IPv6"; return; }
	[ -n "$HOST4$HOST6" ] || { echo "enter a host name"; return; }
	case "$PROVIDER" in
		custom)
			# Never in the clear: there is a password in it
			case "$URL" in https://?*) ;; '') echo "enter the update URL" ;;
				*) echo "the update URL must start with https://" ;; esac ;;
		noip|ydns|dyn) [ -n "$USERNAME" ] && [ -n "$TOKEN" ] || echo "enter the user name and password" ;;
		freedns)
			[ -z "$HOST4" ] || [ -z "$HOST6" ] || { echo "FreeDNS has a token for each record: add IPv4 and IPv6 as two services"; return; }
			[ -n "$TOKEN" ] || echo "enter the token" ;;
		*) [ -n "$TOKEN" ] || echo "enter the token" ;;
	esac
}

# ----------------------------------------------------------------- daemon --

daemon_up() { "$BIN" -c "$RUN_DIR" status >/dev/null 2>&1; }
# tell COMMAND [SLOT]: waits until it is done, prints what the provider said
tell() { "$BIN" -c "$RUN_DIR" "$@" 2>/dev/null; }

daemon_start() {
	local n=0
	"$BIN" "$RUN_DIR" "$CONF" "$WEB_DIR" </dev/null >/dev/null 2>"$RUN_DIR/start.err" || return 1
	until daemon_up; do n=$((n + 1)); [ "$n" -lt 8 ] || return 1; sleep 1; done
}

daemon_stop() {
	local pid n=0; pid=$(get pid)
	is_uint "$pid" && grep -q "${NAME}d" "/proc/$pid/cmdline" 2>/dev/null || return 0
	kill "$pid" 2>/dev/null
	while kill -0 "$pid" 2>/dev/null; do
		n=$((n + 1)); [ "$n" -lt 5 ] || { kill -9 "$pid" 2>/dev/null; break; }
		sleep 1
	done
	clear pid ctl
}

# daemon_sync [SLOT]: running with these settings. Waits for that service.
daemon_sync() {
	if daemon_up; then tell reload "${1:-0}"; return 0; fi
	daemon_stop
	daemon_start || { log "${NAME}d does not start: $(get start.err)"; echo "${NAME}d does not start, see the system log"; return 1; }
	tell reload "${1:-0}"
	return 0
}

# --------------------------------------------------------------- firewall --
# For the connections that multiddnsd makes, and nothing else: they come from
# ports of their own (LOCAL_PORTS in multiddnsd.h), by which the rules know them.
# No other packet ever gets into these chains, and the firmware's rules are not
# changed. Out, it is HTTPS to public addresses. In, it is the answers to that.

PORTS="23400:23599"
CHAIN=MULTIDDNS

fw_tables() { echo iptables; have ip6tables && echo ip6tables; }

fw_off() { # TABLE
	local n c
	for c in INPUT OUTPUT; do
		while n=$("$1" -nL "$c" --line-numbers 2>/dev/null | awk '$2 ~ /^MULTIDDNS/ { print $1; exit }') && [ -n "$n" ]; do
			"$1" -D "$c" "$n" || break
		done
	done
	for c in "${CHAIN}_IN" "${CHAIN}_OUT" "$CHAIN"; do "$1" -F "$c" 2>/dev/null; "$1" -X "$c" 2>/dev/null; done
	return 0
}

# https_ports: 443, and others if an update URL of an active service has one
https_ports() {
	local n u p
	{
		echo 443
		for n in $(active); do
			eval "p=\$S${n}_PROVIDER u=\$S${n}_URL"; [ "$p" = custom ] || continue
			u="${u#https://}"; u="${u%%[/?#]*}"; u="${u##*@}"
			case "$u" in *:*) u="${u##*:}"; is_uint "$u" && echo "$u" ;; esac
		done
	} | sort -un
}

fw_on() { # TABLE
	local t="$1" p d
	"$t" -N "${CHAIN}_OUT" && "$t" -N "${CHAIN}_IN" || return 1
	# Never to a private address: then somebody has tampered with the DNS
	if [ "$t" = iptables ]; then
		for d in 0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 224.0.0.0/3; do
			"$t" -A "${CHAIN}_OUT" -d "$d" -j DROP || return 1
		done
		for p in $(https_ports); do "$t" -A "${CHAIN}_OUT" -p tcp --dport "$p" -j RETURN || return 1; done
	else
		for p in $(https_ports); do "$t" -A "${CHAIN}_OUT" -d 2000::/3 -p tcp --dport "$p" -j RETURN || return 1; done
	fi
	"$t" -A "${CHAIN}_OUT" -j DROP || return 1
	"$t" -A "${CHAIN}_IN" -m state --state ESTABLISHED,RELATED -j RETURN || return 1
	"$t" -A "${CHAIN}_IN" -j DROP || return 1
	"$t" -I OUTPUT 1 -p tcp --sport "$PORTS" -j "${CHAIN}_OUT" && "$t" -I INPUT 1 -p tcp --dport "$PORTS" -j "${CHAIN}_IN"
}

fw_apply() {
	local t state=off was
	was=$(get fw.state)
	if ! have iptables; then put fw.state unsupported; return 0; fi
	for t in $(fw_tables); do fw_off "$t"; done
	if [ "$ENABLED$FIREWALL" = 11 ]; then
		state=on
		for t in $(fw_tables); do fw_on "$t" 2>/dev/null || { fw_off "$t"; state=failed; }; done
		put fw.ports "$(https_ports | tr '\n' ' ')"
	fi
	put fw.state "$state"
	[ "$state" != failed ] || [ "$was" = failed ] || log "the firewall rules could not be added"
	return 0
}

# fw_check: put them back if something has removed them
fw_check() {
	local t c ok=1
	[ "$(get fw.state)" != unsupported ] || return 0
	if [ "$ENABLED$FIREWALL" = 11 ]; then
		[ "$(get fw.state)" = on ] && [ "$(get fw.ports)" = "$(https_ports | tr '\n' ' ')" ] || ok=0
		for t in $(fw_tables); do for c in INPUT OUTPUT; do
			"$t" -nL "$c" 2>/dev/null | grep -q "^$CHAIN" || ok=0
		done; done
		[ "$ok" = 1 ] || fw_apply
		put fw.dropped "$(for t in $(fw_tables); do for c in IN OUT; do "$t" -nvxL "${CHAIN}_$c" 2>/dev/null; done; done | awk '$3 == "DROP" { n += $1 } END { print n + 0 }')"
	elif [ "$(get fw.state)" != off ]; then fw_apply; fi
}

# ----------------------------------------------------------------- switch --

# Only looks after the daemon and the rules
cron_on() { cru a "$NAME" "* * * * * $SELF check"; }

# do_enable [SLOT]: on, or the new settings if it is on. Prints what the provider said.
do_enable() {
	ENABLED=1; conf_write
	scripts_on; hooks_install; cron_on
	fw_apply
	daemon_sync "$1"
}

do_disable() {
	ENABLED=0; conf_write
	cru d "$NAME" 2>/dev/null
	daemon_stop
	fw_apply
	clear sent
}

do_check() {
	[ "$ENABLED" = 1 ] || return 0
	fw_check
	daemon_up && return 0
	log "${NAME}d was not running, starting it"
	daemon_sync >/dev/null
}

# sync [SLOT]: after any change of the settings
sync() { if [ "$ENABLED" = 1 ]; then do_enable "$1"; else conf_write; fi; }

scripts_on() {
	[ "$(nvram get jffs2_scripts)" != 1 ] || return 0
	nvram set jffs2_scripts=1
	nvram commit
	log "custom scripts have been enabled (jffs2_scripts=1)"
}

hooks_remove() {
	local h f
	for h in $HOOKS wan-event; do	# the last one was used once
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
	rm -f "${WEB_DIR:?}/$NAME.js" "${WEB_DIR:?}/status.json" "${WEB_DIR:?}/report.json"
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
	[ -d "$WEB_DIR" ] || return 0
	[ "$ENABLED" = 1 ] && daemon_up || "$BIN" -s "$RUN_DIR" "$CONF" "$WEB_DIR"
}

web_result() { # REQUEST ERROR [PROVIDER'S ERROR] [REPORT]
	put result.json "{\"req\":\"$1\",\"error\":$(js "$2"),\"provider\":$(js "$3"),\"report\":$(js "$4")}"
	web_status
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

# web_apply: take over what the page has stored in custom_settings.txt.
#   REQUEST;KEY=value;...               settings
#   REQUEST;...;SLOT=n;PROVIDER=...     and a service, SLOT=new for a new one
#   REQUEST;S<n>_ON=0|1;...             switches services
#   REQUEST;ACTION=sendall|send<n>|remove<n>
#   REQUEST;ACTION=refresh|doctor|checkupdate|update|restart|reset|clearlog|uninstall
# with everything unusual written as %XX.
web_apply() {
	local val req kv key p rest n slot="" changed="" switched="" was="$ENABLED"
	val=$(sed -n "s/^${NAME}_cfg //p" "$SETTINGS" 2>/dev/null | sed -n 1p)
	[ -n "$val" ] || { web_status; return 0; }
	sed -i "/^${NAME}_cfg /d" "$SETTINGS"
	req="${val%%;*}"; rest="${val#*;}"
	case "$req" in ''|*[!0-9]*) return 0 ;; esac
	case "$val" in *[!A-Za-z0-9_.%=\;~-]*) web_result "$req" "unexpected characters in the request"; return 1 ;; esac
	case "$rest" in
		ACTION=refresh) web_result "$req"; return 0 ;;
		ACTION=clearlog) clear history; web_result "$req"; return 0 ;;
		ACTION=sendall)
			if [ "$ENABLED" = 1 ]; then tell send 0 >/dev/null; web_result "$req"
			else web_result "$req" "Multi DDNS Manager is switched off"; fi
			return 0 ;;
		ACTION=send*)
			n="${rest#ACTION=send}"
			if [ "$ENABLED" = 1 ] && active | grep -qx "$n"; then web_result "$req" "" "$(tell send "$n")"
			else web_result "$req" "this service is switched off"; fi
			return 0 ;;
		ACTION=doctor) do_doctor >/dev/null; cp "$RUN_DIR/report.json" "$WEB_DIR/report.json"; web_result "$req"; return 0 ;;
		ACTION=checkupdate)
			if p=$(do_update check 2>"$RUN_DIR/err"); then web_result "$req" "" "" "$p"
			else web_result "$req" "$(tail -n 1 "$RUN_DIR/err")"; fi
			return 0 ;;
		ACTION=restart)
			if [ "$ENABLED" = 1 ]; then daemon_stop; web_result "$req" "" "$(do_enable)"
			else web_result "$req" "Multi DDNS Manager is switched off"; fi
			return 0 ;;
		ACTION=reset) do_reset >/dev/null; web_result "$req"; return 0 ;;
		ACTION=update)
			if p=$(do_update 2>"$RUN_DIR/err"); then web_result "$req" "" "" "$(echo "$p" | tail -n 1)"
			else web_result "$req" "$(tail -n 1 "$RUN_DIR/err")"; fi
			return 0 ;;
		ACTION=uninstall) do_uninstall >/dev/null; return 0 ;;
		ACTION=remove*) do_remove "${rest#ACTION=remove}"; web_result "$req"; return 0 ;;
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
		if [ -n "$slot" ]; then key="S${slot}_$key"
		else case "$key" in
			S[0-9]_ON) p="${key%_ON}"; switched="$switched ${p#S}" ;;
			S[0-9]_*) key=none ;;
		esac; fi
		is_key "$key" || { conf_load; web_result "$req" "unknown setting"; return 1; }
		p=$(urldec "${kv#*=}"; echo .); p="${p%.}"
		eval "$key=\$p"
	done
	p=$(global_problem)
	for key in $changed $switched; do [ -n "$p" ] || p=$(svc_problem "$key"); done
	if [ -n "$p" ]; then conf_load; web_result "$req" "$p"; return 1; fi
	if [ "$ENABLED" = 1 ]; then p=$(do_enable "$changed")
	elif [ "$was" = 1 ]; then do_disable
	else conf_write; fi
	web_result "$req" "" "$p"
}

# ----------------------------------------------------- install and commands --

# bin_matches FILE: is it the one made for this script?
bin_matches() { [ -f "$1" ] && { [ "$BIN_MD5" = any ] || [ "$(md5sum < "$1" | cut -d' ' -f1)" = "$BIN_MD5" ]; }; }

# put_file FROM TO: replace it, even while it is in use
put_file() { cp "$1" "$2.new" && mv "$2.new" "$2" || die "could not write $2, is /jffs full?"; }

# all_files DIRECTORY: to compare two versions
all_files() { cat "$1/$NAME.sh" "$1/$NAME.js" "$1/${NAME}d" 2>/dev/null | md5sum; }

# do_update [check]: fetch the latest version and install it over this one, or only look
do_update() {
	local tmp="${RUN_DIR:?}/update" dir before rc=0
	before=$(all_files "$BASE_DIR")
	rm -rf "${tmp:?}"; mkdir -p "$tmp"
	if ! curl -fsSL --proto '=https' --tlsv1.2 --connect-timeout 15 --max-time 180 "$URL_NEW" -o "$tmp/new.tar.gz" 2>"$RUN_DIR/curl.err"; then
		echo "could not download it: $(sed -n 1p "$RUN_DIR/curl.err")" >&2; rc=1
	elif ! tar xzf "$tmp/new.tar.gz" -C "$tmp" 2>/dev/null; then
		echo "the download is damaged, nothing was changed" >&2; rc=1
	else
		for dir in "$tmp"/*/; do [ -f "$dir$NAME.sh" ] && break; done
		if [ ! -f "$dir$NAME.sh" ] || ! sh -n "$dir$NAME.sh" 2>/dev/null; then
			echo "the download is not usable, nothing was changed" >&2; rc=1
		elif [ "$1" = check ]; then
			if [ "$before" = "$(all_files "${dir%/}")" ]; then echo "This is the latest version."; else echo "There is an update on GitHub."; fi
		else sh "$dir$NAME.sh" install >/dev/null || rc=1; fi
	fi
	rm -rf "${tmp:?}"
	[ "$rc" = 0 ] || return 1
	[ "$1" != check ] || return 0
	if [ "$before" = "$(all_files "$BASE_DIR")" ]; then echo "It was the latest version already, installed again."; else echo "Updated to the latest version."; fi
}

# take_over: settings of ddnsmgr, as this was called before. Both would update the same names.
take_over() {
	local line k
	[ -f "$OLD_DIR/ddnsmgr.sh" ] || return 0
	if [ ! -f "$CONF" ] && [ -f "$OLD_DIR/ddnsmgr.conf" ]; then
		while IFS= read -r line || [ -n "$line" ]; do
			k="${line%%=*}"
			case " $GLOBALS " in *" $k "*) eval "$k=\${line#*=}"; continue ;; esac
			case " $FIELDS " in *" $k "*) eval "S1_ON=1 S1_$k=\${line#*=}" ;; esac
		done < "$OLD_DIR/ddnsmgr.conf"
		if [ -n "$(global_problem)" ]; then defaults
		elif [ -n "$(svc_problem 1)" ]; then svc_empty 1
		else echo "The settings of ddnsmgr have been taken over."; fi
	fi
	sh "$OLD_DIR/ddnsmgr.sh" uninstall >/dev/null 2>&1
	rm -rf "${OLD_DIR:?}"
}

do_install() {
	local src dir
	[ "$(nvram get jffs2_on)" = 0 ] && die "enable the JFFS partition first (Administration > System)"
	have curl || die "this firmware has no curl"
	src=$(readlink -f "$0"); dir="${src%/*}"
	bin_matches "$dir/${NAME}d" || die "${NAME}d is missing or from another version. Nothing was changed. Download all files again."
	mkdir -p "$BASE_DIR"
	if [ "$src" != "$(readlink -f "$SELF" 2>/dev/null)" ]; then
		put_file "$src" "$SELF"
		put_file "$dir/${NAME}d" "$BIN"
		[ ! -f "$dir/$NAME.js" ] || put_file "$dir/$NAME.js" "$BASE_DIR/$NAME.js"
	fi
	chmod 755 "$SELF" "$BIN"
	"$BIN" -version >/dev/null 2>&1 || die "${NAME}d does not run on this router"
	take_over
	[ -z "$(global_problem)" ] || defaults
	# What is running is still the old one. Started again below.
	daemon_stop
	echo "$TITLE $VERSION installed."
	if [ "$ENABLED" = 1 ]; then do_enable >/dev/null
	else conf_write; scripts_on; hooks_install; fi
	if web_mount; then echo "Web page: Advanced Settings > WAN > DDNS. Choose \"$TITLE\" in the server list."
	else echo "It could not be added to the web page, use the command line."; fi
	web_status
	[ "$ENABLED" = 1 ] || echo "It is off. Set it up on the page, or see: $SELF help"
}

do_uninstall() {
	cru d "$NAME" 2>/dev/null
	ENABLED=0
	daemon_stop; fw_apply
	hooks_remove
	web_unmount
	rm -rf "${BASE_DIR:?}" "${RUN_DIR:?}"
	echo "$TITLE removed. The router's own DDNS was not touched."
}

do_reset() { do_disable; defaults; conf_write; clear history; echo "All settings are back to the defaults, and it is off."; }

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

said() { [ -z "$1" ] || echo "Saved, but the provider was not updated: $1"; }

svc_save() { # SLOT
	local p; p=$(svc_problem "$1"); [ -z "$p" ] || die "$p. Nothing was changed."
	said "$(sync "$1")"
}

do_add() {
	local n t; n=$(free_slot) || die "no more services are possible"
	[ $# -gt 0 ] || die "usage: add PROVIDER=... HOST=... (see: $SELF help)"
	assign "S${n}_" ON=1 "$@"
	eval "t=\$S${n}_TOKEN\$S${n}_URL"; [ -n "$t" ] || ask_token "$n"
	svc_save "$n"
	echo "Service $n added."
}

do_set() {
	local p
	if is_slot "$1"; then
		is_service "$1" || die "there is no service $1"
		p="$1"; shift; [ $# -gt 0 ] || die "usage: set $p KEY=VALUE ..."
		assign "S${p}_" "$@"; svc_save "$p"; return 0
	fi
	[ $# -gt 0 ] || die "usage: set [SERVICE] KEY=VALUE ..."
	assign "" "$@"
	p=$(global_problem); [ -z "$p" ] || die "$p. Nothing was changed."
	sync >/dev/null
}

do_switch() { is_service "$1" || return 1; eval "S${1}_ON=$2"; said "$(sync "$1")"; } # SLOT 0|1
do_remove() { is_service "$1" || return 1; svc_empty "$1"; sync >/dev/null; }

do_settings() {
	local k v n
	for k in $GLOBALS; do eval "v=\$$k"; echo "$k=$v"; done
	for n in $(services); do
		echo "Service $n:"
		for k in $FIELDS; do eval "v=\$S${n}_$k"; [ "$k" != TOKEN ] || v=${v:+(set)}; [ -z "$v" ] || echo "  $k=$v"; done
	done
}

do_status() {
	local n f h S ON PROVIDER HOST4 HOST6 USERNAME TOKEN URL MATCH
	echo "$TITLE $VERSION - $([ "$ENABLED" = 1 ] && { daemon_up && echo running || echo "enabled, but not running"; } || echo off)"
	h=$(get fw.state); echo "Firewall for its connections: ${h:-off}"
	web_status
	if [ "$ENABLED" = 1 ] && [ -f "$WEB_DIR/status.json" ]; then
		sed -n 's/^.*"ip4":"\([^"]*\)","ip6":"\([^"]*\)".*$/This connection: \1 \2/p' "$WEB_DIR/status.json"
		sed -n 's/^.*"asus":{"on":1,"name":"\([^"]*\)","server":"\([^"]*\)","ipv6":"[^"]*","dns4":"\([^"]*\)","dns6":"\([^"]*\)".*$/Router'"'"'s own: \1 (\2), the DNS says \3 \4/p' "$WEB_DIR/status.json"
	fi
	for n in $(services); do
		svc_load "$n"
		h="$HOST4"; [ "$HOST4" = "$HOST6" ] || h="${HOST4:--} (IPv4) ${HOST6:--} (IPv6)"
		if [ "$ON" = 0 ]; then echo "Service $n: $PROVIDER $h, switched off"; continue; fi
		echo "Service $n: $PROVIDER $h"
		[ "$ENABLED" = 1 ] && [ -f "$WEB_DIR/status.json" ] || continue
		sed 's/{"id":/\n&/g' "$WEB_DIR/status.json" | sed -n "s/^{\"id\":$n,.*\"dns4\":\"\([^\"]*\)\",\"dns6\":\"\([^\"]*\)\",\"error\":\"\([^\"]*\)\".*\$/  the DNS says \1 \2\n  last error: \3/p" | grep -v 'last error: $'
	done
	[ ! -f "$RUN_DIR/history" ] || { echo "Recent:"; tail -n 8 "$RUN_DIR/history" | sed 's/^/  /'; }
}

# yn WHAT 0|1 HINT: one line of the report, also for the page
yn() {
	printf '  %-50s %s\n' "$1" "$([ "$2" = 1 ] && echo yes || echo "NO - $3")"
	printf '%s{"what":%s,"ok":%s,"hint":%s}' "$SEP" "$(js "$1")" "$2" "$(js "$3")" >> "$RUN_DIR/report.new"
	SEP=","; [ "$2" = 1 ] || BAD=1
}
yes() { if "$@" >/dev/null 2>&1; then echo 1; else echo 0; fi; }
svc_error() { # SLOT
	sed 's/{"id":/\n&/g' "$WEB_DIR/status.json" 2>/dev/null | sed -n "s/^{\"id\":$1,.*\"dns6\":\"[^\"]*\",\"error\":\"\([^\"]*\)\".*/\1/p"
}
hooks_there() { local h; for h in $HOOKS; do grep -q "# $NAME\$" "$SCRIPTS_DIR/$h" 2>/dev/null || return 1; done; }

do_doctor() {
	local n e free model S ON PROVIDER HOST4 HOST6 USERNAME TOKEN URL MATCH
	BAD=0 SEP=""; web_status
	model="$(nvram get productid) $(nvram get buildno)_$(nvram get extendno)"
	echo "$TITLE $VERSION on $model"
	printf '{"title":%s,"items":[' "$(js "$TITLE $VERSION on $model")" > "$RUN_DIR/report.new"
	yn "Daemon and script belong together" "$(yes bin_matches "$BIN")" "update it"
	yn "Daemon runs on this router" "$(yes "$BIN" -version)" "please report the model"
	yn "JFFS and custom scripts are on" "$([ "$(nvram get jffs2_on)$(nvram get jffs2_scripts)" = 11 ] && echo 1 || echo 0)" "switch them on under Administration - System"
	free=$(df -k "$BASE_DIR" 2>/dev/null | awk 'END { print $(NF - 2) }')
	yn "Free space in /jffs" "$(is_uint "$free" && [ "$free" -lt 600 ] && echo 0 || echo 1)" "only $free KB, updating needs 600"
	yn "Starts with the router" "$(yes hooks_there)" "update it"
	yn "On the DDNS page" "$(yes grep -q "/user/$NAME/" "$WWW/$PAGE")" "run: refresh"
	yn "Clock is set" "$([ "$(date +%Y)" -ge 2024 ] && echo 1 || echo 0)" "no certificate can be checked before that"
	yn "HTTPS to the internet" "$(yes curl -s --proto '=https' --max-time 15 -o /dev/null https://1.1.1.1/)" "nothing can be updated at the moment"
	if [ "$ENABLED" = 1 ]; then
		yn "Daemon is running" "$(yes daemon_up)" "restart it"
		yn "Checked every minute" "$(cru l 2>/dev/null | grep -q "#$NAME#" && echo 1 || echo 0)" "restart it"
		[ "$FIREWALL" = 0 ] || yn "Firewall rules for its connections" "$([ "$(get fw.state)" = on ] && echo 1 || echo 0)" "$(get fw.state)"
		for n in $(active); do
			svc_load "$n"; e=$(svc_error "$n")
			yn "Service $n: $PROVIDER ${HOST4:-$HOST6}" "$([ -z "$e" ] && echo 1 || echo 0)" "$e"
		done
		[ -n "$(active)" ] || yn "There is a service" 0 "add one, or switch one on"
	else yn "Switched on" 0 "nothing is updated"; fi
	echo "]}" >> "$RUN_DIR/report.new"; mv "$RUN_DIR/report.new" "$RUN_DIR/report.json"
	return "$BAD"
}

# do_backup FILE, do_restore FILE: all settings, tokens included
do_backup() {
	[ -n "$1" ] || die "usage: backup FILE"
	( umask 077; cp "$CONF" "$1" ) 2>/dev/null && chmod 600 "$1" || die "could not write $1"
	echo "Saved in $1. The tokens are in it: keep it to yourself."
}
do_restore() {
	local p n keep="$CONF"
	[ -f "$1" ] || die "usage: restore FILE"
	grep -q '^# end' "$1" || die "this is not a complete backup. Nothing was changed."
	CONF="$1"; conf_load; CONF="$keep"
	p=$(global_problem)
	for n in $(services); do [ -n "$p" ] || { p=$(svc_problem "$n"); p="${p:+service $n: $p}"; }; done
	[ -z "$p" ] || die "$p. Nothing was changed."
	if [ "$ENABLED" = 1 ]; then do_enable >/dev/null; else do_disable; fi
	echo "The settings are back, $(services | grep -c .) services."
}

usage() {
	cat <<-EOF
	$TITLE $VERSION - DDNS at several providers, next to the router's own

	  status                 addresses, all services, recent events
	  enable | disable       the switch
	  add KEY=VALUE ...      add a service, asks for the token if it is not given
	  set N KEY=VALUE ...    change service N
	  on N | off N           switch service N
	  send [N]               send service N, or all, again now
	  token N                enter its token or password, without showing it
	  del N                  remove service N
	  set KEY=VALUE ...      change a general setting
	  settings               show all settings

	Maintenance
	  doctor                 checks everything, and says what is wrong
	  update check           is there a newer version on GitHub?
	  update                 installs it, settings are kept
	  refresh                puts the page and its status in order
	  restart                starts the daemon, the rules and the hooks again
	  log | clearlog         recent events
	  backup FILE            saves all settings, restore FILE brings them back
	  reset                  back to the defaults, without any service
	  install | uninstall

	PROVIDER    $PROVIDERS
	HOST        host name for IPv4 and IPv6. Or HOST4 and HOST6, for one or different names
	USERNAME    for noip, ydns, dyn
	URL         for custom, with {host} {ip4} {ip6} {user} {token}

	General: IP4_SOURCE auto|wan|web, IP6_SOURCE auto|lan|wan, FORCE_DAYS 0-30,
	         VERIFY_MIN 5-60, FIREWALL 0|1
	EOF
}

main() {
	local cmd="${1:-help}" hook e
	[ $# -gt 0 ] && shift
	umask 022
	mkdir -p "$RUN_DIR" && chmod 700 "$RUN_DIR"
	conf_load
	case "$cmd" in
		install|uninstall|enable|disable|add|set|on|off|token|del|restart|reset|refresh|restore)
			# The installer that an update starts is part of it
			[ -n "$MULTIDDNS_LOCKED" ] || lock_take || die "busy, try again later"
			conf_load ;;
		update) lock_take || die "busy, try again later"; export MULTIDDNS_LOCKED=1 ;;
	esac
	case "$cmd" in
		install) do_install ;;
		uninstall) do_uninstall ;;
		update) case "$1" in ''|check) ;; *) die "usage: update [check]" ;; esac; do_update "$1" || exit 1 ;;
		refresh) web_mount || echo "It could not be added to the web page."; web_status; echo "Done." ;;
		log) cat "$RUN_DIR/history" 2>/dev/null || echo "Nothing yet" ;;
		clearlog) clear history; web_status ;;
		backup) do_backup "$1" ;;
		restore) do_restore "$1"; web_status ;;
		enable) do_enable >/dev/null; do_status ;;
		disable) do_disable; web_status ;;
		restart) [ "$ENABLED" = 1 ] || die "it is switched off"; daemon_stop; do_enable >/dev/null; do_status ;;
		reset) do_reset; web_status ;;
		check) lock_take 5 || exit 0; conf_load; do_check ;;
		send)
			[ "$ENABLED" = 1 ] || die "it is switched off"
			[ -z "$1" ] || active | grep -qx "$1" || die "service $1 is not on"
			e=$(tell send "${1:-0}"); [ -z "$e" ] || echo "Not updated: $e"; do_status ;;
		add) do_add "$@"; web_status ;;
		set) do_set "$@"; web_status ;;
		token) is_service "$1" || die "usage: token N"; ask_token "$1"; svc_save "$1"; web_status ;;
		on) do_switch "$1" 1 || die "there is no service $1"; web_status ;;
		off) do_switch "$1" 0 || die "there is no service $1"; web_status ;;
		del) do_remove "$1" || die "there is no service $1"; web_status ;;
		settings) do_settings ;;
		status) do_status ;;
		doctor) do_doctor || exit 1 ;;
		hook)
			hook="$1"; shift
			case "$hook" in
				services-start)
					lock_take || exit 1
					web_mount
					[ "$ENABLED" != 1 ] || { cron_on; fw_apply; daemon_sync >/dev/null; }
					web_status ;;
				# The firmware has made its rules anew, without ours
				firewall-start) [ "$ENABLED" != 1 ] || { lock_take && fw_apply; } ;;
				# Every service the firmware restarts ends up here
				service-event)
					case "$2" in
						"$NAME") lock_take || exit 1; conf_load; export MULTIDDNS_LOCKED=1; web_apply ;;
						# Its own DDNS has been changed, on the page or by the app. Only look.
						ddns|ddns_le) if [ "$ENABLED" = 1 ] && daemon_up; then tell asus; else web_status; fi ;;
					esac ;;
			esac ;;
		version) echo "$VERSION" ;;
		help|-h|--help) usage ;;
		*) usage; exit 1 ;;
	esac
}

# The tests load this file for its functions only.
[ "${MULTIDDNS_LIB:-0}" = 1 ] || main "$@"

#!/bin/bash
# End-to-end test: the real script in BusyBox ash, the real daemon and real HTTPS,
# against a mock of every provider. nvram, iptables and the firmware's commands
# are mocked too. Time passes 60 times faster for the daemon.
#
#   integration.sh
#   SAN=1 integration.sh    with the daemon's memory errors made visible
#
# needs: cc busybox python3 curl openssl
HERE=$(dirname "$(readlink -f "$0")"); W=$(mktemp -d /tmp/multiddns-int.XXXXXX); export W
pass=0 fail=0
trap '[ -z "$SRV" ] || kill "$SRV" 2>/dev/null; pkill -f "$W/addon/multiddnsd"; rm -f "$W"/hang.* 2>/dev/null; [ -n "$KEEP" ] || rm -rf "${W:?}"' EXIT
ok() { pass=$((pass + 1)); echo "  ok    $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL  $1"; [ -z "$2" ] || echo "        $2"; }
has() { if printf '%s' "$2" | grep -q -- "$3"; then ok "$1"; else bad "$1" "wanted '$3' in: $(printf '%s' "$2" | tr '\n' '|')"; fi; }
hasnt() { if printf '%s' "$2" | grep -q -- "$3"; then bad "$1" "did not want '$3' in: $(printf '%s' "$2" | tr '\n' '|')"; else ok "$1"; fi; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "'$2' is not '$3'"; fi; }

# ------------------------------------------------------------- the router --
mkdir -p "$W"/{bin,mock,nvram,scripts,www/user,dns,proc}
for a in $(busybox --list); do case $a in ip|logger|sh|mount|umount) ;; *) ln -s "$(command -v busybox)" "$W/bin/$a" ;; esac; done
m() { cat > "$W/mock/$1"; chmod +x "$W/mock/$1"; }
m nvram <<'M'
#!/bin/bash
case "$1" in get) cat "$W/nvram/$2" 2>/dev/null || echo ;; set) echo "${2#*=}" > "$W/nvram/${2%%=*}" ;; esac
M
m logger <<'M'
#!/bin/bash
shift 2; echo "$*" >> "$W/log"
M
m cru <<'M'
#!/bin/bash
echo "$*" >> "$W/cru"
case "$1" in a) echo "$3 #$2#" > "$W/cru.$2" ;; d) rm -f "$W/cru.$2" ;; l) cat "$W"/cru.* 2>/dev/null ;; esac
true
M
m service <<'M'
#!/bin/bash
echo "$*" >> "$W/service"
M
m iptables <<'M'
#!/usr/bin/env python3
# Keeps rules in a file, as the kernel would
import json, os, sys
f = os.environ['W'] + '/' + os.path.basename(sys.argv[0]) + '.rules'; a = sys.argv[1:]
t = json.load(open(f)) if os.path.exists(f) else {'INPUT': ['-p tcp -j ACCEPT'], 'OUTPUT': []}
if os.path.exists(os.environ['W'] + '/nofw') and '-A' in a: sys.exit(1)
op = a[0]; c = a[1]; r = ' '.join(a[2:])
if op != '-N' and c not in t: sys.exit(1)
if op == '-N':
    if c in t: sys.exit(1)
    t[c] = []
elif op == '-F': t[c] = []
elif op == '-X': del t[c]
elif op == '-A': t[c].append(r)
elif op == '-I': t[c].insert(0, ' '.join(a[3:]))
elif op == '-D': t[c].pop(int(a[2]) - 1)
elif op == '-nL':
    for n, x in enumerate(t[c], 1): print(*([n] if len(a) > 2 else []), x.split('-j ')[1] if '-j ' in x else '', 'all')
elif op == '-nvxL':
    for x in t[c]: print(3, 180, x.split('-j ')[1] if '-j ' in x else 'all')
json.dump(t, open(f, 'w'))
M
sed -i "1s#.*#\#!$(command -v python3)#" "$W/mock/iptables"; cp "$W/mock/iptables" "$W/mock/ip6tables"
m mount <<'M'
#!/bin/bash
# A bind mount over a file: what was there comes back with umount
cat "$4" > "$W/under.$(basename "$4")"; cat "$3" > "$4"; echo "$4" >> "$W/mounts"
M
m umount <<'M'
#!/bin/bash
f="$W/under.$(basename "$1")"; [ -f "$f" ] && cat "$f" > "$1" && rm "$f"
M
printf '#!/bin/bash\nexec /bin/sh "$@"\n' | m sh
# Every host is our server; arguments are kept to look for secrets in them
cat > "$W/mock/curl" <<M
#!/bin/bash
printf '%s\n' "\$*" >> "$W/curl.args"
case "\$*" in
	*main.tar.gz*) exec cp "$W/new.tar.gz" "\${@: -1}" ;;
	*"-K -"*) cfg=\$(cat); printf '%s\n' "\$cfg" >> "$W/curl.cfg" ;;
	*) exit 0 ;;
esac
[ -f "$W/offline" ] && { echo "curl: (7) Failed to connect" >&2; exit 7; }
# The router's DNS is down: only what comes with an address works
if [ -f "$W/curl.fail" ]; then case "\$cfg" in *'url = "https://1.1.1.1'*) ;; *'resolve = '*) echo resolve >> "$W/req" ;; *) echo "curl: (6) Could not resolve host" >&2; exit 6 ;; esac; fi
printf '%s\n' "\$cfg" | grep -v '^resolve' | exec $(command -v curl) -q --cacert "$W/crt" --noproxy update.dedyn.io,dynv6.com,www.duckdns.org,api.dynu.com,dynupdate.no-ip.com,api.cloudflare.com,1.1.1.1,8.8.8.8,api.ipify.org,ipv4.icanhazip.com,checkip.amazonaws.com,my.example,dyn.dns.he.net,ipv64.net,ydns.io,freemyip.com,freedns.afraid.org,members.dyndns.org --connect-to ::127.0.0.1:18443 -K -
M
chmod +x "$W/mock/curl"
nv() { echo "$2" > "$W/nvram/$1"; }
nv wan0_proto pppoe; nv wan0_pppoe_ifname ppp0; nv sshd_port 22; nv https_lanport 8443; nv misc_httpsport_x 8443; nv jffs2_on 1; nv jffs2_scripts 1; nv lan_ifname br0; nv wan0_primary 1; nv wan0_ipaddr 198.51.100.7; nv rc_support "am_addons"
# The kernel's lists of addresses and routes
v6() { # LAN-SIDE ADDRESS, without colons
	printf 'fd6d0001000000000000000000000001 07 40 00 80 br0\n20010db8dead00000000000000000001 07 40 00 a0 br0\n%s 07 40 00 80 br0\n' "$1" > "$W/proc/if_inet6"; }
route6() { [ "$1" = off ] && : > "$W/proc/ipv6_route" || echo '00000000000000000000000000000000 00 00000000000000000000000000000000 00 fe800000000000000000000000000001 00000400 1 0 00000003 ppp0' > "$W/proc/ipv6_route"; }
A6=20010db8000a00000000000000000001 B6=20010db8000b00000000000000000001 C6=20010db8000c00000000000000000001
v6 $A6; route6 on
cat > "$W/www/Advanced_ASUSDDNS_Content.asp" <<'M'
<html><body onload="init();"><form name="form"><select id="ddns_server_x" name="ddns_server_x"><option value="WWW.ASUS.COM">WWW.ASUS.COM</option></select></form>
</body>
</html>
M
PAGE="$W/www/Advanced_ASUSDDNS_Content.asp"; cp "$PAGE" "$W/page.orig"
echo 'other_key keep' > "$W/custom_settings.txt"
printf '#!/bin/sh\necho mine\nexit 0\n' > "$W/scripts/wan-event"; cp "$W/scripts/wan-event" "$W/wan-event.orig"
export MULTIDDNS_BASE="$W/addon" MULTIDDNS_SCRIPTS="$W/scripts" MULTIDDNS_RUN="$W/run" MULTIDDNS_WWW="$W/www" \
	MULTIDDNS_OLD="$W/old" MULTIDDNS_SETTINGS="$W/custom_settings.txt" MULTIDDNS_PROC="$W/proc" MULTIDDNS_SPEED=60 MULTIDDNS_BIN_MD5=any
BB=$(command -v busybox); SH() { PATH="$W/mock:$W/bin" "$BB" sh "$@"; }
HOOK() { PATH="$W/mock:$W/bin" /bin/sh "$@"; }
# Debian's BusyBox shell prefers its own "ip" and others over the PATH, which the
# firmware's does not. Commands run in BusyBox ash, installing and hooks in /bin/sh.
for a in logger mount umount; do printf '%s() { "$W/mock/%s" "$@"; }\n' $a $a; done > "$W/shim"
echo '. "$W/addon/multiddns.sh"' >> "$W/shim"
D() { SH "$W/shim" "$@" 2>&1; }

# --------------------------------------------------------------- the internet --
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/key" -out "$W/crt" -days 2 -subj /CN=mock \
	-addext 'subjectAltName=DNS:update.dedyn.io,DNS:dynv6.com,DNS:www.duckdns.org,DNS:api.dynu.com,DNS:dynupdate.no-ip.com,DNS:api.cloudflare.com,IP:1.1.1.1,IP:8.8.8.8,DNS:api.ipify.org,DNS:ipv4.icanhazip.com,DNS:checkip.amazonaws.com,DNS:my.example,DNS:dyn.dns.he.net,DNS:ipv64.net,DNS:ydns.io,DNS:freemyip.com,DNS:freedns.afraid.org,DNS:members.dyndns.org' 2>/dev/null
cat > "$W/srv.py" <<'P'
import base64, json, os, ssl
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit, parse_qs
W = os.environ['W']
def rec(host, t, val=None):
    f = f'{W}/dns/{host}.{t}'
    if val is None: return open(f).read().strip() if os.path.exists(f) else None
    if val == '': os.path.exists(f) and os.remove(f)
    else: open(f, 'w').write(val)
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def out(self, code, body, kind='text/plain'):
        b = body.encode(); self.send_response(code); self.send_header('Content-Type', kind); self.send_header('Content-Length', str(len(b))); self.end_headers(); self.wfile.write(b)
    def go(self):
        u = urlsplit(self.path); q = {k: v[0] for k, v in parse_qs(u.query, keep_blank_values=True).items()}; h = self.headers['Host']
        body = self.rfile.read(int(self.headers.get('Content-Length') or 0)).decode()
        auth = self.headers.get('Authorization', '')
        dns = h in ('1.1.1.1', '8.8.8.8')
        if not dns: open(f'{W}/req', 'a').write(f'{self.command} {h} {u.path} {json.dumps(q, sort_keys=True)} {auth} {body}\n')
        if dns:
            t = q['type']; r = rec(q['name'], t)
            a = [{'name': q['name'], 'type': 5, 'TTL': 9, 'data': 'alias.example.'}] + ([{'name': 'alias.example', 'type': {'A': 1, 'AAAA': 28}[t], 'TTL': 60, 'data': r}] if r else [])
            return self.out(200, json.dumps({'Status': 0 if r else 3, 'TC': False, 'Answer': a if r else []}), 'application/dns-json')
        if os.path.exists(f'{W}/hang.{h}'):
            import time
            while os.path.exists(f'{W}/hang.{h}'): time.sleep(0.2)
            return self.out(503, 'late')
        if os.path.exists(f'{W}/down.{h}'): return self.out(503, 'down')
        if os.path.exists(f'{W}/reply'):
            c, b = open(f'{W}/reply').read().split(' ', 1); return self.out(int(c), b)
        if h in ('api.ipify.org',): return self.out(200, '203.0.113.99')
        if h == 'update.dedyn.io':
            if auth != 'Token s3cr"et\\$x&y': return self.out(401, '{"detail":"Invalid token."}', 'application/json')
            if not q['hostname'].endswith('.dedyn.io'): return self.out(404, 'nohost')
            for k, t in (('myipv4', 'A'), ('myipv6', 'AAAA')):
                v = q.get(k, '')
                if v != 'preserve': rec(q['hostname'], t, v)
            return self.out(200, 'good')
        if h == 'dynv6.com':
            if q.get('token') != 'tok+en': return self.out(401, 'invalid authentication token')
            for k, t in (('ipv4', 'A'), ('ipv6', 'AAAA')):
                if k in q: rec(q['hostname'], t, q[k])
            return self.out(200, 'addresses updated')
        if h == 'www.duckdns.org':
            if q.get('token') != 'duck' or '.' in q['domains']: return self.out(200, 'KO')
            n = q['domains'] + '.duckdns.org'; ip = q.get('ip') or '192.0.2.250'
            rec(n, 'AAAA' if ':' in ip else 'A', ip)
            if q.get('ipv6'): rec(n, 'AAAA', q['ipv6'])
            return self.out(200, 'OK')
        if h == 'api.dynu.com':
            if q.get('password') != 'pw': return self.out(200, 'badauth')
            for k, t in (('myip', 'A'), ('myipv6', 'AAAA')):
                if q[k] != 'no': rec(q['hostname'], t, q[k])
            return self.out(200, 'good')
        if h == 'dynupdate.no-ip.com':
            if auth != 'Basic ' + base64.b64encode(b'me@x.org:p:w').decode(): return self.out(401, 'badauth')
            if 'multiddns' not in self.headers['User-Agent']: return self.out(200, 'badagent')
            for ip in q['myip'].split(','): rec(q['hostname'], 'AAAA' if ':' in ip else 'A', ip)
            return self.out(200, 'good ' + q['myip'])
        if h == 'my.example':
            if q.get('k') == 'a b&c%': rec(q['h'], 'A', q['v4']); return self.out(200, 'All DONE')
            return self.out(200, 'sorry')
        if h == 'dyn.dns.he.net':
            if q.get('password') != 'hekey': return self.out(200, 'badauth')
            rec(q['hostname'], 'AAAA' if ':' in q['myip'] else 'A', q['myip']); return self.out(200, 'good ' + q['myip'])
        if h == 'ipv64.net':
            if q.get('key') != 'k64': return self.out(401, 'fail')
            for k, t in (('ip', 'A'), ('ip6', 'AAAA')):
                if k in q: rec(q['domain'], t, q[k])
            return self.out(200, 'good')
        if h == 'ydns.io':
            if auth != 'Basic ' + base64.b64encode(b'yu:yp').decode(): return self.out(401, 'badauth')
            if u.path != '/api/v1/update/': return self.out(404, '')
            if not q['host'].endswith('.ydns.eu'): return self.out(400, 'nohost')
            rec(q['host'], 'AAAA' if ':' in q['ip'] else 'A', q['ip']); return self.out(200, 'good ' + q['ip'])
        if h == 'freemyip.com':
            if q.get('token') != 'fm': return self.out(200, 'ERROR')
            rec(q['domain'], 'AAAA' if ':' in q['myip'] else 'A', q['myip']); return self.out(200, 'OK')
        if h == 'freedns.afraid.org':
            if u.query.split('&address=')[0] not in ('TOK4==', 'TOK6=='): return self.out(200, 'ERROR: Invalid update URL (1)')
            rec('f.mooo.com', 'AAAA' if ':' in q['address'] else 'A', q['address']); return self.out(200, 'Updated f.mooo.com to ' + q['address'])
        if h == 'members.dyndns.org':
            if auth != 'Basic ' + base64.b64encode(b'du:dk').decode(): return self.out(401, 'badauth')
            for ip in q['myip'].split(','): rec(q['hostname'], 'AAAA' if ':' in ip else 'A', ip)
            return self.out(200, 'good ' + q['myip'])
        if h == 'api.cloudflare.com':
            if auth != 'Bearer cf': return self.out(403, '{"success":false,"errors":[{"code":9109,"message":"Invalid access token"}]}')
            p = u.path.split('/')[3:]; Z = 'a' * 32
            if p == ['zones']: return self.out(200, json.dumps({'result': [{'id': Z, 'name': q['name'], 'owner': {'id': 'f' * 32}}] if q['name'] == 'example.org' else [], 'success': True}, separators=(',', ':')))
            assert p[1] == Z
            if self.command == 'GET':
                r = rec(q['name'], q['type'])
                return self.out(200, json.dumps({'result': [{'id': ('b' if q['type'] == 'A' else 'c') * 32, 'zone_id': Z, 'content': r, 'proxied': os.path.exists(W + '/proxied')}] if r else [], 'success': True}, separators=(',', ':')))
            j = json.loads(body)
            if self.command == 'POST': rec(j['name'], j['type'], j['content'])
            else: rec('home.example.org', 'A' if p[3][0] == 'b' else 'AAAA', j['content'])
            return self.out(200, '{"result":{},"success":true}')
        self.out(404, 'what?')
    do_GET = do_POST = do_PATCH = go
s = ThreadingHTTPServer(('127.0.0.1', 18443), H); c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(W + '/crt', W + '/key')
s.socket = c.wrap_socket(s.socket, server_side=True); s.serve_forever()
P
python3 "$W/srv.py" 2>"$W/srv.err" & SRV=$!; sleep 1
dns() { cat "$W/dns/$1.$2" 2>/dev/null; }
reqs() { cat "$W/req" 2>/dev/null | wc -l; }


req_args() { cat "$W/req" 2>/dev/null | grep -c "$1"; }

req_args() { cat "$W/req" 2>/dev/null | grep -c "$1"; }
# until_eq WHAT WANTED COMMAND...: within 15 seconds
until_eq() { local w="$1" e="$2" v n=0; shift 2; while v=$("$@"); [ "$v" != "$e" ] && [ $n -lt 75 ]; do n=$((n+1)); sleep 0.2; done; eq "$w" "$v" "$e"; }
ips() { echo "$(dns "$1" A) $(dns "$1" AAAA)"; }
err_of() { D status | sed -n "/^Service $1:/,/^[SR]/s/.*last error: //p"; }
J="$W/www/user/multiddns/status.json"
"${CC:-cc}" -D_GNU_SOURCE -g ${SAN:+-fsanitize=address,undefined} -o "$W/multiddnsd" "$HERE"/{multiddnsd,conf,addr,http,provider,sched,status}.c || exit 1

echo "== install"
# The version before this one, with settings
mkdir "$W/old"; printf 'echo "$*" >> "%s/old.calls"\n' "$W" > "$W/old/ddnsmgr.sh"
printf 'ENABLED=0\nPROVIDER=desec\nHOST4=was.dedyn.io\nHOST6=was.dedyn.io\nTOKEN=old=tok\nFORCE_DAYS=9\n' > "$W/old/ddnsmgr.conf"
mkdir "$W/src"; cp "$HERE/multiddns.sh" "$HERE/multiddns.js" "$W/src/"
has "refuses without the daemon" "$(HOOK "$W/src/multiddns.sh" install 2>&1)" "multiddnsd is missing"; [ ! -e "$W/addon" ] && ok "and changes nothing" || bad "left something"
cp "$W/multiddnsd" "$W/src/"; has "refuses one of another version" "$(MULTIDDNS_BIN_MD5= HOOK "$W/src/multiddns.sh" install 2>&1)" "from another version"
sed -i "1a [ -x $W/addon/multiddns.sh ] \&\& $W/addon/multiddns.sh hook wan-event \"\$@\" \& # multiddns" "$W/scripts/wan-event"	# by an older version
has "installs" "$(HOOK "$W/src/multiddns.sh" install 2>&1)" "installed"
has "settings of ddnsmgr are taken over" "$(D settings | tr '\n' ' ')" "FORCE_DAYS=9 .*Service 1:   ON=1   PROVIDER=desec   HOST4=was.dedyn.io"
eq "its token too" "$(grep S1_TOKEN "$W/addon/multiddns.conf")" "S1_TOKEN=old=tok"
eq "and ddnsmgr is removed" "$(cat "$W/old.calls") $(ls -d "$W/old" 2>/dev/null)" "uninstall "
D del 1; D set FORCE_DAYS=7
has "the DDNS page has our script" "$(cat "$PAGE")" '/user/multiddns/multiddns.js?v='
eq "and is otherwise the firmware's" "$(sed 's#<script>var multiddns.*</script>##' "$PAGE")" "$(cat "$W/page.orig")"
HOOK "$W/scripts/services-start" >/dev/null; sleep 2; eq "it is mounted once only" "$(grep -c . "$W/mounts")" 1
cmp -s "$W/wan-event.orig" "$W/scripts/wan-event" && ok "a hook of an older version is gone" || bad "old hook" "$(cat "$W/scripts/wan-event")"
has "existing scripts are kept" "$(cat "$W/scripts/wan-event")" "echo mine"
eq "off: no daemon, no rules, nothing sent" "$(pgrep -fc "$W/addon/multiddnsd")$(cat "$W/iptables.rules" 2>/dev/null | grep -c MULTI)$(reqs)" 000
has "a service without a host name is refused" "$(D add PROVIDER=desec TOKEN=x)" "enter a host name"
eq "settings are private" "$(stat -c %a "$W/addon/multiddns.conf") $(stat -c %a "$W/addon/multiddns.conf.good")" "600 600"

echo "== one service, one name for both"
D add PROVIDER=desec HOST=me.dedyn.io 'TOKEN=s3cr"et\$x&y' >/dev/null; D enable >/dev/null
until_eq "both are set; not the private or old address" "198.51.100.7 2001:db8:a::1" ips me.dedyn.io
hasnt "the token is not in any process's arguments" "$(cat "$W/curl.args")" 's3cr'
nv wan0_ipaddr 198.51.100.8; until_eq "new IPv4, IPv6 is not lost" "198.51.100.8 2001:db8:a::1" ips me.dedyn.io
v6 $B6; until_eq "new IPv6 alone" "198.51.100.8 2001:db8:b::1" ips me.dedyn.io
N=$(req_args dedyn); sleep 3; eq "no change, no request" "$(req_args dedyn)" "$N"
route6 off; nv wan0_ipaddr 198.51.100.9; until_eq "IPv6 down: IPv4 updated, its record left alone" "198.51.100.9 2001:db8:b::1" ips me.dedyn.io
route6 on; nv wan0_ipaddr 0.0.0.0; N=$(req_args dedyn); sleep 3; eq "no IPv4 address: its record is left alone" "$(ips me.dedyn.io)" "198.51.100.9 2001:db8:b::1"
nv wan0_ipaddr 198.51.100.10; until_eq "back" "198.51.100.10 2001:db8:b::1" ips me.dedyn.io
D set 1 HOST4=v4.dedyn.io HOST6=v6.dedyn.io; eq "a name each, at once" "$(ips v4.dedyn.io)/$(ips v6.dedyn.io)" "198.51.100.10 / 2001:db8:b::1"

echo "== trouble"
: > "$W/offline"; nv wan0_ipaddr 198.51.100.11; sleep 3; has "offline is recorded" "$(err_of 1)" "no connection"
rm "$W/offline"; until_eq "and made up for by itself" 198.51.100.11 dns v4.dedyn.io A; sleep 1; eq "error is cleared" "$(err_of 1)" ""
echo '503 busy' > "$W/reply"; nv wan0_ipaddr 198.51.100.12; sleep 11; N=$(req_args 'dedyn.*12'); [ "$N" -ge 2 ] && [ "$N" -le 6 ] && ok "a broken provider is tried again, but not flooded ($N in 10 minutes)" || bad "flood" "$N"
rm "$W/reply"; nv wan0_ipaddr 198.51.100.13; until_eq "a new address is tried at once" 198.51.100.13 dns v4.dedyn.io A
echo 192.0.2.66 > "$W/dns/v4.dedyn.io.A"; n=0; while [ "$(dns v4.dedyn.io A)" != 198.51.100.13 ] && [ $n -lt 60 ]; do n=$((n+1)); sleep 1; done; eq "a wrong record at the provider is noticed and repaired" "$(dns v4.dedyn.io A)" 198.51.100.13
D set 1 TOKEN=wrong >/dev/null; has "wrong token is explained" "$(err_of 1)" "refused the login (401)"; N=$(req_args dedyn); sleep 5; eq "and not repeated all the time" "$(req_args dedyn)" "$N"
D set 1 'TOKEN=s3cr"et\$x&y'; eq "a new token is tried at once" "$(err_of 1)" ""
echo 198.51.100.250 > "$W/dns/update.dedyn.io.A"; echo 6 > "$W/curl.fail"; D send 1 >/dev/null; has "the router's DNS is down: looked up elsewhere" "$(cat "$W/req")" "resolve"; rm "$W/curl.fail"; eq "and it works" "$(err_of 1)" ""
pkill -9 -f "$W/addon/multiddnsd"; sleep 0.5; has "daemon killed: seen" "$(D status)" "not running"; HOOK "$W/addon/multiddns.sh" check; has "and started again within a minute" "$(D status)" " - running"
N=$(req_args dedyn); sleep 3; eq "it remembers what was sent" "$(req_args dedyn)" "$N"
"$W/addon/multiddnsd" "$W/run" "$W/addon/multiddns.conf" "$W/www/user/multiddns"; eq "never twice" "$(pgrep -fc "$W/addon/multiddnsd")" 1

echo "== all providers at the same time"
D set 1 HOST=me.dedyn.io
D add PROVIDER=dynv6 HOST=me.dynv6.net TOKEN=tok+en >/dev/null; D add PROVIDER=duckdns HOST=me.duckdns.org TOKEN=duck >/dev/null
D add PROVIDER=dynu HOST=me.dynu.net TOKEN=pw >/dev/null; D add PROVIDER=noip HOST=me.ddns.net USERNAME=me@x.org TOKEN=p:w >/dev/null
D add PROVIDER=he HOST=he.example.org TOKEN=hekey >/dev/null; D add PROVIDER=ipv64 HOST=me.ipv64.net TOKEN=k64 >/dev/null
D add PROVIDER=ydns HOST=me.ydns.eu USERNAME=yu TOKEN=yp >/dev/null
has "eight services is the limit" "$(D add PROVIDER=desec HOST=x.dedyn.io TOKEN=x)" "no more services"
names="me.dedyn.io me.dynv6.net me.duckdns.org me.dynu.net me.ddns.net he.example.org me.ipv64.net me.ydns.eu"
each() { for h in $names; do until_eq "$1 $h" "$2" ips $h; done; }
each "set:" "198.51.100.13 2001:db8:b::1"
nv wan0_ipaddr 198.51.100.16; v6 $C6; each "both addresses new:" "198.51.100.16 2001:db8:c::1"

echo "== one fails, the others do not"
: > "$W/hang.dynv6.com"; : > "$W/down.www.duckdns.org"; nv wan0_ipaddr 198.51.100.17
for h in me.dedyn.io me.dynu.net me.ddns.net he.example.org me.ipv64.net me.ydns.eu; do until_eq "up to date while another one hangs: $h" 198.51.100.17 dns $h A; done
eq "the broken ones are not" "$(dns me.dynv6.net A) $(dns me.duckdns.org A)" "198.51.100.16 198.51.100.16"
nv wan0_ipaddr 198.51.100.18; until_eq "still hanging: the next address is sent" 198.51.100.18 dns me.dedyn.io A
rm "$W/hang.dynv6.com" "$W/down.www.duckdns.org"; n=0; while [ "$(dns me.dynv6.net A)" != 198.51.100.18 ] && [ $n -lt 40 ]; do n=$((n+1)); sleep 1; done
eq "the broken ones catch up by themselves" "$(dns me.dynv6.net A) $(dns me.duckdns.org A)" "198.51.100.18 198.51.100.18"
N=$(req_args dedyn); D set 2 HOST=new.dynv6.net; eq "a changed service is sent, the others are not bothered" "$(dns new.dynv6.net A) $(req_args dedyn)" "198.51.100.18 $N"

echo "== switches"
D off 1; N=$(req_args dedyn); nv wan0_ipaddr 198.51.100.19; until_eq "the others go on" 198.51.100.19 dns me.dynu.net A; eq "a service that is off is left alone" "$(req_args dedyn) $(dns me.dedyn.io A)" "$N 198.51.100.18"
has "it is kept" "$(D status)" "Service 1: desec me.dedyn.io, switched off"
D on 1; eq "on again: up to date at once" "$(dns me.dedyn.io A)" 198.51.100.19
N=$(req_args dedyn); M=$(req_args dynu); D send 1 >/dev/null; eq "one service can be sent alone" "$(req_args dedyn) $(req_args dynu)" "$((N + 1)) $M"

echo "== firewall, for our own connections only"
fw() { cat "$W/$1.rules" 2>/dev/null; }
eq "one rule in and one out, by our ports" "$(fw iptables | grep -o '"-p tcp --[sd]port 23400:23599 -j [A-Z_]*"' | tr '\n' ' ')" '"-p tcp --dport 23400:23599 -j MULTIDDNS_IN" "-p tcp --sport 23400:23599 -j MULTIDDNS_OUT" '
eq "the same for IPv6" "$(fw ip6tables | grep -c 'sport 23400:23599 -j MULTIDDNS_OUT')" 1
has "the firmware's own rule is kept" "$(fw iptables)" '"-p tcp -j ACCEPT"'
eq "every connection comes from those ports" "$(grep -c 'local-port = "23400-23599"' "$W/curl.cfg")" "$(grep -c '^url = ' "$W/curl.cfg")"
hasnt "nothing about SSH, web UI or forwarding" "$(fw iptables)$(fw ip6tables)" 'dport 22 \|8443\|FORWARD'
rm "$W/iptables.rules"; HOOK "$W/scripts/firewall-start" ppp0; sleep 2; has "back after a firewall restart" "$(fw iptables)" MULTIDDNS_OUT
rm "$W/ip6tables.rules"; HOOK "$W/addon/multiddns.sh" check; has "and if something else removes them" "$(fw ip6tables)" MULTIDDNS_OUT
: > "$W/nofw"; rm "$W/iptables.rules"; HOOK "$W/addon/multiddns.sh" check; eq "a router that refuses them: nothing half done" "$(fw iptables | grep -c MULTIDDNS) $(cat "$W/run/fw.state")" "0 failed"; rm "$W/nofw"
HOOK "$W/addon/multiddns.sh" check; eq "tried again" "$(cat "$W/run/fw.state")" on
D set FIREWALL=0; hasnt "off: nothing is left" "$(fw iptables)$(fw ip6tables)" MULTIDDNS; D set FIREWALL=1

echo "== secure connections"
eq "only HTTPS, TLS 1.2 or newer" "$(grep -c 'proto = "=https"' "$W/curl.cfg") $(grep -c '^tlsv1.2' "$W/curl.cfg")" "$(grep -c '^url = ' "$W/curl.cfg") $(grep -c '^url = ' "$W/curl.cfg")"
hasnt "certificates are always checked" "$(cat "$W/curl.args" "$W/curl.cfg")" "insecure"
eq "no open port" "$(grep -l "$W/addon/multiddnsd" /proc/[0-9]*/cmdline 2>/dev/null | wc -l | grep -c .)" 1

echo "== other providers"
for i in 3 4 5 6 7 8; do D del $i; done; has "removed" "$(D del 8)" "no service 8"
has "an update URL without HTTPS is refused" "$(D add PROVIDER=custom HOST=x.example URL=http://my.example/)" "must start with https://"
D add PROVIDER=duckdns HOST6=six.duckdns.org TOKEN=duck >/dev/null; eq "DuckDNS, IPv6 only" "$(ips six.duckdns.org)" " 2001:db8:c::1"
D set 3 PROVIDER=dynu HOST=me.dynu.net TOKEN=no >/dev/null; has "Dynu, wrong password" "$(err_of 3)" "wrong user name or password"
D set 3 PROVIDER=freemyip HOST=me.freemyip.com TOKEN=fm; eq "freemyip.com" "$(ips me.freemyip.com)" "198.51.100.19 2001:db8:c::1"
D set 3 TOKEN=no >/dev/null; has "freemyip.com, wrong token" "$(err_of 3)" "refused the update"
D set 3 PROVIDER=dyn HOST=me.dyndns.org USERNAME=du TOKEN=dk; eq "Dyn" "$(ips me.dyndns.org)" "198.51.100.19 2001:db8:c::1"
D set 3 PROVIDER=freedns HOST4=f.mooo.com HOST6= TOKEN=TOK4==; D add PROVIDER=freedns HOST6=f.mooo.com 'TOKEN=https://freedns.afraid.org/dynamic/update.php?TOK6==' >/dev/null
eq "FreeDNS, token or whole URL" "$(ips f.mooo.com)" "198.51.100.19 2001:db8:c::1"
D set 4 TOKEN=bad >/dev/null; has "FreeDNS, wrong token" "$(err_of 4)" "FreeDNS refused"; D del 4
D set 3 PROVIDER=ydns HOST=me.other.eu USERNAME=yu TOKEN=yp >/dev/null; has "YDNS, unknown host" "$(err_of 3)" "does not know this host"
D set 3 PROVIDER=ipv64 HOST=me.ipv64.net TOKEN=no >/dev/null; has "IPv64, wrong token" "$(err_of 3)" "refused the login (401)"
D set 3 PROVIDER=custom HOST4=h.example HOST6= USERNAME= 'TOKEN=a b&c%' 'URL=https://my.example/u?h={host}&v4={ip4}&k={token}' 'MATCH=^all done'; eq "own URL" "$(dns h.example A)" 198.51.100.19
D set 3 TOKEN=x >/dev/null; has "own URL, wrong answer" "$(err_of 3)" "unexpected answer: sorry"
echo 192.0.2.1 > "$W/dns/home.example.org.A"
D set 3 PROVIDER=cloudflare HOST=home.example.org TOKEN=cf; eq "Cloudflare changes and creates records" "$(ips home.example.org)" "198.51.100.19 2001:db8:c::1"
D set 3 HOST4=home.example.net HOST6= >/dev/null; has "Cloudflare, zone not allowed" "$(err_of 3)" "cannot see a Cloudflare zone"
D set 3 HOST4=home.example.org TOKEN=bad >/dev/null; has "Cloudflare, wrong token" "$(err_of 3)" "refused the login (403)"
D del 2; D del 3

echo "== behind another router"
nv wan0_ipaddr 100.72.1.2; until_eq "CGNAT address: asks for the public one" 203.0.113.99 dns me.dedyn.io A
nv wan0_ipaddr 198.51.100.15; until_eq "and back" 198.51.100.15 dns me.dedyn.io A

echo "== the router's own DDNS is only looked at"
nv ddns_enable_x 1; nv ddns_hostname_x me.asuscomm.com; nv ddns_server_x WWW.ASUS.COM; cp -r "$W/nvram" "$W/nvram.before"; echo 192.0.2.5 > "$W/dns/me.asuscomm.com.A"
HOOK "$W/scripts/service-event" restart ddns; asus4() { sed -n 's/.*"asus":{[^}]*"dns4":"\([^"]*\)".*/\1/p' "$J"; }; until_eq "shown" 192.0.2.5 asus4
has "with its name" "$(D status)" "Router's own: me.asuscomm.com (WWW.ASUS.COM), the DNS says 192.0.2.5"
nv ddns_enable_x 0; HOOK "$W/scripts/service-event" restart ddns; sleep 1; has "switched off elsewhere: shows at once" "$(cat "$J")" '"asus":{"on":0,"name":"me.asuscomm.com"'; nv ddns_enable_x 1

echo "== web page"
web() { echo "multiddns_cfg $1" >> "$W/custom_settings.txt"; HOOK "$W/scripts/service-event" start multiddns >/dev/null 2>&1; for i in $(seq 1 80); do sleep 0.3; grep -q "\"req\":\"${1%%;*}\"" "$J" 2>/dev/null && return; done; return 1; }
web '501;ENABLED=1;IP4_SOURCE=auto;IP6_SOURCE=auto;FORCE_DAYS=7;VERIFY_MIN=15;FIREWALL=1;SLOT=1;PROVIDER=desec;HOST4=web.dedyn.io;HOST6=web.dedyn.io;USERNAME=;URL=;MATCH=;TOKEN=s3cr%22et%5C%24x%26y'
eq "settings from the page are applied" "$(ips web.dedyn.io)" "198.51.100.15 2001:db8:c::1"; has "without an error" "$(cat "$J")" '"req":"501","error":"","provider":""'
python3 -m json.tool "$J" >/dev/null && ok "status is valid JSON" || bad "JSON" "$(cat "$J")"
hasnt "the token is not in it" "$(cat "$J")" 's3cr'
eq "the shared settings file is left clean" "$(cat "$W/custom_settings.txt")" "other_key keep"
web '502;SLOT=1;HOST4=web2.dedyn.io;HOST6=web2.dedyn.io'; eq "the stored token is kept" "$(dns web2.dedyn.io A)" 198.51.100.15
web '503;SLOT=new;ON=1;PROVIDER=duckdns;HOST4=w.duckdns.org;HOST6=w.duckdns.org;TOKEN=duck'; eq "a service is added" "$(dns w.duckdns.org A)" 198.51.100.15
web '504;SLOT=new;PROVIDER=duckdns;HOST4=z.duckdns.org;TOKEN=bad'; has "saved, with what the provider said" "$(cat "$J")" '"error":"","provider":"DuckDNS refused'
web '505;ACTION=remove3'; hasnt "and removed" "$(D settings)" "z.duckdns.org"
web '506;SLOT=1;HOST4=a%3Bb'; has "a bad name is refused" "$(cat "$J")" '"req":"506","error":"bad host name'
web '507;SLOT=1;HOST4=$(touch,'"$W"'/pwned)'; has "odd characters are refused" "$(cat "$J")" 'unexpected characters'
web '508;SLOT=9;HOST4=x.example'; has "a slot that does not exist is refused" "$(cat "$J")" 'no more services'
web '509;PATH=x'; has "an unknown setting is refused" "$(cat "$J")" 'unknown setting'
web '510;SLOT=1;PROVIDER=custom;URL=https%3A%2F%2Fx%2F%24%28touch%20'"${W//\//%2F}"'%2Fpwned%29%60touch%20'"${W//\//%2F}"'%2Fpwned%60'; [ ! -e "$W/pwned" ] && ok "nothing in a setting is run" || bad "code execution"
web '511;SLOT=1;PROVIDER=desec;URL='; has "nothing was lost" "$(D settings)" "HOST4=web2.dedyn.io"
web '514;S1_ON=0;S2_ON=1'; has "switches from the page" "$(D status)" "web2.dedyn.io, switched off"
web '515;S1_HOST4=x.example'; has "but nothing else that way" "$(cat "$J")" 'unknown setting'; web '516;S1_ON=1'
N=$(req_args duckdns); web '517;ACTION=send2'; eq "one service sent from the page" "$(req_args duckdns)" "$((N + 1))"
N=$(req_args 'duckdns\|dedyn'); web '512;ACTION=sendall'; eq "all sent from the page" "$(req_args 'duckdns\|dedyn')" "$((N + 2))"
web '518;ACTION=clearlog'; has "log cleared" "$(cat "$J")" '"history":\[\]'
web '513;ENABLED=0'; has "off" "$(D status)" " - off"; has "services are kept and shown" "$(cat "$J")" "w.duckdns.org"
N=$(reqs); nv wan0_ipaddr 198.51.100.20; sleep 3; eq "no daemon, no rules, nothing is sent" "$(reqs) $(pgrep -fc "$W/addon/multiddnsd") $(fw iptables | grep -c MULTI)" "$N 0 0"

echo "== update"
mkdir -p "$W/pkg/multi-ddns-mgr-asus-merlin-fw-main"; cp "$W/src"/* "$W/pkg/multi-ddns-mgr-asus-merlin-fw-main/"; echo '// newer' >> "$W/pkg/multi-ddns-mgr-asus-merlin-fw-main/multiddns.js"
pack_good() { cp "$W/addon"/multiddns.js "$W/addon"/multiddns.sh "$W/addon"/multiddnsd "$W/pkg/multi-ddns-mgr-asus-merlin-fw-main/"; pack; }
pack() { tar czf "$W/new.tar.gz" -C "$W/pkg" .; }; pack
web '520;ENABLED=1'; web '521;ACTION=update'; has "from the page" "$(cat "$J")" '"req":"521","error":"","provider":"","report":"Updated to the latest version'
has "the page gets the new script" "$(tail -n 1 "$W/www/user/multiddns/multiddns.js")" "// newer"; has "running, settings kept" "$(D status)" " - running"; has "services too" "$(D status)" "web2.dedyn.io"
has "again" "$(D update)" "latest version already"
echo 'if' > "$W/pkg/multi-ddns-mgr-asus-merlin-fw-main/multiddns.sh"; pack; has "a broken download changes nothing" "$(D update)" "not usable, nothing was changed"; has "still running" "$(D status)" " - running"
has "doctor" "$(D doctor)" "Daemon is running  *yes"

nv wan0_ipaddr "$(cat "$W/nvram.before/wan0_ipaddr")"; diff -r "$W/nvram" "$W/nvram.before" >/dev/null && ok "no firmware setting was changed by any of this" || bad "nvram" "$(diff -r "$W/nvram" "$W/nvram.before")"
eq "and no firmware service was touched" "$(cat "$W/service" 2>/dev/null)" ""

echo "== tools"
has "update check: the same" "$(pack_good; D update check)" "This is the latest version"
echo '// newest' >> "$W/pkg/multi-ddns-mgr-asus-merlin-fw-main/multiddns.js"; pack; S=$(md5sum < "$W/addon/multiddns.js")
web '530;ACTION=checkupdate'; has "update check from the page: there is one" "$(cat "$J")" '"report":"There is an update on GitHub'; eq "and nothing was installed" "$(md5sum < "$W/addon/multiddns.js")" "$S"
has "update check offline" "$(rm "$W/new.tar.gz"; D update check)" "could not download it"
web '531;ACTION=doctor'; R="$W/www/user/multiddns/report.json"; python3 -m json.tool "$R" >/dev/null && ok "report is valid JSON" || bad "JSON" "$(cat "$R")"; hasnt "all is well" "$(cat "$R")" '"ok":0'
has "services are in it" "$(cat "$R")" 'Service 2: duckdns w.duckdns.org'
D set 2 TOKEN=bad >/dev/null; web '532;ACTION=doctor'; has "a failing service, with the reason" "$(cat "$R")" 'w.duckdns.org","ok":0,"hint":"DuckDNS refused'; D set 2 TOKEN=duck
P=$(pgrep -f "$W/addon/multiddnsd" | head -1); web '533;ACTION=restart'; has "restarted" "$(D status)" " - running"; [ "$(pgrep -f "$W/addon/multiddnsd" | head -1)" != "$P" ] && ok "with a new process" || bad "same process"
umount_page() { cat "$W/page.orig" > "$PAGE"; rm -f "$W/under.$(basename "$PAGE")"; }; umount_page; rm "$J"; D refresh >/dev/null; has "refresh: the page is back" "$(cat "$PAGE")" "multiddns.js?v="; [ -s "$J" ] && ok "and its status" || bad "status"
D backup "$W/backup" >/dev/null; eq "backup is private" "$(stat -c %a "$W/backup")" 600; B=$(D settings)
web '534;ACTION=reset'; has "reset: off" "$(D status)" " - off"; hasnt "without services" "$(D settings)" "Service"
echo ENABLED=1 > "$W/half"; has "half a backup is refused" "$(D restore "$W/half")" "not a complete backup"; printf 'ENABLED=1\nS1_PROVIDER=x\n# end\n' > "$W/half"; has "a wrong one too" "$(D restore "$W/half")" "service 1: unknown provider"; has "and nothing was changed" "$(D status)" " - off"
D restore "$W/backup" >/dev/null; eq "restored" "$(D settings)" "$B"; has "and running" "$(D status)" " - running"; grep -q 's3cr' "$W/addon/multiddns.conf" && ok "with the tokens" || bad "tokens"
D clearlog; eq "log" "$(D log)" "Nothing yet"
nv wan0_ipaddr "$(cat "$W/nvram.before/wan0_ipaddr")"

echo "== uninstall"
D uninstall >/dev/null
cmp -s "$W/page.orig" "$PAGE" && ok "the DDNS page is as it was" || bad page
eq "only the user's script is left" "$(ls "$W/scripts")" wan-event; cmp -s "$W/wan-event.orig" "$W/scripts/wan-event" && ok "exactly as it was" || bad script
hasnt "no firewall rules are left" "$(fw iptables)$(fw ip6tables)" MULTIDDNS
[ ! -e "$W/addon" ] && [ ! -e "$W/run" ] && [ -z "$(ls "$W/www/user")" ] && [ "$(pgrep -fc "$W/addon/multiddnsd")" = 0 ] && ok "nothing else is left" || bad "left over" "$(ls "$W/www/user" "$W/run")"
[ ! -s "$W/srv.err" ] || grep -q Traceback "$W/srv.err" && { grep -v "BrokenPipe\|ConnectionReset\|SSL" "$W/srv.err" | grep -q "Error" && bad "mock server" "$(tail -3 "$W/srv.err")"; }
echo; echo "$pass passed, $fail failed"; [ "$fail" = 0 ]

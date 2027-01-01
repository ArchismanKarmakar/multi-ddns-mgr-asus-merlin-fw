#!/bin/bash
# Runs the real script with BusyBox ash against a mock of every provider.
#
#   test.sh
#
# needs: busybox python3 curl openssl
HERE=$(dirname "$(readlink -f "$0")"); W=$(mktemp -d /tmp/multiddns-test.XXXXXX); export W
pass=0 fail=0
trap '[ -z "$SRV" ] || kill "$SRV"; [ -n "$KEEP" ] || rm -rf "${W:?}"' EXIT
ok() { pass=$((pass + 1)); echo "  ok    $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL  $1"; [ -z "$2" ] || echo "        $2"; }
has() { if printf '%s' "$2" | grep -q -- "$3"; then ok "$1"; else bad "$1" "wanted '$3' in: $(printf '%s' "$2" | tr '\n' '|')"; fi; }
hasnt() { if printf '%s' "$2" | grep -q -- "$3"; then bad "$1" "did not want '$3' in: $(printf '%s' "$2" | tr '\n' '|')"; else ok "$1"; fi; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "'$2' is not '$3'"; fi; }

# ------------------------------------------------------------- the router --
mkdir -p "$W"/{bin,mock,nvram,scripts,www/user,www/require/modules,inadyn,dns}
for a in $(busybox --list); do case $a in ip|logger|sh|mount|umount|date) ;; *) ln -s "$(command -v busybox)" "$W/bin/$a" ;; esac; done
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
M
m service <<'M'
#!/bin/bash
echo "$*" >> "$W/service"
M
m ip <<'M'
#!/bin/bash
case "$*" in
	"-6 route show default") [ -f "$W/no6" ] || echo "default via fe80::1 dev ppp0 metric 1" ;;
	"-6 addr show dev br0 scope global") cat "$W/addr.br0" 2>/dev/null ;;
	"-6 addr show dev ppp0 scope global") cat "$W/addr.ppp0" 2>/dev/null ;;
esac
M
m date <<'M'
#!/bin/bash
# A clock that the test can move
if [ "$1" = +%s ]; then echo $(( $(/bin/date +%s) + $(cat "$W/shift" 2>/dev/null || echo 0) )); else exec /bin/date "$@"; fi
M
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
[ -f "$W/offline" ] && { echo "curl: (7) Failed to connect" >&2; exit 7; }
exec $(command -v curl) --cacert "$W/crt" --noproxy update.dedyn.io,dynv6.com,www.duckdns.org,api.dynu.com,dynupdate.no-ip.com,api.cloudflare.com,cloudflare-dns.com,dns.google,api.ipify.org,ipv4.icanhazip.com,checkip.amazonaws.com,my.example,dyn.dns.he.net,ipv64.net,ydns.io,freemyip.com,freedns.afraid.org,members.dyndns.org --connect-to ::127.0.0.1:18443 "\$@"
M
chmod +x "$W/mock/curl"
nv() { echo "$2" > "$W/nvram/$1"; }
nv jffs2_on 1; nv jffs2_scripts 1; nv lan_ifname br0; nv wan0_primary 1; nv wan0_ipaddr 198.51.100.7; nv rc_support "am_addons"
v6() { printf '    inet6 fd6d:1::1/64 scope global\n    inet6 2001:db8:dead::1/64 scope global deprecated\n    inet6 %s/64 scope global\n' "$1" > "$W/addr.br0"; }
v6 2001:db8:a::1
cat > "$W/www/Advanced_ASUSDDNS_Content.asp" <<'M'
<html><body onload="init();"><form name="form"><select id="ddns_server_x" name="ddns_server_x"><option value="WWW.ASUS.COM">WWW.ASUS.COM</option></select></form>
</body>
</html>
M
PAGE="$W/www/Advanced_ASUSDDNS_Content.asp"; cp "$PAGE" "$W/page.orig"
echo 'other_key keep' > "$W/custom_settings.txt"
printf '#!/bin/sh\necho mine\nexit 0\n' > "$W/scripts/wan-event"; cp "$W/scripts/wan-event" "$W/wan-event.orig"
export MULTIDDNS_BASE="$W/addon" MULTIDDNS_SCRIPTS="$W/scripts" MULTIDDNS_RUN="$W/run" MULTIDDNS_WWW="$W/www" \
	MULTIDDNS_OLD="$W/old" MULTIDDNS_SETTINGS="$W/custom_settings.txt" MULTIDDNS_INADYN="$W/inadyn"
BB=$(command -v busybox); SH() { PATH="$W/mock:$W/bin" "$BB" sh "$@"; }
HOOK() { PATH="$W/mock:$W/bin" /bin/sh "$@"; }
# Debian's BusyBox shell prefers its own "ip" and others over the PATH, which the
# firmware's does not. Commands run in BusyBox ash, installing and hooks in /bin/sh.
for a in ip logger date mount umount; do printf '%s() { "$W/mock/%s" "$@"; }\n' $a $a; done > "$W/shim"
echo '. "$W/addon/multiddns.sh"' >> "$W/shim"
D() { SH "$W/shim" "$@" 2>&1; }

# --------------------------------------------------------------- the internet --
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/key" -out "$W/crt" -days 2 -subj /CN=mock \
	-addext 'subjectAltName=DNS:update.dedyn.io,DNS:dynv6.com,DNS:www.duckdns.org,DNS:api.dynu.com,DNS:dynupdate.no-ip.com,DNS:api.cloudflare.com,DNS:cloudflare-dns.com,DNS:dns.google,DNS:api.ipify.org,DNS:ipv4.icanhazip.com,DNS:checkip.amazonaws.com,DNS:my.example,DNS:dyn.dns.he.net,DNS:ipv64.net,DNS:ydns.io,DNS:freemyip.com,DNS:freedns.afraid.org,DNS:members.dyndns.org' 2>/dev/null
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
        dns = h in ('cloudflare-dns.com', 'dns.google')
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
later() { echo $(( $(cat "$W/shift" 2>/dev/null || echo 0) + $1 )) > "$W/shift"; }


req_args() { cat "$W/req" 2>/dev/null | grep -c "$1"; }

echo "== install"
# The version before this one, with settings
mkdir "$W/old"; printf 'echo "$*" >> "%s/old.calls"\n' "$W" > "$W/old/ddnsmgr.sh"
printf 'ENABLED=0\nPROVIDER=desec\nHOST4=was.dedyn.io\nHOST6=was.dedyn.io\nTOKEN=old=tok\nFORCE_DAYS=9\n' > "$W/old/ddnsmgr.conf"
mkdir "$W/src"; cp "$HERE/multiddns.sh" "$HERE/multiddns.js" "$W/src/"
has "installs" "$(HOOK "$W/src/multiddns.sh" install 2>&1)" "installed"
has "settings of ddnsmgr are taken over" "$(D settings | tr '\n' ' ')" "FORCE_DAYS=9 Service 1:   PROVIDER=desec   HOST4=was.dedyn.io"
eq "its token too" "$(grep S1_TOKEN "$W/addon/multiddns.conf")" "S1_TOKEN=old=tok"
eq "and ddnsmgr is removed" "$(cat "$W/old.calls") $(ls -d "$W/old" 2>/dev/null)" "uninstall "
D remove 1; D set FORCE_DAYS=7
has "the DDNS page has our script" "$(cat "$PAGE")" '/user/multiddns/multiddns.js?v='
eq "and is otherwise the firmware's" "$(sed 's#<script>var multiddns.*</script>##' "$PAGE")" "$(cat "$W/page.orig")"
HOOK "$W/scripts/services-start" >/dev/null; sleep 2; eq "it is mounted once only" "$(grep -c . "$W/mounts")" 1
echo '// new' >> "$W/addon/multiddns.js"; HOOK "$W/scripts/services-start" >/dev/null; sleep 2
eq "a new version replaces it" "$(grep -o 'multiddns.js?v=' "$PAGE" | wc -l) $(tail -n 1 "$W/www/user/multiddns/multiddns.js")" "1 // new"
eq "nothing is sent while off" "$(D check; reqs)" "0"
has "existing scripts are kept" "$(cat "$W/scripts/wan-event")" "echo mine"
has "a service without a host name is refused" "$(D add PROVIDER=desec TOKEN=x)" "enter a host name"
eq "settings are private" "$(stat -c %a "$W/addon/multiddns.conf")" 600

echo "== one service, one name for both"
D add PROVIDER=desec HOST=me.dedyn.io 'TOKEN=s3cr"et\$x&y' >/dev/null
D enable >/dev/null
eq "IPv4 is set" "$(dns me.dedyn.io A)" 198.51.100.7
eq "IPv6 is set, not the private or old one" "$(dns me.dedyn.io AAAA)" 2001:db8:a::1
hasnt "the token is not in any process's arguments" "$(cat "$W/curl.args")" 's3cr'
N=$(reqs); D check; D check; eq "no change, no request" "$(reqs)" "$N"
nv wan0_ipaddr 198.51.100.8; D check; eq "new IPv4 within a minute" "$(dns me.dedyn.io A)" 198.51.100.8
eq "IPv6 is not lost" "$(dns me.dedyn.io AAAA)" 2001:db8:a::1
v6 2001:db8:b::1; D check; eq "new IPv6 alone" "$(dns me.dedyn.io AAAA)" 2001:db8:b::1; eq "IPv4 is not lost" "$(dns me.dedyn.io A)" 198.51.100.8
: > "$W/no6"; nv wan0_ipaddr 198.51.100.9; D check
eq "IPv6 down: IPv4 still updated" "$(dns me.dedyn.io A)" 198.51.100.9; eq "and the IPv6 record is left alone" "$(dns me.dedyn.io AAAA)" 2001:db8:b::1
rm "$W/no6"; nv wan0_ipaddr 0.0.0.0; N=$(reqs); D check; eq "no IPv4 address: its record is left alone" "$(dns me.dedyn.io A)" 198.51.100.9
nv wan0_ipaddr 198.51.100.10; HOOK "$W/scripts/wan-event" 0 connected >/dev/null; sleep 6; eq "reconnecting triggers it at once" "$(dns me.dedyn.io A)" 198.51.100.10
N=$(reqs); later 604900; D check; [ "$(reqs)" -gt "$N" ] && ok "sent again after a week" || bad "no weekly update"

echo "== two names"
D set 1 HOST4=v4.dedyn.io HOST6=v6.dedyn.io
eq "the IPv4 name has IPv4" "$(dns v4.dedyn.io A)/$(dns v4.dedyn.io AAAA)" "198.51.100.10/"
eq "the IPv6 name has IPv6" "$(dns v6.dedyn.io A)/$(dns v6.dedyn.io AAAA)" "/2001:db8:b::1"

echo "== trouble"
: > "$W/offline"; nv wan0_ipaddr 198.51.100.11; D check; has "offline is recorded" "$(D status)" "last error: no connection"
rm "$W/offline"; D check; eq "waits a moment" "$(dns v4.dedyn.io A)" 198.51.100.10
later 61; D check; eq "then tries again by itself" "$(dns v4.dedyn.io A)" 198.51.100.11; hasnt "error is cleared" "$(D status)" "last error"
echo '503 busy' > "$W/reply"; nv wan0_ipaddr 198.51.100.12; for i in 1 2 3 4 5 6; do later 1000; D check; done; N=$(reqs); later 300; D check
eq "a broken provider is not flooded" "$(reqs)" "$N"; nv wan0_ipaddr 198.51.100.13; D check; [ "$(reqs)" -gt "$N" ] && ok "but a new address is tried at once" || bad "new address waits"
rm "$W/reply"; later 1000; D check; eq "and arrives when it is back" "$(dns v4.dedyn.io A)" 198.51.100.13
echo 192.0.2.66 > "$W/dns/v4.dedyn.io.A"; later 1000; D check; later 1000; D check; later 1000; D check
eq "a wrong record at the provider is noticed and repaired" "$(dns v4.dedyn.io A)" 198.51.100.13
D set 1 TOKEN=wrong >/dev/null; has "wrong token is explained" "$(D status)" "refused the login (401)"; N=$(reqs); later 3000; D check; eq "and not repeated all the time" "$(reqs)" "$N"
later 700; D check; [ "$(reqs)" -gt "$N" ] && ok "but after an hour, in case it was the provider's mistake" || bad "gives up"
D set 1 'TOKEN=s3cr"et\$x&y'; hasnt "a new token is tried at once" "$(D status)" "last error"
mkdir "$W/run/1.lock"; echo "99999999 $(PATH=$W/mock:$PATH date +%s)" > "$W/run/1.lock/info"; nv wan0_ipaddr 198.51.100.14; D check; eq "a lock left by a crash does not block it" "$(dns v4.dedyn.io A)" 198.51.100.14

echo "== the router's own DDNS"
nv ddns_enable_x 1; nv ddns_hostname_x me.asuscomm.com; nv ddns_server_x WWW.ASUS.COM; cp -r "$W/nvram" "$W/nvram.before"; echo 198.51.100.14 > "$W/dns/me.asuscomm.com.A"; : > "$W/inadyn/me.asuscomm.com.cache"
later 1000; D check; has "is shown" "$(D status)" "me.asuscomm.com (WWW.ASUS.COM), the DNS says 198.51.100.14"
[ ! -s "$W/service" ] && ok "left alone while it is right" || bad "restarted for nothing"
nv wan0_ipaddr 198.51.100.15; D check; eq "ASUS fails: the other one is right anyway" "$(dns v4.dedyn.io A)" 198.51.100.15
later 1000; D check; later 1000; D check; has "the firmware is told to update it" "$(cat "$W/service" 2>/dev/null)" "restart_ddns"
[ ! -e "$W/inadyn/me.asuscomm.com.cache" ] && ok "without its cache" || bad "cache"
later 1000; D check; eq "at most once an hour" "$(grep -c . "$W/service")" 1
D set WATCH_ASUS=0; later 9000; D check; later 1000; D check; eq "not if switched off" "$(grep -c . "$W/service")" 1
D set WATCH_ASUS=1; nv wans_mode lb; later 9000; D check; later 1000; D check; eq "nor with two connections at once" "$(grep -c . "$W/service")" 1; rm "$W/nvram/wans_mode"
echo 198.51.100.15 > "$W/dns/me.asuscomm.com.A"; later 1000; D check

echo "== all providers at the same time"
D set 1 HOST=me.dedyn.io
D add PROVIDER=dynv6 HOST=me.dynv6.net TOKEN=tok+en >/dev/null
D add PROVIDER=duckdns HOST=me.duckdns.org TOKEN=duck >/dev/null
D add PROVIDER=dynu HOST=me.dynu.net TOKEN=pw >/dev/null
D add PROVIDER=noip HOST=me.ddns.net USERNAME=me@x.org TOKEN=p:w >/dev/null
D add PROVIDER=he HOST=he.example.org TOKEN=hekey >/dev/null
D add PROVIDER=ipv64 HOST=me.ipv64.net TOKEN=k64 >/dev/null
D add PROVIDER=ydns HOST=me.ydns.eu USERNAME=yu TOKEN=yp >/dev/null
has "eight services is the limit" "$(D add PROVIDER=desec HOST=x.dedyn.io TOKEN=x)" "no more services"
names="me.dedyn.io me.dynv6.net me.duckdns.org me.dynu.net me.ddns.net he.example.org me.ipv64.net me.ydns.eu"
each() { for h in $names; do eq "$1 $h" "$(dns $h A) $(dns $h AAAA)" "$2"; done; }
each "set:" "198.51.100.15 2001:db8:b::1"
nv wan0_ipaddr 198.51.100.16; v6 2001:db8:c::1; D check; each "both addresses new:" "198.51.100.16 2001:db8:c::1"
v6 2001:db8:d::1; D check; each "new IPv6 alone:" "198.51.100.16 2001:db8:d::1"

echo "== one fails, the others do not"
: > "$W/hang.dynv6.com"; : > "$W/down.www.duckdns.org"; nv wan0_ipaddr 198.51.100.17
D check > /dev/null & J=$!; sleep 4
for h in me.dedyn.io me.dynu.net me.ddns.net he.example.org me.ipv64.net me.ydns.eu; do eq "up to date while another one hangs: $h" "$(dns $h A)" 198.51.100.17; done
eq "the broken ones are not" "$(dns me.dynv6.net A) $(dns me.duckdns.org A)" "198.51.100.16 198.51.100.16"
nv wan0_ipaddr 198.51.100.18; D check; eq "a minute later, still hanging: the next address is sent" "$(dns me.dedyn.io A)" 198.51.100.18
rm "$W/hang.dynv6.com" "$W/down.www.duckdns.org"; wait $J; later 130; D check; eq "the broken ones catch up by themselves" "$(dns me.dynv6.net A) $(dns me.duckdns.org A)" "198.51.100.18 198.51.100.18"
N=$(req_args "update.dedyn.io"); D set 2 HOST=new.dynv6.net; eq "a changed service is sent" "$(dns new.dynv6.net A)" 198.51.100.18; eq "the others are not bothered" "$(req_args "update.dedyn.io")" "$N"

echo "== other providers"
for i in 3 4 5 6 7 8; do D remove $i; done; has "removed" "$(D remove 8)" "no service 8"
D add PROVIDER=duckdns HOST6=six.duckdns.org TOKEN=duck >/dev/null; eq "DuckDNS, IPv6 only" "$(dns six.duckdns.org A)/$(dns six.duckdns.org AAAA)" "/2001:db8:d::1"
D set 3 PROVIDER=dynu HOST=me.dynu.net TOKEN=no >/dev/null; has "Dynu, wrong password" "$(D status)" "wrong user name or password"
D set 3 PROVIDER=freemyip HOST=me.freemyip.com TOKEN=fm; eq "freemyip.com" "$(dns me.freemyip.com A) $(dns me.freemyip.com AAAA)" "198.51.100.18 2001:db8:d::1"
D set 3 TOKEN=no >/dev/null; has "freemyip.com, wrong token" "$(D status)" "refused the update"
D set 3 PROVIDER=dyn HOST=me.dyndns.org USERNAME=du TOKEN=dk; eq "Dyn" "$(dns me.dyndns.org A) $(dns me.dyndns.org AAAA)" "198.51.100.18 2001:db8:d::1"
has "FreeDNS, one token for both" "$(D set 3 PROVIDER=freedns HOST=f.mooo.com TOKEN=TOK4==)" "as two services"
D set 3 PROVIDER=freedns HOST4=f.mooo.com HOST6= TOKEN=TOK4==; D add PROVIDER=freedns HOST6=f.mooo.com 'TOKEN=https://freedns.afraid.org/dynamic/update.php?TOK6==' >/dev/null
eq "FreeDNS, token or whole URL" "$(dns f.mooo.com A) $(dns f.mooo.com AAAA)" "198.51.100.18 2001:db8:d::1"
D set 4 TOKEN=bad >/dev/null; has "FreeDNS, wrong token" "$(D status)" "FreeDNS refused"; D remove 4
D set 3 PROVIDER=ydns HOST=me.other.eu USERNAME=yu TOKEN=yp >/dev/null; has "YDNS, unknown host" "$(D status)" "does not know this host"
D set 3 PROVIDER=ipv64 HOST=me.ipv64.net TOKEN=no >/dev/null; has "IPv64, wrong token" "$(D status)" "refused the login (401)"
D set 3 PROVIDER=custom HOST4=h.example HOST6= USERNAME= 'TOKEN=a b&c%' 'URL=https://my.example/u?h={host}&v4={ip4}&k={token}' 'MATCH=^all done'; eq "own URL" "$(dns h.example A)" 198.51.100.18
D set 3 TOKEN=x >/dev/null; has "own URL, wrong answer" "$(D status)" "unexpected answer: sorry"
echo 192.0.2.1 > "$W/dns/home.example.org.A"
D set 3 PROVIDER=cloudflare HOST=home.example.org TOKEN=cf; eq "Cloudflare changes and creates records" "$(dns home.example.org A) $(dns home.example.org AAAA)" "198.51.100.18 2001:db8:d::1"
D set 3 HOST4=home.example.net HOST6= >/dev/null; has "Cloudflare, zone not allowed" "$(D status)" "cannot see a Cloudflare zone"
D set 3 HOST4=home.example.org TOKEN=bad >/dev/null; has "Cloudflare, wrong token" "$(D status)" "refused the login (403)"
D remove 2; D remove 3

echo "== behind another router"
nv wan0_ipaddr 100.72.1.2; D check; eq "CGNAT address: asks for the public one" "$(dns me.dedyn.io A)" 203.0.113.99
nv wan0_ipaddr 198.51.100.15; D check

echo "== web page"
J="$W/www/user/multiddns/status.json"
web() { echo "multiddns_cfg $1" >> "$W/custom_settings.txt"; HOOK "$W/scripts/service-event" start multiddns >/dev/null 2>&1; for i in $(seq 1 60); do sleep 0.5; grep -q "\"req\":\"${1%%;*}\"" "$J" 2>/dev/null && return; done; return 1; }
web '501;ENABLED=1;IP4_SOURCE=auto;IP6_SOURCE=auto;WATCH_ASUS=1;FORCE_DAYS=7;SLOT=1;PROVIDER=desec;HOST4=web.dedyn.io;HOST6=web.dedyn.io;USERNAME=;URL=;MATCH=;TOKEN=s3cr%22et%5C%24x%26y'
eq "settings from the page are applied" "$(dns web.dedyn.io A)" 198.51.100.15; has "without an error" "$(cat "$J")" '"req":"501","error":"","slot":1,"provider":""'
python3 -m json.tool "$J" >/dev/null && ok "status is valid JSON" || bad "JSON" "$(cat "$J")"
hasnt "the token is not in it" "$(cat "$J")" 's3cr'
eq "the shared settings file is left clean" "$(cat "$W/custom_settings.txt")" "other_key keep"
web '502;SLOT=1;HOST4=web2.dedyn.io;HOST6=web2.dedyn.io'; eq "the stored token is kept" "$(dns web2.dedyn.io A)" 198.51.100.15
web '503;SLOT=new;PROVIDER=duckdns;HOST4=w.duckdns.org;HOST6=w.duckdns.org;TOKEN=duck'; eq "a service is added" "$(dns w.duckdns.org A)" 198.51.100.15
web '504;SLOT=new;PROVIDER=duckdns;HOST4=z.duckdns.org;TOKEN=bad'; has "saved, with what the provider said" "$(cat "$J")" '"error":"","slot":3,"provider":"DuckDNS refused'
web '505;ACTION=remove3'; hasnt "and removed" "$(D settings)" "z.duckdns.org"
web '506;SLOT=1;HOST4=a%3Bb'; has "a bad name is refused" "$(cat "$J")" '"req":"506","error":"bad host name'
web '507;SLOT=1;HOST4=$(touch,'"$W"'/pwned)'; has "odd characters are refused" "$(cat "$J")" 'unexpected characters'
web '508;SLOT=9;HOST4=x.example'; has "a slot that does not exist is refused" "$(cat "$J")" 'no more services'
web '509;PATH=x'; has "an unknown setting is refused" "$(cat "$J")" 'unknown setting'
web '510;SLOT=1;PROVIDER=custom;URL=https%3A%2F%2Fx%2F%24%28touch%20'"${W//\//%2F}"'%2Fpwned%29%60touch%20'"${W//\//%2F}"'%2Fpwned%60'; [ ! -e "$W/pwned" ] && ok "nothing in a setting is run" || bad "code execution"
web '511;SLOT=1;PROVIDER=desec;URL='; has "nothing was lost" "$(D settings)" "HOST4=web2.dedyn.io"
N=$(reqs); web '512;ACTION=update'; [ "$(reqs)" -ge "$((N + 2))" ] && ok "Update all now sends all again" || bad "Update now"
web '513;ENABLED=0'; has "off" "$(D status)" disabled; N=$(reqs); nv wan0_ipaddr 198.51.100.20; D check; eq "is off" "$(reqs)" "$N"
has "services are kept" "$(D settings)" "w.duckdns.org"
nv wan0_ipaddr "$(cat "$W/nvram.before/wan0_ipaddr")"; diff -r "$W/nvram" "$W/nvram.before" >/dev/null && ok "no firmware setting was changed by any of this" || bad "nvram" "$(diff -r "$W/nvram" "$W/nvram.before")"

echo "== uninstall"
D uninstall >/dev/null
cmp -s "$W/page.orig" "$PAGE" && ok "the DDNS page is as it was" || bad page
eq "only the user's script is left" "$(ls "$W/scripts")" wan-event; cmp -s "$W/wan-event.orig" "$W/scripts/wan-event" && ok "exactly as it was" || bad script
[ ! -e "$W/addon" ] && [ -z "$(ls "$W/www/user")" ] && ok "nothing else is left" || bad "left over" "$(ls "$W/www/user")"
[ ! -s "$W/srv.err" ] || { bad "mock server" "$(tail -3 "$W/srv.err")"; }
echo; echo "$pass passed, $fail failed"; [ "$fail" = 0 ]

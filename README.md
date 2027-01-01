# Multi DDNS Manager (ArchismanCoder)

## DDNS at several providers at the same time, next to ASUS DDNS, for [Asuswrt-Merlin](https://www.asuswrt-merlin.net/).

**1. ASUS DDNS stays exactly as it is.**
The firmware goes on running it, bound to your ASUS account and working with the mobile app. Multi DDNS Manager shows it and never changes it.

**2. Up to eight other services next to it, IPv4 and IPv6.**
Each has a switch, and each runs in a process of its own. If ASUS DDNS or any other service fails or hangs, the rest are still updated.

**3. Updated within seconds.**
A small daemon in C is told by the kernel when an address changes. Nothing has to be polled, and nothing is sent that has not changed.

**4. It checks the result.**
It looks up what the public DNS really says for every name, and sends a record again if it is wrong.

**5. A firewall for its own connections.**
And for nothing else. See [Firewall](#firewall).

It is an entry in the server list of the router's own DDNS page. The command line can do the same. No Entware or USB drive needed.

> **Status: 0.1.0, not yet run on a physical router.** See [Testing](#testing).

## Services

| Service | You need |
|---|---|
| deSEC (dedyn.io) | host name, token |
| Cloudflare | host name, API token with *Zone: Read* and *DNS: Edit* for the zone |
| DuckDNS, dynv6, freemyip.com | host name, token |
| IPv64.net | host name, update token |
| Dynu | host name, password, user name (optional with an IP update password) |
| No-IP | host name, user name, password |
| YDNS | host name, API user name and password |
| Dyn | host name, user name, updater client key |
| Hurricane Electric (dns.he.net) | host name, its DDNS key. Create the A and AAAA records there first |
| FreeDNS (afraid.org) | update token. Each record has its own: add IPv4 and IPv6 as two services |
| Other | an update URL with `{host}` `{ip4}` `{ip6}` `{user}` `{token}` |

One name can hold both addresses, or IPv4 and IPv6 can have a name each.

## Install

Requires Asuswrt-Merlin 384.15 or later, and SSH access. On the router:

```sh
cd /tmp && curl -fsSL https://github.com/ArchismanKarmakar/multi-ddns-mgr-asus-merlin-fw/archive/refs/heads/main.tar.gz | tar xz
sh /tmp/multi-ddns-mgr-asus-merlin-fw-main/multiddns.sh install
```

Or copy the files over from a computer (leave out `-O` if your `scp` does not know it):

```sh
scp -O multiddns.sh multiddns.js multiddnsd admin@192.168.50.1:/tmp/
ssh admin@192.168.50.1 sh /tmp/multiddns.sh install
```

`install` only adds the entry. Nothing is sent until you switch it on. **To update**, press *Update* under *Tools* on the page, or run

```sh
/jffs/addons/multi-ddns-mgr-asus-merlin-fw/multiddns.sh update
```

It downloads the latest version from this repository, replaces every file and restarts what is running. Your settings are kept. Installing again does the same. If a download has files of different versions in it, nothing is changed.

Everything lives in `/jffs/addons/multi-ddns-mgr-asus-merlin-fw`, plus one tagged line in each of these scripts in `/jffs/scripts`: `services-start`, `firewall-start`, `service-event`. Your own lines in them are kept. `uninstall` removes every trace. If `ddnsmgr`, the earlier version of this, is installed, its settings are taken over and it is removed.

## Use

### Web page

1. Set up ASUS DDNS as usual, if you have not already.
2. Open Advanced Settings > WAN > DDNS and choose **Multi DDNS Manager (ArchismanCoder)** in the *Server* list. If the list is not there, switch the DDNS client on first.
3. Press *Add service*, fill it in, and press *Save service*. Repeat for the next one.

From then on the page opens with it selected, and shows every name with the address that the DNS has for it. *ASUS settings*, or any other entry in the list, leads back to the firmware's own page. The services go on being updated while you are there.

The switches of the services work at once. A service that is off keeps its settings; its name stays at the provider with the last address. The switch of ASUS DDNS moves the firmware's own switch on the firmware's own page and presses its *Apply*: the firmware does the rest, as always, and the registration of the name stays. Everything under *Protection* and *Settings* takes effect with *Apply*.

ASUS DDNS updates IPv6 only if *IPv6 Update* is on in its settings.

### Command line

```sh
alias multiddns=/jffs/addons/multi-ddns-mgr-asus-merlin-fw/multiddns.sh

multiddns add PROVIDER=desec HOST=name.dedyn.io      # asks for the token, without showing it
multiddns add PROVIDER=duckdns HOST=name.duckdns.org
multiddns enable
multiddns status                 # addresses, all services, recent events
multiddns off 2; multiddns on 2
multiddns send 2                 # send one service again now, or all without a number
multiddns set 2 HOST=other.duckdns.org
multiddns token 2
multiddns del 2
multiddns settings; multiddns set VERIFY_MIN=10 FIREWALL=1
multiddns disable
```

### Maintenance

All of these are under *Tools* on the page, except for the backup, which has your tokens in it.

| On the page | Command | |
|---|---|---|
| Check | `doctor` | looks at the daemon, the firewall rules, the connection and every service, and says what is wrong. The report can be copied; there are no tokens in it |
| Check for update | `update check` | is there a newer version on GitHub? |
| Update | `update` | installs it, settings are kept |
| Refresh | `refresh` | reads the status again. The command also puts the page back in order |
| Send all | `send` | sends every address again |
| Restart | `restart` | starts the daemon and its firewall rules again |
| Clear log (*Log*) | `log`, `clearlog` | recent events |
| Reset | `reset` | deletes all services and settings, and switches it off |
| Uninstall | `uninstall` | removes every trace |
| | `backup FILE`, `restore FILE` | all settings, tokens included |

## When it updates

* A few seconds after any change of the IPv4 or IPv6 address, and it looks once a minute in any case.
* After a failure again after 1, 2, 5, 5 and then every 15 minutes, each service by itself. A new address is tried at once.
* After a refused login every hour, or at once when the service is changed.
* Every 7 days without a change (adjustable), so that free names do not expire.
* Every 15 minutes (adjustable) it asks the public DNS for all names, over HTTPS at 1.1.1.1, else 8.8.8.8. A record that is wrong is sent again, at most every 30 minutes.
* Not before the router's clock is set after a start: until then no certificate can be checked.

If the router's DNS is down or has a wrong answer, the provider is looked up through the same public servers. Every minute the script checks that the daemon answers, and starts it again if not. Without an internet connection nothing can be updated; it catches up when the connection is back.

## Which addresses

* IPv4: the WAN address. Behind another router or CGNAT, the address that a web service sees (ipify, icanhazip, Amazon).
* IPv6: the router's own public address on the LAN side, else on the WAN side. Temporary, private and outgoing addresses are skipped.
* Without IPv6 at the moment, the IPv6 records are left as they are. The same goes for IPv4.

## Firewall

The router has a firewall of its own, and this leaves it alone. The rules here are for the connections that Multi DDNS Manager makes itself. These come from ports that it uses alone (23400 to 23599), which is how the rules know them:

* Out, they may only go to public addresses, and only to port 443, or the port in an update URL of yours. A provider's name that suddenly leads to a private address is a sign of a tampered DNS.
* In, only answers to these connections are accepted. The daemon itself opens no port.

No other packet gets into these chains (`MULTIDDNS_IN`, `MULTIDDNS_OUT`): not ASUS DDNS, not SSH, the web page, VPN, or anything from the LAN. The rules are put back when the firmware starts its firewall again, and are checked every minute. They can be switched off under *Protection*, which you have to do for an update server of your own on the LAN.

## Your tokens

They are stored in `/jffs/addons/multi-ddns-mgr-asus-merlin-fw/multiddns.conf`, readable by the router's administrator only. They are sent over HTTPS only (TLS 1.2 or newer, certificates are checked), are not shown in the page again, not written to the log, and not visible in the list of processes. From the page they pass through the firmware's shared settings file for a moment, and are deleted from there. Use tokens that can change nothing but the one name if your provider has them.

## Good to know

* The DDNS page is not replaced. At every start, one line is added to a copy in memory of the page that your firmware has, so it follows firmware updates. If a firmware's page is not recognized, it is left alone and the command line still works.
* Choosing the entry does not change the firmware's server setting. That stays `WWW.ASUS.COM`, or whatever you have.
* `multiddnsd` uses the firmware's `curl` and certificates, so TLS is kept up to date with the firmware.
* `multiddnsd` is a static 32-bit ARM program, which both 32-bit and 64-bit models can run.
* With dual WAN, only the primary connection is used.
* Asus stock firmware does not run user scripts, so it is not supported.

## Testing

```sh
unit.sh                          # settings, and what is let through
cc -D_GNU_SOURCE -o /tmp/t multiddnsd_test.c conf.c addr.c http.c provider.c sched.c && /tmp/t    # the daemon's parts
integration.sh                   # end to end, against a mock of every provider
sudo unshare -n ./firewall_test.sh    # the firewall rules, in the kernel
```

The end-to-end test runs the real script in BusyBox and the real daemon, with real HTTPS: changes of either address, providers that fail, hang or refuse, wrong records, a router whose DNS is down, a daemon that is killed, requests from the page, and updating. It was also run with the ARM binary in this repository, in an emulator. The mocks are built from the providers' documentation, no real account was used.

The page was tried in a browser on the DDNS pages of Asuswrt-Merlin 3006.102, 3004.388 and 386.12, with a stand-in for the router's web server. The IPv6 firewall rules were loaded into a kernel, but not tried with traffic.

## Files

| | |
|---|---|
| `multiddns.sh` | command line, the web page's other half, installer |
| `multiddns.js` | the page |
| `multiddnsd` | the daemon, built by [`build.sh`](build.sh) with the toolchain named there |
| `multiddnsd.c` `conf.c` `addr.c` `http.c` `provider.c` `sched.c` `status.c` | its source |

## How it was made

Most of the code was written with an LLM (Claude), from the author's requirements. Please report problems in this repository's issues.

## License

GPL-2.0, see [LICENSE](LICENSE).

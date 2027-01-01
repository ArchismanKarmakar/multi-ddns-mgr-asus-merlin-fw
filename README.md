# Multi DDNS Manager (ArchismanCoder)

ASUS DDNS plus as many other DDNS services as you want, all at the same time, for [Asuswrt-Merlin](https://www.asuswrt-merlin.net/) routers.

* **ASUS DDNS stays exactly as it is.** The firmware goes on running it, bound to your ASUS account and working with the mobile app. None of its settings are ever changed.
* **Up to eight other services next to it**, each with IPv4 and IPv6. They run in parallel and none depends on another: if ASUS DDNS or any other service fails or hangs, the rest are still updated.
* **It checks the result.** It looks up what the public DNS really says for every name. A wrong record is sent again, and if the ASUS name has an old address the firmware is told to update it.

It is an entry in the server list of the router's own DDNS page. No Entware or USB drive needed.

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

On the router, over SSH:

```sh
cd /tmp && curl -fsSL https://github.com/ArchismanKarmakar/multi-ddns-mgr-asus-merlin-fw/archive/refs/heads/main.tar.gz | tar xz
sh /tmp/multi-ddns-mgr-asus-merlin-fw-main/multiddns.sh install
```

Or copy the files over from a computer (leave out `-O` if your `scp` does not know it):

```sh
scp -O multiddns.sh multiddns.js admin@192.168.50.1:/tmp/
ssh admin@192.168.50.1 sh /tmp/multiddns.sh install
```

To update, install again: the settings are kept. If `ddnsmgr`, the earlier version of this, is installed, its settings are taken over and it is removed.

## Use

1. Set up ASUS DDNS as usual, if you have not already.
2. Open Advanced Settings > WAN > DDNS and choose **Multi DDNS Manager (ArchismanCoder)** in the *Server* list. If the list is not there, switch the DDNS client on first.
3. Press *Add service*, fill it in, and press *Save service*. Repeat for the next one.

From then on the page opens with it selected, and shows every name with the address that the DNS has for it. *Settings* next to ASUS DDNS, or any other entry in the list, leads back to the firmware's own page. The services go on being updated while you are there.

ASUS DDNS updates IPv6 only if *IPv6 Update* is on in its settings.

## When it updates

* At once when the WAN connection comes up, and within a minute of any other change of the IPv4 or IPv6 address.
* After a failure again after 1, 2, 5, 5 and then every 15 minutes, each service by itself. A new address is tried at once.
* After a refused login every hour, or at once when the service is changed.
* Every 7 days without a change, so that free names do not expire.
* Every 15 minutes it asks the public DNS (Cloudflare, else Google, over HTTPS) for all names. A record that is wrong is sent again, at most every 30 minutes. If the ASUS name is wrong twice in a row, the firmware is told to update it, at most once an hour. This can be switched off.

If the router's DNS does not work, the providers are looked up through 1.1.1.1.

## Which addresses

* IPv4: the WAN address. Behind another router or CGNAT, the address that a web service sees (ipify, icanhazip, Amazon).
* IPv6: the router's own public address on the LAN side, else on the WAN side. Temporary, private and outgoing addresses are skipped.
* Without IPv6 at the moment, the IPv6 records are left as they are. The same goes for IPv4.

## Command line

```sh
alias multiddns=/jffs/addons/multi-ddns-mgr-asus-merlin-fw/multiddns.sh

multiddns add PROVIDER=desec HOST=name.dedyn.io      # asks for the token, without showing it
multiddns add PROVIDER=duckdns HOST=name.duckdns.org
multiddns enable
multiddns status                 # addresses, all services, recent events
multiddns set 2 HOST=other.duckdns.org
multiddns token 2
multiddns remove 2
multiddns update                 # send everything again now
multiddns settings; multiddns disable; multiddns uninstall
```

## Your tokens

They are stored in `/jffs/addons/multi-ddns-mgr-asus-merlin-fw/multiddns.conf`, readable by the router's administrator only. They are not shown in the page again, not written to the log, and not visible in the list of processes. From the page they pass through the firmware's shared settings file for a moment, and are deleted from there. Use tokens that can change nothing but the one name if your provider has them.

## Good to know

* The DDNS page is not replaced. At every start, one line is added to a copy in memory of the page that your firmware has, so it follows firmware updates. If a firmware's page is not recognized, it is left alone and the command line still works.
* Choosing the entry does not change the firmware's server setting. That stays `WWW.ASUS.COM`, or whatever you have.
* Everything lives in `/jffs/addons/multi-ddns-mgr-asus-merlin-fw`, plus one tagged line in `services-start`, `wan-event` and `service-event` in `/jffs/scripts`. `uninstall` removes all of it.
* Without an internet connection nothing can be updated. It catches up when the connection is back.
* A name that points to the router does not open any port.
* With dual WAN, only the primary connection is used.

## Testing

`test.sh` runs the real script in BusyBox against a mock of every provider: changes of either address, providers that fail, hang or refuse, wrong records, the ASUS name failing, and requests from the page. The mocks are built from the providers' documentation, no real account was used.

The page was tried in a browser on the DDNS pages of Asuswrt-Merlin 3006.102, 3004.388 and 386.12, with a stand-in for the router's web server.

## How it was made

Most of the code was written with an LLM (Claude), from the author's requirements. Please report problems in this repository's issues.

## License

GPL-2.0, see [LICENSE](LICENSE).

/*
 * Tests for the parts of multiddnsd that need no network:
 *   cc -D_GNU_SOURCE -o /tmp/t multiddnsd_test.c conf.c addr.c http.c provider.c sched.c && /tmp/t
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "multiddnsd.h"

static int passed, failed;
#define OK(what, cond) do { if (cond) passed++; else { failed++; printf("FAIL %s (line %d)\n", what, __LINE__); } } while (0)

static char dir[] = "/tmp/multiddnsd-test.XXXXXX";

static const char *file(const char *name, const char *text)
{
	static char p[300];
	FILE *f;

	snprintf(p, sizeof(p), "%s/%s", dir, name);
	if (!(f = fopen(p, "w"))) exit(2);
	fputs(text, f);
	fclose(f);
	return p;
}

static void test_conf(void)
{
	static struct config c;

	OK("no file", conf_read(&c, "/nonexistent") < 0);
	OK("read", !conf_read(&c, file("conf", "# x\nENABLED=1\nVERIFY_MIN=10\r\nFORCE_DAYS=99\nS1_ON=0\nS1_PROVIDER=desec\nS1_HOST4=a.b\n"
		"S2_PROVIDER=custom\nS2_HOST6=c.d\nS2_URL=https://x/?a=b&c=d\nS9_PROVIDER=desec\nS3_PROVIDER=nonsense\nS3_HOST4=a.b\ngarbage\nS2_TOKEN=a=\"b\n")));
	OK("values", c.enabled && c.verify_min == 10 && c.firewall == 1);
	OK("out of range: the default", c.force_days == 7);
	OK("switched off", !svc_active(&c.svc[1]) && !strcmp(c.svc[1].provider, "desec"));
	OK("on without the setting", svc_active(&c.svc[2]));
	OK("= in a value", !strcmp(c.svc[2].url, "https://x/?a=b&c=d") && !strcmp(c.svc[2].token, "a=\"b"));
	OK("unknown provider", !svc_active(&c.svc[3]));
}

static void test_addr(void)
{
	static const char *const priv[] = { "10.1.1.1", "192.168.1.1", "172.16.0.1", "172.31.9.9", "100.64.0.1", "100.127.1.1", "127.0.0.1",
		"169.254.1.1", "0.0.0.0", "224.0.0.1", "255.255.255.255", "fd00::1", "fe80::1", "::1", "64:ff9b::1", "", "x", "1.2.3", "1.2.3.4.5" };
	static const char *const pub[] = { "198.51.100.7", "172.32.0.1", "172.15.0.1", "100.63.0.1", "100.128.0.1", "2001:db8::1", "1.1.1.1" };
	char ip[IPLEN];
	size_t i;

	for (i = 0; i < sizeof(priv) / sizeof(*priv); i++) OK(priv[i], !ip_public(priv[i]));
	for (i = 0; i < sizeof(pub) / sizeof(*pub); i++) OK(pub[i], ip_public(pub[i]));
	OK("same address, other spelling", ip_same("2001:DB8:0::1", "2001:db8::1") && !ip_same("2001:db8::1", "2001:db8::2"));

	file("ipv6_route",
		"00000000000000000000000000000000 00 00000000000000000000000000000000 00 00000000000000000000000000000000 ffffffff 1 0 00200200 lo\n"
		"00000000000000000000000000000000 00 00000000000000000000000000000000 00 fe800000000000000000000000000001 00000400 1 0 00000003 ppp0\n");
	file("if_inet6",
		"fd6d0001000000000000000000000001 07 40 00 80 br0\n"
		"20010db800010000000000000000dead 07 40 00 a0 br0\n"	/* deprecated */
		"20010db8000100000000000000007e37 07 40 00 01 br0\n"	/* temporary */
		"fe800000000000000000000000000001 07 40 20 80 br0\n"
		"20010db8000a0000000000000000ff01 08 40 00 80 br52\n"
		"20010db8000a00000000000000000001 07 40 00 80 br0\n"
		"20010db8000f00000000000000000002 09 40 00 80 ppp0\n");
	addr6_pick(dir, "br0", SRC_AUTO, ip); OK("LAN side, lasting", !strcmp(ip, "2001:db8:a::1"));
	addr6_pick(dir, "br0", SRC_WAN, ip); OK("WAN side", !strcmp(ip, "2001:db8:f::2"));
	addr6_pick(dir, "br9", SRC_AUTO, ip); OK("WAN side if the LAN has none", !strcmp(ip, "2001:db8:f::2"));
	addr6_pick(dir, "br9", SRC_LAN, ip); OK("LAN side only", !ip[0]);
	file("ipv6_route", "00000000000000000000000000000000 00 00000000000000000000000000000000 00 00000000000000000000000000000000 ffffffff 1 0 00200200 lo\n");
	addr6_pick(dir, "br0", SRC_AUTO, ip); OK("no connection, no address", !ip[0]);
}

static void test_dns(void)
{
	char ip[IPLEN];
	const char *two = "{\"Status\": 0,\"Question\":[{\"name\":\"x\",\"type\":1}],\"Answer\":[{\"name\":\"x\",\"type\":5,\"TTL\":1,\"data\":\"y.\"},"
		"{\"name\":\"y\",\"type\":1,\"TTL\":1,\"data\":\"192.0.2.1\"},{\"name\":\"y\",\"type\":1,\"TTL\":1,\"data\":\"192.0.2.2\"}]}";

	OK("first", dns_parse(two, 0, "", ip) && !strcmp(ip, "192.0.2.1"));
	OK("ours, if it is among them", dns_parse(two, 0, "192.0.2.2", ip) && !strcmp(ip, "192.0.2.2"));
	OK("other type", dns_parse(two, 1, "", ip) && !strcmp(ip, "none"));
	OK("no such name", dns_parse("{\"Status\":3}", 0, "", ip) && !strcmp(ip, "none"));
	OK("server failure says nothing", !dns_parse("{\"Status\":2}", 0, "", ip));
	OK("garbage", !dns_parse("<html>", 0, "", ip) && dns_parse("{\"Status\":0,\"Answer\":[{\"type\":1,\"data\":\"$(id)\"}]}", 0, "", ip) && !strcmp(ip, "none"));
}

static void test_http(void)
{
	static struct http h;
	char t[40];

	http_new(&h, "https://u:p@my.example:8443/x?y=a@b");
	OK("host and port", !strcmp(h.host, "my.example") && h.port == 8443);
	http_arg(&h, "token", "a\"b\\c");
	OK("quoted for curl", strstr(h.cfg, "data-urlencode = \"token=a\\\"b\\\\c\"\n"));
	OK("HTTPS only, own ports", strstr(h.cfg, "proto = \"=https\"\n") && strstr(h.cfg, "local-port = \"" LOCAL_PORTS "\"\n"));
	url_encode("a b&%'", t, sizeof(t)); OK("encoded", !strcmp(t, "a%20b%26%25%27"));
	url_encode("&&&&&&&&&&&&&&&&&&&&", t, 10); OK("not too long", strlen(t) < 10);
}

static void test_sched(void)
{
	static struct config c = { .force_days = 7, .verify_min = 15 };
	static struct service s = { .on = 1, .provider = "desec", .host = { "a.b", "a.b" } };
	static struct state st;
	struct result good = { .done = { 1, 1 } }, bad = { .rc = P_RETRY, .error = "x" }, fatal = { .rc = P_FATAL, .error = "no" };
	struct now n = { 1000, 1800000000, 1 };
	const char *ip[2] = { "198.51.100.7", "2001:db8::1" };
	static const int waits[] = { 60, 120, 300, 300, 900, 900 };
	char line[2][LINELEN];
	int need[2], i;

	OK("new: both", sched_due(&c, &s, &st, ip, &n, need) && need[0] && need[1]);
	sched_started(&s, &st, ip);
	OK("two lines for the log", sched_result(&s, &st, ip, &good, &n, line) == 2 && !strcmp(line[0], "desec: a.b is now 198.51.100.7"));
	OK("nothing to do", !sched_due(&c, &s, &st, ip, &n, need));
	OK("looks at it after two minutes", st.verify == 1000 + 120000);
	n.wall += 7 * 86400 - 1; OK("not yet a week", !sched_due(&c, &s, &st, ip, &n, need));
	n.wall += 1; OK("after a week", sched_due(&c, &s, &st, ip, &n, need));
	c.force_days = 0; OK("never", !sched_due(&c, &s, &st, ip, &n, need)); c.force_days = 7;
	sched_started(&s, &st, ip); OK("no lines if it was the same", sched_result(&s, &st, ip, &good, &n, line) == 0);

	sched_checked(&s, &st, ip, 1, "2001:DB8:0::1"); OK("right", !st.rec[1].wrong);
	sched_checked(&s, &st, ip, 0, "192.0.2.1"); OK("wrong, but only just sent", st.rec[0].wrong && !sched_due(&c, &s, &st, ip, &n, need));
	n.wall += 1800; OK("half an hour later: again, only that one", sched_due(&c, &s, &st, ip, &n, need) && need[0] && !need[1]);
	n.wall -= 90000; OK("a clock that goes back", !sched_due(&c, &s, &st, ip, &n, need)); n.wall += 90000;
	sched_started(&s, &st, ip); sched_result(&s, &st, ip, &good, &n, line); OK("says so", strstr(line[0], "was wrong in the DNS"));

	ip[0] = "198.51.100.8";
	for (i = 0; i < 6; i++) {
		OK("due", sched_due(&c, &s, &st, ip, &n, need) && need[0] && !need[1]);
		sched_started(&s, &st, ip);
		OK("one line for the same error", sched_result(&s, &st, ip, &bad, &n, line) == !i);
		n.ms += waits[i] * 1000 - 1; OK("waits", !sched_due(&c, &s, &st, ip, &n, need));
		OK("and knows how long", sched_next(&s, &st, ip, &c, &n) <= n.ms + 1);
		n.ms += 1;
	}
	sched_started(&s, &st, ip); sched_result(&s, &st, ip, &fatal, &n, line);
	n.ms += 3599999; OK("refused: an hour", !sched_due(&c, &s, &st, ip, &n, need));
	ip[0] = "198.51.100.9"; OK("but a new address at once", sched_due(&c, &s, &st, ip, &n, need));
	ip[0] = ""; OK("no address: leaves the record alone", !sched_due(&c, &s, &st, ip, &n, need));
	ip[0] = "198.51.100.8"; st.force = 1; OK("send now", sched_due(&c, &s, &st, ip, &n, need) && need[1]);
	sched_started(&s, &st, ip); sched_result(&s, &st, ip, &good, &n, line); OK("the error is gone", !st.error[0] && !st.fails);
	strcpy(s.provider, "dynv6"); OK("another provider", sched_due(&c, &s, &st, ip, &n, need));
}

int main(void)
{
	char cmd[60];

	if (!mkdtemp(dir)) return 2;
	test_conf();
	test_addr();
	test_dns();
	test_http();
	test_sched();
	snprintf(cmd, sizeof(cmd), "rm -rf %s", dir);
	if (system(cmd)) failed++;
	printf("%d passed, %d failed\n", passed, failed);
	return failed != 0;
}

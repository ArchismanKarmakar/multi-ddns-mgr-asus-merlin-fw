/* What each provider wants to hear, and what its answers mean */
#include <arpa/inet.h>
#include <regex.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#include "multiddnsd.h"

static int starts(const char *s, const char *with) { return !strncmp(s, with, strlen(with)); }

static int fail(struct result *r, int rc, const char *fmt, const char *arg)
{
	snprintf(r->error, sizeof(r->error), fmt, arg);
	return rc;
}

static int offline(struct http *h, struct result *r) { return fail(r, P_RETRY, "%s", h->error); }

/* The start of the answer, in one line */
static const char *answer(const struct http *h)
{
	static char t[121];
	char *p;

	snprintf(t, sizeof(t), "%.120s", h->body);
	for (p = t; *p; p++)
		if ((unsigned char)*p < ' ')
			*p = ' ';
	return t;
}

static int refused(const struct http *h, struct result *r)
{
	char why[160];

	if (h->code == 401 || h->code == 403)
		snprintf(why, sizeof(why), "the provider refused the login (%d)", h->code);
	else if (h->code == 429)
		return fail(r, P_RETRY, "the provider asks for fewer updates (429)", NULL);
	else if (h->code >= 400 && h->code < 500)
		snprintf(why, sizeof(why), "the provider refused the update (%d): %s", h->code, answer(h));
	else {
		snprintf(why, sizeof(why), "the provider had a problem (%d): %s", h->code, answer(h));
		return fail(r, P_RETRY, "%s", why);
	}
	return fail(r, P_FATAL, "%s", why);
}

/* The answers of the dyndns2 protocol */
static int dyndns2(const struct http *h, struct result *r)
{
	const char *b = h->body;

	if (starts(b, "good 127.0.0.1")) return fail(r, P_FATAL, "the provider ignored the update", NULL);
	if (starts(b, "good") || starts(b, "nochg")) return P_OK;
	if (starts(b, "badauth")) return fail(r, P_FATAL, "wrong user name or password", NULL);
	if (starts(b, "nohost") || starts(b, "notfqdn") || starts(b, "numhost"))
		return fail(r, P_FATAL, "the provider does not know this host name", NULL);
	if (starts(b, "abuse") || starts(b, "!donator") || starts(b, "badagent"))
		return fail(r, P_FATAL, "the provider refused the update: %s", answer(h));
	if (starts(b, "911") || starts(b, "dnserr")) return fail(r, P_RETRY, "the provider has a problem: %s", answer(h));
	return refused(h, r);
}

#define PUSH(name) static int push_##name(const struct service *s, const char *host, const char *ip4, const char *ip6, struct result *r)

static void basic(struct http *h, const struct service *s)
{
	char t[sizeof(s->user) + sizeof(s->token) + 2];

	snprintf(t, sizeof(t), "%s:%s", s->user, s->token);
	http_opt(h, "user", t);
}

static void both(char out[2 * IPLEN + 2], const char *ip4, const char *ip6)
{
	snprintf(out, 2 * IPLEN + 2, "%s%s%s", ip4, *ip4 && *ip6 ? "," : "", ip6);
}

PUSH(desec)
{
	struct http h;
	char t[500];

	http_new(&h, "https://update.dedyn.io/");
	http_opt(&h, "get", NULL);
	snprintf(t, sizeof(t), "Authorization: Token %s", s->token);
	http_opt(&h, "header", t);
	http_arg(&h, "hostname", host);
	http_arg(&h, "myipv4", *ip4 ? ip4 : "preserve");
	http_arg(&h, "myipv6", *ip6 ? ip6 : "preserve");
	if (http_run(&h)) return offline(&h, r);
	if (h.code == 404) return fail(r, P_FATAL, "deSEC does not know this host name", NULL);
	return h.code == 200 && starts(h.body, "good") ? P_OK : refused(&h, r);
}

PUSH(dynv6)
{
	struct http h;

	http_new(&h, "https://dynv6.com/api/update");
	http_opt(&h, "get", NULL);
	http_arg(&h, "hostname", host);
	http_arg(&h, "token", s->token);
	if (*ip4) http_arg(&h, "ipv4", ip4);
	if (*ip6) http_arg(&h, "ipv6", ip6);
	if (http_run(&h)) return offline(&h, r);
	return strstr(h.body, "addresses updated") || strstr(h.body, "addresses unchanged") ? P_OK : refused(&h, r);
}

PUSH(duckdns)
{
	struct http h;
	char name[HOSTLEN], *p;

	snprintf(name, sizeof(name), "%s", host);
	if ((p = strstr(name, ".duckdns.org")) && !p[12]) *p = 0;
	http_new(&h, "https://www.duckdns.org/update");
	http_opt(&h, "get", NULL);
	http_arg(&h, "domains", name);
	http_arg(&h, "token", s->token);
	/* Without "ip" it takes the address we connect from. IPv6 is fine there too. */
	http_arg(&h, "ip", *ip4 ? ip4 : ip6);
	if (*ip4 && *ip6) http_arg(&h, "ipv6", ip6);
	if (http_run(&h)) return offline(&h, r);
	if (starts(h.body, "OK")) return P_OK;
	if (starts(h.body, "KO")) return fail(r, P_FATAL, "DuckDNS refused the update: check the host name and token", NULL);
	return refused(&h, r);
}

PUSH(dynu)
{
	struct http h;

	http_new(&h, "https://api.dynu.com/nic/update");
	http_opt(&h, "get", NULL);
	http_arg(&h, "hostname", host);
	http_arg(&h, "myip", *ip4 ? ip4 : "no");
	http_arg(&h, "myipv6", *ip6 ? ip6 : "no");
	if (s->user[0]) http_arg(&h, "username", s->user);
	http_arg(&h, "password", s->token);
	return http_run(&h) ? offline(&h, r) : dyndns2(&h, r);
}

static int list_push(const char *url, const struct service *s, const char *host, const char *ip4, const char *ip6, struct result *r)
{
	struct http h;
	char ips[2 * IPLEN + 2];

	both(ips, ip4, ip6);
	http_new(&h, url);
	http_opt(&h, "get", NULL);
	basic(&h, s);
	http_arg(&h, "hostname", host);
	http_arg(&h, "myip", ips);
	return http_run(&h) ? offline(&h, r) : dyndns2(&h, r);
}
PUSH(noip) { return list_push("https://dynupdate.no-ip.com/nic/update", s, host, ip4, ip6, r); }
PUSH(dyn) { return list_push("https://members.dyndns.org/v3/update", s, host, ip4, ip6, r); }

PUSH(ipv64)
{
	struct http h;

	http_new(&h, "https://ipv64.net/nic/update");
	http_opt(&h, "get", NULL);
	http_arg(&h, "key", s->token);
	http_arg(&h, "domain", host);
	http_arg(&h, "output", "min");
	if (*ip4) http_arg(&h, "ip", ip4);
	if (*ip6) http_arg(&h, "ip6", ip6);
	return http_run(&h) ? offline(&h, r) : dyndns2(&h, r);
}

/* These take one address at a time */
PUSH(he)
{
	const char *ip[2] = { ip4, ip6 };
	struct http h;
	int i, rc;

	for (i = 0; i < 2; i++) {
		if (!*ip[i]) continue;
		http_new(&h, "https://dyn.dns.he.net/nic/update");
		http_opt(&h, "get", NULL);
		http_arg(&h, "hostname", host);
		http_arg(&h, "password", s->token);
		http_arg(&h, "myip", ip[i]);
		if (http_run(&h)) return offline(&h, r);
		if ((rc = dyndns2(&h, r))) return rc;
	}
	return P_OK;
}

PUSH(ydns)
{
	const char *ip[2] = { ip4, ip6 };
	struct http h;
	int i, rc;

	for (i = 0; i < 2; i++) {
		if (!*ip[i]) continue;
		http_new(&h, "https://ydns.io/api/v1/update/");
		http_opt(&h, "get", NULL);
		basic(&h, s);
		http_arg(&h, "host", host);
		http_arg(&h, "ip", ip[i]);
		if (http_run(&h)) return offline(&h, r);
		if ((rc = dyndns2(&h, r))) return rc;
	}
	return P_OK;
}

PUSH(freemyip)
{
	const char *ip[2] = { ip4, ip6 };
	struct http h;
	int i;

	for (i = 0; i < 2; i++) {
		if (!*ip[i]) continue;
		http_new(&h, "https://freemyip.com/update");
		http_opt(&h, "get", NULL);
		http_arg(&h, "domain", host);
		http_arg(&h, "token", s->token);
		http_arg(&h, "myip", ip[i]);
		if (http_run(&h)) return offline(&h, r);
		if (starts(h.body, "ERROR")) return fail(r, P_FATAL, "freemyip.com refused the update: check the host name and token", NULL);
		if (!starts(h.body, "OK")) return refused(&h, r);
	}
	return P_OK;
}

PUSH(freedns)
{
	struct http h;
	const char *t = strstr(s->token, "update.php?");
	char url[700];

	(void)host;
	/* The token, or the whole update URL that the FreeDNS page shows. It goes in
	 * as it is: FreeDNS takes the query itself for the token. */
	t = t ? t + 11 : s->token;
	if (t[strspn(t, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=_.:-")])
		return fail(r, P_FATAL, "this is not a FreeDNS update token", NULL);
	snprintf(url, sizeof(url), "https://freedns.afraid.org/dynamic/update.php?%s&address=%s", t, *ip4 ? ip4 : ip6);
	http_new(&h, url);
	if (http_run(&h)) return offline(&h, r);
	if (strstr(h.body, "Updated") || strstr(h.body, "has not changed")) return P_OK;
	if (strstr(h.body, "ERROR")) return fail(r, P_FATAL, "FreeDNS refused the update: %s", answer(&h));
	return refused(&h, r);
}

/* ---- Cloudflare ---- */
static int cf(struct http *h, const struct service *s, const char *path, const char *method, const char *json, struct result *r)
{
	char t[600];

	snprintf(t, sizeof(t), "https://api.cloudflare.com/client/v4/%s", path);
	http_new(h, t);
	snprintf(t, sizeof(t), "Authorization: Bearer %s", s->token);
	http_opt(h, "header", t);
	if (method) {
		http_opt(h, "request", method);
		http_opt(h, "header", "Content-Type: application/json");
		http_opt(h, "data", json);
	}
	if (http_run(h)) return offline(h, r);
	return strstr(h->body, "\"success\":true") || strstr(h->body, "\"success\": true") ? P_OK : refused(h, r);
}

/* The first "id" that is one: 32 hex digits */
static int cf_id(const struct http *h, char out[40])
{
	const char *p = h->body;

	while ((p = strstr(p, "\"id\":"))) {
		p += 5;
		while (*p == ' ') p++;
		if (*p == '"' && strspn(p + 1, "0123456789abcdef") == 32 && p[33] == '"') {
			snprintf(out, 40, "%.32s", p + 1);
			return 1;
		}
	}
	return 0;
}

static int cf_one(const struct service *s, const char *host, int v6, const char *ip, struct result *r)
{
	char *zone = r->zone[v6], id[40], path[400], json[500];
	const char *type = v6 ? "AAAA" : "A", *d;
	struct http h;
	int rc;

	for (d = host; !zone[0]; d = strchr(d, '.') + 1) {
		if (!strchr(d, '.')) return fail(r, P_FATAL, "the token cannot see a Cloudflare zone for %s", host);
		snprintf(path, sizeof(path), "zones?name=%s", d);
		if ((rc = cf(&h, s, path, NULL, NULL, r))) return rc;
		cf_id(&h, zone);
	}
	snprintf(path, sizeof(path), "zones/%s/dns_records?type=%s&name=%s", zone, type, host);
	if ((rc = cf(&h, s, path, NULL, NULL, r))) {
		if (rc == P_FATAL) zone[0] = 0;
		return rc;
	}
	/* A proxied name answers with Cloudflare's addresses: nothing to check */
	r->proxied[v6] = strstr(h.body, "\"proxied\":true") || strstr(h.body, "\"proxied\": true");
	if (cf_id(&h, id)) {
		snprintf(path, sizeof(path), "zones/%s/dns_records/%s", zone, id);
		snprintf(json, sizeof(json), "{\"content\":\"%s\"}", ip);
		return cf(&h, s, path, "PATCH", json, r);
	}
	snprintf(path, sizeof(path), "zones/%s/dns_records", zone);
	snprintf(json, sizeof(json), "{\"type\":\"%s\",\"name\":\"%s\",\"content\":\"%s\",\"ttl\":60,\"proxied\":false}", type, host, ip);
	return cf(&h, s, path, "POST", json, r);
}

PUSH(cloudflare)
{
	int rc = P_OK;

	if (*ip4) rc = cf_one(s, host, 0, ip4, r);
	if (!rc && *ip6) rc = cf_one(s, host, 1, ip6, r);
	return rc;
}

/* ---- any other ---- */
/* Puts the values into {host}, {ip4}, {ip6}, {user} and {token} */
static int fill(const char *in, char *out, size_t size, const char *const names[], char *const values[])
{
	size_t n = 0, len;
	int i;

	while (*in) {
		for (i = 0; names[i]; i++)
			if (starts(in, names[i])) break;
		len = names[i] ? strlen(values[i]) : 1;
		if (n + len + 1 > size) return -1;
		memcpy(out + n, names[i] ? values[i] : in, len);
		n += len;
		in += names[i] ? strlen(names[i]) : 1;
	}
	out[n] = 0;
	return 0;
}

PUSH(custom)
{
	static const char *const names[] = { "{host}", "{ip4}", "{ip6}", "{user}", "{token}", NULL };
	static char user[605], token[1205], url[4000];
	char name[HOSTLEN * 3], *values[] = { name, (char *)ip4, (char *)ip6, user, token };
	struct http h;
	regex_t re;
	int hit;

	url_encode(host, name, sizeof(name));
	url_encode(s->user, user, sizeof(user));
	url_encode(s->token, token, sizeof(token));
	if (!starts(s->url, "https://")) return fail(r, P_FATAL, "the update URL must start with https://", NULL);
	if (fill(s->url, url, sizeof(url), names, values)) return fail(r, P_FATAL, "the update URL is too long", NULL);
	http_new(&h, url);
	if (s->user[0] && !strstr(s->url, "{user}") && !strstr(s->url, "{token}")) basic(&h, s);
	if (http_run(&h)) return offline(&h, r);
	if (s->match[0]) {
		if (regcomp(&re, s->match, REG_EXTENDED | REG_ICASE | REG_NOSUB | REG_NEWLINE))
			return fail(r, P_FATAL, "the expected answer is not a valid pattern", NULL);
		hit = !regexec(&re, h.body, 0, NULL, 0);
		regfree(&re);
		if (hit) return P_OK;
		return h.code / 100 == 2 ? fail(r, P_RETRY, "unexpected answer: %s", answer(&h)) : refused(&h, r);
	}
	if (starts(h.body, "KO")) return fail(r, P_FATAL, "refused: %s", answer(&h));
	if (starts(h.body, "badauth") || starts(h.body, "nohost") || starts(h.body, "notfqdn") || starts(h.body, "abuse") ||
	    starts(h.body, "911") || starts(h.body, "dnserr") || starts(h.body, "good 127.0.0.1"))
		return dyndns2(&h, r);
	return h.code / 100 == 2 ? P_OK : refused(&h, r);
}

static const struct {
	const char *name;
	int (*push)(const struct service *, const char *, const char *, const char *, struct result *);
} providers[] = {
	{ "desec", push_desec }, { "cloudflare", push_cloudflare }, { "duckdns", push_duckdns }, { "dynv6", push_dynv6 },
	{ "dynu", push_dynu }, { "noip", push_noip }, { "he", push_he }, { "ipv64", push_ipv64 }, { "ydns", push_ydns },
	{ "freemyip", push_freemyip }, { "freedns", push_freedns }, { "dyn", push_dyn }, { "custom", push_custom },
};
#define COUNT	(sizeof(providers) / sizeof(providers[0]))

int provider_known(const char *name)
{
	size_t i;

	for (i = 0; i < COUNT; i++)
		if (!strcmp(name, providers[i].name)) return 1;
	return 0;
}

int provider_push(const struct service *s, const char *host, const char *ip4, const char *ip6, struct result *r)
{
	size_t i;

	for (i = 0; i < COUNT; i++)
		if (!strcmp(s->provider, providers[i].name))
			return providers[i].push(s, host, ip4, ip6, r);
	return fail(r, P_FATAL, "unknown provider %s", s->provider);
}

/* ---- the public DNS ---- */
/* {"Status":0,...,"Answer":[{"name":"x","type":1,"TTL":60,"data":"192.0.2.1"}]} */
int dns_parse(const char *json, int v6, const char *want, char out[IPLEN])
{
	const char *p = strstr(json, "\"Status\":"), *end, *t, *d;
	char ip[IPLEN];
	unsigned char bin[16];
	int status;

	if (!p) return 0;
	status = atoi(p + 9);
	if (status != 0 && status != 3) return 0;
	snprintf(out, IPLEN, "none");
	if (!(p = strstr(p, "\"Answer\":"))) return 1;
	for (; (p = strchr(p, '{')); p = end) {
		if (!(end = strchr(p, '}'))) break;
		t = strstr(p, "\"type\":");
		d = strstr(p, "\"data\":");
		if (!t || !d || t > end || d > end || atoi(t + 7) != (v6 ? 28 : 1)) continue;
		for (d += 7; *d == ' ' || *d == '"'; d++) ;
		if (strcspn(d, "\"") >= sizeof(ip)) continue;
		snprintf(ip, sizeof(ip), "%.*s", (int)strcspn(d, "\""), d);
		if (inet_pton(v6 ? AF_INET6 : AF_INET, ip, bin) != 1) continue;
		/* With several addresses, ours counts. Else the first one. */
		if (!strcmp(out, "none") || ip_same(ip, want)) snprintf(out, IPLEN, "%s", ip);
	}
	return 1;
}

/* Asked by address and over HTTPS, so that neither the router's cache nor a
 * filter gets in between, and it works even if the router's DNS does not. */
int dns_lookup(const char *host, int v6, const char *want, char out[IPLEN])
{
	static const char *const servers[] = {
		"https://1.1.1.1/dns-query", "https://8.8.8.8/resolve", "https://[2606:4700:4700::1111]/dns-query",
	};
	char name[HOSTLEN * 3], url[sizeof(name) + 64];
	struct http h;
	size_t i;

	url_encode(host, name, sizeof(name));
	for (i = 0; i < sizeof(servers) / sizeof(servers[0]); i++) {
		snprintf(url, sizeof(url), "%s?name=%s&type=%s", servers[i], name, v6 ? "AAAA" : "A");
		http_new(&h, url);
		h.host[0] = 0;		/* nothing to look up */
		http_opt(&h, "header", "accept: application/dns-json");
		if (!http_run(&h) && h.code == 200 && dns_parse(h.body, v6, want, out)) return 1;
	}
	return 0;
}

/* The address that the internet sees */
int web_ip4(char out[IPLEN])
{
	static const char *const servers[] = { "https://api.ipify.org", "https://ipv4.icanhazip.com", "https://checkip.amazonaws.com" };
	struct http h;
	size_t i;

	for (i = 0; i < 3; i++) {
		http_new(&h, servers[i]);
		http_opt(&h, "ipv4", NULL);
		if (http_run(&h)) continue;
		h.body[strcspn(h.body, " \r\n")] = 0;
		if (strlen(h.body) < INET_ADDRSTRLEN && !strchr(h.body, ':') && ip_public(h.body)) {
			snprintf(out, IPLEN, "%.45s", h.body);
			return 1;
		}
	}
	return 0;
}

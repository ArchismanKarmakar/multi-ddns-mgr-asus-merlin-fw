/*
 * HTTPS, by the firmware's curl and with the firmware's certificates, so that
 * both are kept up to date with the firmware. Everything goes to curl through a
 * pipe: arguments can be read by every process, and there are tokens in it.
 */
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "multiddnsd.h"

static void put(struct http *h, const char *s, int quote)
{
	for (; *s; s++) {
		if (h->len + 3 > sizeof(h->cfg)) {
			h->full = 1;
			return;
		}
		if (quote && (*s == '"' || *s == '\\'))
			h->cfg[h->len++] = '\\';
		h->cfg[h->len++] = *s;
	}
	h->cfg[h->len] = 0;
}

void http_opt(struct http *h, const char *name, const char *value)
{
	put(h, name, 0);
	if (value) {
		put(h, " = \"", 0);
		put(h, value, 1);
		put(h, "\"", 0);
	}
	put(h, "\n", 0);
}

void http_arg(struct http *h, const char *name, const char *value)
{
	put(h, "data-urlencode = \"", 0);
	put(h, name, 1);
	put(h, "=", 0);
	put(h, value, 1);
	put(h, "\"\n", 0);
}

void http_new(struct http *h, const char *url)
{
	const char *p = strstr(url, "://"), *at;
	size_t n;

	memset(h, 0, sizeof(*h));
	h->port = 443;
	if (p) {
		p += 3;
		n = strcspn(p, "/?#");
		if ((at = memchr(p, '@', n))) {
			n -= at + 1 - p;
			p = at + 1;
		}
		if (*p != '[') {
			size_t k = strcspn(p, ":/?#");

			snprintf(h->host, sizeof(h->host), "%.*s", (int)(k < 255 ? k : 255), p);
			if (k < n && p[k] == ':')
				h->port = atoi(p + k + 1);
		}
	}
	http_opt(h, "url", url);
	http_opt(h, "silent", NULL);
	http_opt(h, "show-error", NULL);
	http_opt(h, "globoff", NULL);
	http_opt(h, "proto", "=https");		/* never in the clear */
	http_opt(h, "tlsv1.2", NULL);
	http_opt(h, "connect-timeout", "10");
	http_opt(h, "max-time", "30");
	http_opt(h, "user-agent", "multiddns/" VERSION " (Asuswrt-Merlin)");
	http_opt(h, "local-port", LOCAL_PORTS);
	put(h, "write-out = \"\\n%{http_code}\"\n", 0);
}

static int once(struct http *h)
{
	char *argv[] = { "curl", "-q", "-K", "-", NULL };
	char out[sizeof(h->body) + 8], err[256], *nl, *e;
	int rc;

	if (h->full) {
		snprintf(h->error, sizeof(h->error), "the request is too long");
		return -1;
	}
	rc = run(argv, h->cfg, out, sizeof(out), err, sizeof(err));
	if (rc) {
		/* "curl: (28) Connection timed out" */
		err[strcspn(err, "\r\n")] = 0;
		e = strstr(err, ") ");
		snprintf(h->error, sizeof(h->error), "no connection: %.130s", rc < 0 || rc == 127 ? "curl did not run" : e ? e + 2 : err);
		return rc;
	}
	if ((nl = strrchr(out, '\n'))) {
		*nl = 0;
		h->code = atoi(nl + 1);
	}
	snprintf(h->body, sizeof(h->body), "%.*s", (int)sizeof(h->body) - 1, out);
	return 0;
}

int http_run(struct http *h)
{
	char ip[IPLEN], opt[400];
	size_t len = h->len;
	int rc = once(h), v6;

	/* No address, refused, or the wrong server: the router's own DNS may be
	 * down or lie. Look the provider up ourselves. */
	if ((rc == 6 || rc == 7 || rc == 35 || rc == 60) && h->host[0] && !ip_public(h->host)) {
		for (v6 = 0; v6 < 2 && rc; v6++) {
			if (!dns_lookup(h->host, v6, "", ip))
				break;		/* no connection at all */
			if (!ip_public(ip))
				continue;
			h->len = len;
			h->cfg[len] = 0;
			snprintf(opt, sizeof(opt), v6 ? "%s:%d:[%s]" : "%s:%d:%s", h->host, h->port, ip);
			http_opt(h, "resolve", opt);
			if (once(h) == 0)
				rc = 0;
		}
	}
	return rc;
}

void url_encode(const char *in, char *out, size_t size)
{
	size_t n = 0;

	for (; *in && n + 4 < size; in++) {
		if (isalnum((unsigned char)*in) || strchr("._~-", *in))
			out[n++] = *in;
		else
			n += snprintf(out + n, 4, "%%%02X", (unsigned char)*in);
	}
	out[n] = 0;
}

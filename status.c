/* The file that the web page reads. Tokens never get in there. */
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "multiddnsd.h"

/* A JSON string. "<" would start a template of the router's web server. */
static void js(FILE *f, const char *s)
{
	fputc('"', f);
	for (; *s; s++)
		if ((unsigned char)*s >= ' ' && !strchr("\\\"<>", *s)) fputc(*s, f);
	fputc('"', f);
}

static void field(FILE *f, const char *name, const char *s) { fprintf(f, ",\"%s\":", name); js(f, s); }

/* Settings are written as in a URL, so that any character survives */
static void setting(FILE *f, const char *name, const char *s)
{
	char t[2800];

	url_encode(s, t, sizeof(t));
	fprintf(f, ",\"%s\":\"%s\"", name, t);
}

static void line_of(const char *dir, const char *name, char *out, size_t size)
{
	char path[300];
	FILE *f;

	out[0] = 0;
	snprintf(path, sizeof(path), "%s/%s", dir, name);
	if (!(f = fopen(path, "re"))) return;
	if (!fgets(out, size, f)) out[0] = 0;
	out[strcspn(out, "\r\n")] = 0;
	fclose(f);
}

static void history(FILE *f, const char *dir)
{
	char path[300], line[LINELEN + 20];
	FILE *h;
	int n = 0;

	snprintf(path, sizeof(path), "%s/history", dir);
	if (!(h = fopen(path, "re"))) return;
	while (fgets(line, sizeof(line), h)) {
		line[strcspn(line, "\r\n")] = 0;
		if (n++) fputc(',', f);
		js(f, line);
	}
	fclose(h);
}

void asus_read(struct asus *a)
{
	char v[8];

	nv_get("ddns_enable_x", v, sizeof(v));
	a->on = !strcmp(v, "1");
	nv_get("ddns_hostname_x", a->name, sizeof(a->name));
	nv_get("ddns_server_x", a->server, sizeof(a->server));
	nv_get("ddns_ipv6_update", a->ipv6, sizeof(a->ipv6));
}

void status_write(const char *web, const char *dir, const struct config *c, const struct state *st,
		  const struct asus *a, const char *ip[2], int running)
{
	static const char *const src[] = { "auto", "wan", "web", "lan" };
	char tmp[300], path[300], t[700];
	FILE *f;
	int i, n = 0;

	snprintf(tmp, sizeof(tmp), "%s/status.%d", web, (int)getpid());
	snprintf(path, sizeof(path), "%s/status.json", web);
	if (!(f = fopen(tmp, "we"))) return;
	fprintf(f, "{\"version\":\"" VERSION "\",\"running\":%d,\"time\":%lld", running, (long long)time(NULL));
	field(f, "ip4", ip[0]);
	field(f, "ip6", ip[1]);
	fprintf(f, ",\"settings\":{\"ENABLED\":\"%d\",\"IP4_SOURCE\":\"%s\",\"IP6_SOURCE\":\"%s\",\"FORCE_DAYS\":\"%d\",\"VERIFY_MIN\":\"%d\",\"FIREWALL\":\"%d\"}",
		c->enabled, src[c->src4], src[c->src6], c->force_days, c->verify_min, c->firewall);
	line_of(dir, "fw.state", t, sizeof(t));
	fprintf(f, ",\"fw\":{\"state\":"); js(f, t);
	line_of(dir, "fw.dropped", t, sizeof(t)); field(f, "dropped", t);
	fprintf(f, "},\"asus\":{\"on\":%d", a->on);
	field(f, "name", a->name); field(f, "server", a->server); field(f, "ipv6", a->ipv6);
	field(f, "dns4", a->dns[0]); field(f, "dns6", a->dns[1]);
	fprintf(f, "},\"services\":[");
	for (i = 1; i <= SLOTS; i++) {
		const struct service *s = &c->svc[i];
		const struct record *r = st[i].rec;

		if (!s->provider[0]) continue;
		fprintf(f, "%s{\"id\":%d,\"time4\":%lld,\"time6\":%lld,\"token\":%d,\"proxied\":%d", n++ ? "," : "", i,
			(long long)r[0].sent_at, (long long)r[1].sent_at, s->token[0] != 0, r[0].proxied || r[1].proxied);
		field(f, "dns4", r[0].dns); field(f, "dns6", r[1].dns); field(f, "error", st[i].error);
		setting(f, "ON", s->on ? "1" : "0"); setting(f, "PROVIDER", s->provider);
		setting(f, "HOST4", s->host[0]); setting(f, "HOST6", s->host[1]);
		setting(f, "USERNAME", s->user); setting(f, "URL", s->url); setting(f, "MATCH", s->match);
		fputc('}', f);
	}
	fprintf(f, "],\"history\":[");
	history(f, dir);
	line_of(dir, "result.json", t, sizeof(t));	/* by multiddns.sh, for the page */
	fprintf(f, "],\"result\":%s}\n", t[0] ? t : "null");
	if (ferror(f) | fclose(f) || rename(tmp, path)) unlink(tmp);
}

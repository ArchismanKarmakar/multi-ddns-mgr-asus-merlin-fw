/* Settings. multiddns.sh writes the file, and checks everything before. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "multiddnsd.h"

static void copy(char *to, size_t size, const char *from) { snprintf(to, size, "%s", from); }

static int within(const char *v, int min, int max, int other)
{
	char *end;
	long n = strtol(v, &end, 10);

	return *v && !*end && n >= min && n <= max ? (int)n : other;
}

static void set_service(struct service *s, const char *key, const char *v)
{
	if (!strcmp(key, "ON")) s->on = strcmp(v, "0") != 0;
	else if (!strcmp(key, "PROVIDER")) copy(s->provider, sizeof(s->provider), v);
	else if (!strcmp(key, "HOST4")) copy(s->host[0], sizeof(s->host[0]), v);
	else if (!strcmp(key, "HOST6")) copy(s->host[1], sizeof(s->host[1]), v);
	else if (!strcmp(key, "USERNAME")) copy(s->user, sizeof(s->user), v);
	else if (!strcmp(key, "TOKEN")) copy(s->token, sizeof(s->token), v);
	else if (!strcmp(key, "URL")) copy(s->url, sizeof(s->url), v);
	else if (!strcmp(key, "MATCH")) copy(s->match, sizeof(s->match), v);
}

int conf_read(struct config *c, const char *path)
{
	char line[1200], *v;
	FILE *f = fopen(path, "re");
	int i;

	if (!f)
		return -1;
	memset(c, 0, sizeof(*c));
	c->force_days = 7;
	c->verify_min = 15;
	c->firewall = 1;
	for (i = 1; i <= SLOTS; i++)
		c->svc[i].on = 1;
	while (fgets(line, sizeof(line), f)) {
		line[strcspn(line, "\r\n")] = 0;
		if (line[0] == '#' || !(v = strchr(line, '=')))
			continue;
		*v++ = 0;
		if (line[0] == 'S' && line[1] >= '1' && line[1] <= '0' + SLOTS && line[2] == '_')
			set_service(&c->svc[line[1] - '0'], line + 3, v);
		else if (!strcmp(line, "ENABLED")) c->enabled = !strcmp(v, "1");
		else if (!strcmp(line, "FORCE_DAYS")) c->force_days = within(v, 0, 30, 7);
		else if (!strcmp(line, "VERIFY_MIN")) c->verify_min = within(v, 5, 60, 15);
		else if (!strcmp(line, "FIREWALL")) c->firewall = strcmp(v, "0") != 0;
		else if (!strcmp(line, "IP4_SOURCE")) c->src4 = !strcmp(v, "wan") ? SRC_WAN : !strcmp(v, "web") ? SRC_WEB : SRC_AUTO;
		else if (!strcmp(line, "IP6_SOURCE")) c->src6 = !strcmp(v, "wan") ? SRC_WAN : !strcmp(v, "lan") ? SRC_LAN : SRC_AUTO;
	}
	fclose(f);
	return 0;
}

int svc_active(const struct service *s)
{
	return s->on && provider_known(s->provider) && (s->host[0][0] || s->host[1][0]);
}

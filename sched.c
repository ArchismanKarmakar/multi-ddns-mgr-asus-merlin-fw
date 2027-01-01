/* When to send what. No clock and no network in here, so that it can be tested. */
#include <stdio.h>
#include <string.h>

#include "multiddnsd.h"

#define RESEND	1800	/* a record that is wrong is sent again at most this often */
#define FATAL	3600	/* a refused login is tried again after this long */
#define SETTLE	120	/* look at the result this long after sending */

int64_t ms_of(const struct now *n, int64_t seconds) { return seconds * 1000 / n->speed; }

static void key(char *out, size_t size, const struct service *s, int i, const char *ip)
{
	snprintf(out, size, "%s %s %s", s->provider, s->host[i], ip);
}

static void key_all(char *out, size_t size, const struct service *s, const char *ip[2])
{
	snprintf(out, size, "%s %s %s %s", s->host[0], ip[0], s->host[1], ip[1]);
}

static int want(const struct config *c, const struct service *s, const struct state *st, const char *ip[2], const struct now *n, int i)
{
	const struct record *r = &st->rec[i];
	char k[sizeof(r->sent)];
	int64_t age;

	if (!s->host[i][0] || !ip[i][0]) return 0;
	if (st->force) return 1;
	key(k, sizeof(k), s, i, ip[i]);
	if (strcmp(k, r->sent)) return 1;
	age = (n->wall - r->sent_at) * n->speed;
	if (c->force_days && age >= (int64_t)c->force_days * 86400) return 1;
	return r->wrong && age >= RESEND;
}

int sched_due(const struct config *c, const struct service *s, const struct state *st,
	      const char *ip[2], const struct now *n, int need[2])
{
	char k[sizeof(st->tried)];

	need[0] = want(c, s, st, ip, n, 0);
	need[1] = want(c, s, st, ip, n, 1);
	if (!need[0] && !need[1]) return 0;
	key_all(k, sizeof(k), s, ip);
	/* After a failure wait a while, unless the addresses are new */
	return st->force || strcmp(k, st->tried) || n->ms >= st->next;
}

void sched_started(const struct service *s, struct state *st, const char *ip[2])
{
	char k[sizeof(st->tried)];

	key_all(k, sizeof(k), s, ip);
	if (strcmp(k, st->tried)) st->fails = 0;
	strcpy(st->tried, k);
	st->force = 0;
}

int sched_result(const struct service *s, struct state *st, const char *ip[2], const struct result *r,
		 const struct now *n, char line[2][LINELEN])
{
	static const int wait[] = { 60, 120, 300, 300, 900 };
	char k[sizeof(st->rec[0].sent)];
	int i, lines = 0;

	for (i = 0; i < 2; i++) {
		struct record *rec = &st->rec[i];

		if (r->zone[i][0] || r->rc == P_FATAL) strcpy(rec->zone, r->zone[i]);
		if (!r->done[i]) continue;
		key(k, sizeof(k), s, i, ip[i]);
		if (strcmp(k, rec->sent))
			snprintf(line[lines++], LINELEN, "%s: %s is now %s", s->provider, s->host[i], ip[i]);
		else if (rec->wrong)
			snprintf(line[lines++], LINELEN, "%s: %s was wrong in the DNS, sent %s again", s->provider, s->host[i], ip[i]);
		strcpy(rec->sent, k);
		rec->sent_at = n->wall;
		rec->wrong = 0;
		rec->proxied = r->proxied[i];
		st->verify = n->ms + ms_of(n, SETTLE);
	}
	if (r->rc == P_OK) {
		st->fails = 0;
		st->next = 0;
		st->error[0] = 0;
		return lines;
	}
	st->next = n->ms + ms_of(n, r->rc == P_FATAL ? FATAL : wait[st->fails < 4 ? st->fails : 4]);
	st->fails++;
	if (strcmp(st->error, r->error) && lines < 2)
		snprintf(line[lines++], LINELEN, "%s %s: not updated: %s", s->provider, s->host[0][0] ? s->host[0] : s->host[1], r->error);
	snprintf(st->error, sizeof(st->error), "%s", r->error);
	return lines;
}

void sched_checked(const struct service *s, struct state *st, const char *ip[2], int v6, const char *dns)
{
	struct record *r = &st->rec[v6];
	char k[sizeof(r->sent)];

	snprintf(r->dns, sizeof(r->dns), "%s", dns);
	key(k, sizeof(k), s, v6, ip[v6]);
	/* It is only wrong if we have sent something else */
	r->wrong = ip[v6][0] && !r->proxied && !strcmp(k, r->sent) && !ip_same(dns, ip[v6]);
}

/* Until when there is nothing to do for this service */
int64_t sched_next(const struct service *s, const struct state *st, const char *ip[2], const struct config *c, const struct now *n)
{
	int need[2];
	int64_t t = n->ms + 60000;

	if (!st->pushing && !sched_due(c, s, st, ip, n, need) && (need[0] || need[1]) && st->next < t) t = st->next;
	if (!st->checking && st->verify < t) t = st->verify;
	return t;
}

/*
 * multiddnsd: keeps DDNS names at several providers up to date. Part of
 * Multi DDNS Manager (ArchismanCoder) for Asuswrt-Merlin.
 *
 * conf.c      settings          addr.c      the router's addresses
 * http.c      HTTPS, by curl    provider.c  what each provider wants to hear
 * sched.c     when to send      status.c    the file for the web page
 * multiddnsd.c  the daemon
 */
#ifndef MULTIDDNSD_H
#define MULTIDDNSD_H

#include <netinet/in.h>
#include <stddef.h>
#include <stdint.h>

#define VERSION		"0.1.0"
#define SLOTS		8
#define IPLEN		INET6_ADDRSTRLEN
#define LINELEN		600
#define HOSTLEN		254
/* Every connection comes from one of these, and nothing else on the router
 * uses them: below the range for outgoing connections. The firewall rules
 * in multiddns.sh know our traffic by them. */
#define LOCAL_PORTS	"23400-23599"

/* ---- conf.c ---- */
enum source { SRC_AUTO, SRC_WAN, SRC_WEB, SRC_LAN };

struct service {
	int on;
	char provider[16];	/* empty: not in use */
	char host[2][HOSTLEN];	/* for IPv4 and IPv6 */
	char user[201], token[401], url[901], match[201];
};

struct config {
	int enabled;
	enum source src4, src6;
	int force_days, verify_min;
	int firewall;
	struct service svc[SLOTS + 1];	/* from 1 */
};

int conf_read(struct config *c, const char *path);
int svc_active(const struct service *s);

/* ---- addr.c ---- */
int ip_public(const char *ip);
int ip_same(const char *a, const char *b);
/* The router's IPv6 address for the world. proc: where the kernel's lists are */
void addr6_pick(const char *proc, const char *lan_if, enum source src, char out[IPLEN]);
void addr4_wan(char out[IPLEN]);
void nv_get(const char *key, char *out, size_t size);
int run(char *const argv[], const char *in, char *out, size_t size, char *err, size_t esize);

/* ---- http.c ---- */
struct http {
	char cfg[8192];		/* for curl, which reads it from a pipe */
	size_t len;
	int full;
	char host[256];
	int port;
	int code;		/* of the answer */
	char body[6001];
	char error[160];	/* why there is no answer */
};

void http_new(struct http *h, const char *url);
void http_opt(struct http *h, const char *name, const char *value);	/* value may be NULL */
void http_arg(struct http *h, const char *name, const char *value);	/* in the query */
int http_run(struct http *h);		/* 0 if there is an answer */
void url_encode(const char *in, char *out, size_t size);

/* ---- provider.c ---- */
enum { P_OK, P_RETRY, P_FATAL };	/* done, try again soon, pointless until something changes */

struct result {
	int rc;
	int done[2];			/* which records were sent */
	int proxied[2];
	char zone[2][40];		/* Cloudflare, to ask only once */
	char error[200];
};

int provider_known(const char *name);
/* Both addresses may be empty: leave that record alone */
int provider_push(const struct service *s, const char *host, const char *ip4, const char *ip6, struct result *r);
/* 1: out is the answer, "none" for no record. 0: could not ask */
int dns_lookup(const char *host, int v6, const char *want, char out[IPLEN]);
int dns_parse(const char *json, int v6, const char *want, char out[IPLEN]);
int web_ip4(char out[IPLEN]);

/* ---- sched.c ---- */
struct now {
	int64_t ms;		/* monotonic */
	int64_t wall;		/* seconds */
	int speed;		/* 1. More for tests: time passes faster */
};

struct record {
	char sent[300 + IPLEN];	/* provider, name and address */
	int64_t sent_at;
	char dns[IPLEN];	/* what the DNS says: an address, "none", or nothing yet */
	int wrong;
	int proxied;
	char zone[40];
};

struct state {
	struct record rec[2];
	char tried[640];
	int fails, force;
	int64_t next, verify;	/* ms */
	char error[200];
	int pushing, checking;
};

/* Which records have to be sent now? 0: nothing to do, or too early after a failure */
int sched_due(const struct config *c, const struct service *s, const struct state *st,
	      const char *ip[2], const struct now *n, int need[2]);
void sched_started(const struct service *s, struct state *st, const char *ip[2]);
/* What has happened, in words for the log: up to 2 lines, returns how many */
int sched_result(const struct service *s, struct state *st, const char *ip[2], const struct result *r,
		 const struct now *n, char line[2][LINELEN]);
void sched_checked(const struct service *s, struct state *st, const char *ip[2], int v6, const char *dns);
int64_t sched_next(const struct service *s, const struct state *st, const char *ip[2], const struct config *c, const struct now *n);
int64_t ms_of(const struct now *n, int64_t seconds);

/* ---- status.c ---- */
struct asus { int on; char name[HOSTLEN], server[64], ipv6[4]; char dns[2][IPLEN]; int64_t verify; int checking; };

void status_write(const char *web, const char *run_dir, const struct config *c, const struct state *st,
		  const struct asus *a, const char *ip[2], int running);
void asus_read(struct asus *a);

#endif

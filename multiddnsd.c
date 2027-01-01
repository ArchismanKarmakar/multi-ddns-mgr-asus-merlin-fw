/*
 * multiddnsd - the daemon of Multi DDNS Manager (ArchismanCoder)
 *
 * It sleeps until the kernel reports a new address or route, a minute has
 * passed, or multiddns.sh has something to say. Everything that talks to a
 * provider runs in a child process of its own: one that hangs or fails cannot
 * hold up another one, or the daemon. It opens no port; multiddns.sh talks to
 * it through a socket file that only the administrator can open.
 */
#include <errno.h>
#include <fcntl.h>
#include <linux/netlink.h>
#include <linux/rtnetlink.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>

#include "multiddnsd.h"

#define CLOCK_SET	1704067200	/* 2024. Before that the clock has not been set */
#define JOB_MAX		150		/* seconds for one job, all its tries included */
#define CLIENT_MAX	100		/* and for one that waits for the result */
#define SETTLE_MS	2000		/* addresses often change several times in a row */
#define CLIENTS		8

enum kind { NONE, PUSH, CHECK, WEBIP };
struct job {
	enum kind kind;
	int slot;			/* 0 for CHECK: the router's own DDNS */
	pid_t pid;
	int fd;
	int64_t until;
	char ip[2][IPLEN];		/* as it was when the job started */
	int stale;			/* the service has been changed since */
};
struct answer {				/* smaller than what a pipe takes in one go */
	struct result r;
	int known[2];
	char dns[2][IPLEN];
};
struct client { int fd, slot; int64_t until; };	/* slot 0: all */

static const char *run_dir, *conf_path, *web_dir, *proc_dir;
static struct config conf;
static struct state st[SLOTS + 1];
static struct asus asus;
static struct job jobs[2 * SLOTS + 2];
static struct client clients[CLIENTS];
static char ip4[IPLEN], ip6[IPLEN], wan4[IPLEN], webip[IPLEN];
static const char *ip[2] = { ip4, ip6 };
static int64_t webip_at = -1, webip_next;
static int dirty, speed = 1;
static volatile sig_atomic_t stopping;

static void on_signal(int sig) { (void)sig; stopping = 1; }

static struct now now(void)
{
	struct timespec t;
	struct now n;

	clock_gettime(CLOCK_MONOTONIC, &t);
	n.ms = (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
	n.wall = time(NULL);
	n.speed = speed;
	return n;
}

static void path(char *out, size_t size, const char *name) { snprintf(out, size, "%s/%s", run_dir, name); }

/* To the system log, and to the list on the page */
__attribute__((format(printf, 1, 2))) static void note(const char *fmt, ...)
{
	static char keep[40][LINELEN + 20];
	char text[LINELEN], name[300], tmp[300], when[32];
	time_t t = time(NULL);
	struct stat sb;
	va_list ap;
	FILE *f;
	int n = 0, i;

	va_start(ap, fmt);
	vsnprintf(text, sizeof(text), fmt, ap);
	va_end(ap);
	syslog(LOG_NOTICE, "%s", text);
	strftime(when, sizeof(when), "%d %b %H:%M:%S", localtime(&t));
	path(name, sizeof(name), "history");
	if (!stat(name, &sb) && sb.st_size > 8192 && (f = fopen(name, "re"))) {
		while (fgets(keep[n % 40], sizeof(keep[0]), f)) n++;
		fclose(f);
		path(tmp, sizeof(tmp), "history.new");
		if ((f = fopen(tmp, "we"))) {
			for (i = n > 40 ? n - 40 : 0; i < n; i++) fputs(keep[i % 40], f);
			if (ferror(f) | fclose(f) || rename(tmp, name)) unlink(tmp);
		}
	}
	if ((f = fopen(name, "ae"))) {
		fprintf(f, "%s  %s\n", when, text);
		fclose(f);
	}
	dirty = 1;
}

/* ---- what was sent, kept over a restart of the daemon ---- */
static void sent_save(void)
{
	char name[300], tmp[300];
	FILE *f;
	int i, j;

	path(name, sizeof(name), "sent");
	path(tmp, sizeof(tmp), "sent.new");
	if (!(f = fopen(tmp, "we"))) return;
	for (i = 1; i <= SLOTS; i++)
		for (j = 0; j < 2; j++)
			if (st[i].rec[j].sent[0])
				fprintf(f, "%d %d %lld %d %s\n", i, j, (long long)st[i].rec[j].sent_at, st[i].rec[j].proxied, st[i].rec[j].sent);
	if (ferror(f) | fclose(f) || rename(tmp, name)) unlink(tmp);
}

static void sent_load(void)
{
	char name[300], line[500];
	int i, j, proxied, at;
	long long t;
	FILE *f;

	path(name, sizeof(name), "sent");
	if (!(f = fopen(name, "re"))) return;
	while (fgets(line, sizeof(line), f)) {
		line[strcspn(line, "\n")] = 0;
		if (sscanf(line, "%d %d %lld %d %n", &i, &j, &t, &proxied, &at) != 4 || i < 1 || i > SLOTS || j < 0 || j > 1) continue;
		snprintf(st[i].rec[j].sent, sizeof(st[i].rec[j].sent), "%s", line + at);
		st[i].rec[j].sent_at = t;
		st[i].rec[j].proxied = proxied;
	}
	fclose(f);
}

/* ---- jobs ---- */
static struct job *job_new(enum kind kind, int slot)
{
	struct job *j;

	for (j = jobs; j < jobs + sizeof(jobs) / sizeof(jobs[0]); j++)
		if (j->kind == NONE) {
			memset(j, 0, sizeof(*j));
			j->slot = slot;
			strcpy(j->ip[0], ip4);
			strcpy(j->ip[1], ip6);
			j->kind = kind;
			return j;
		}
	return NULL;
}

static void work_push(const struct service *s, const struct state *t, const int need[2], const char *a4, const char *a6, struct result *r)
{
	struct result one;
	int i;

	for (i = 0; i < 2; i++) strcpy(r->zone[i], t->rec[i].zone);
	if (!strcmp(s->host[0], s->host[1])) {
		/* One name for both. Some providers drop what is not mentioned. */
		r->rc = provider_push(s, s->host[0], a4, a6, r);
		r->done[0] = !r->rc && *a4;
		r->done[1] = !r->rc && *a6;
		return;
	}
	for (i = 0; i < 2; i++) {
		if (!need[i]) continue;
		one = *r;
		one.error[0] = 0;
		one.rc = provider_push(s, s->host[i], i ? "" : a4, i ? a6 : "", &one);
		r->done[i] = !one.rc;
		r->proxied[i] = one.proxied[i];
		strcpy(r->zone[i], one.zone[i]);
		if (one.rc > r->rc) {
			r->rc = one.rc;
			strcpy(r->error, one.error);
		}
	}
}

static int job_start(enum kind kind, int slot, const int need[2])
{
	struct job *j = job_new(kind, slot);
	const struct service *s = &conf.svc[slot];
	struct answer a;
	int fd[2], i;

	if (!j) return 0;
	if (pipe2(fd, O_CLOEXEC) < 0) {
		j->kind = NONE;
		return 0;
	}
	j->pid = fork();
	if (j->pid == 0) {
		setpgid(0, 0);
		prctl(PR_SET_PDEATHSIG, SIGKILL);
		signal(SIGTERM, SIG_DFL);
		signal(SIGINT, SIG_DFL);
		memset(&a, 0, sizeof(a));
		if (kind == PUSH)
			work_push(s, &st[slot], need, ip4, ip6, &a.r);
		else if (kind == WEBIP)
			a.known[0] = web_ip4(a.dns[0]);
		else for (i = 0; i < 2; i++) {
			const char *host = slot ? s->host[i] : asus.name;

			if (host[0]) a.known[i] = dns_lookup(host, i, ip[i], a.dns[i]);
		}
		_exit(write(fd[1], &a, sizeof(a)) != sizeof(a));
	}
	close(fd[1]);
	if (j->pid < 0) {
		close(fd[0]);
		j->kind = NONE;
		return 0;
	}
	setpgid(j->pid, j->pid);
	j->fd = fd[0];
	j->until = now().ms + JOB_MAX * 1000;
	return 1;
}

static void job_end(struct job *j)
{
	struct now n = now();
	struct answer a;
	struct state *t = &st[j->slot];
	const char *at[2] = { j->ip[0], j->ip[1] };
	char line[2][LINELEN];
	int ok, i, lines;

	ok = read(j->fd, &a, sizeof(a)) == sizeof(a);
	close(j->fd);
	kill(-j->pid, SIGKILL);
	while (waitpid(j->pid, NULL, 0) < 0 && errno == EINTR) ;
	if (!ok) {
		memset(&a, 0, sizeof(a));
		a.r.rc = P_RETRY;
		snprintf(a.r.error, sizeof(a.r.error), "no answer from the provider");
	}
	dirty = 1;
	if (j->kind == WEBIP) {
		if (a.known[0]) strcpy(webip, a.dns[0]);
		webip_at = n.ms;
		webip_next = n.ms + ms_of(&n, a.known[0] ? 300 : 60);
	} else if (j->slot == 0) {
		asus.checking = 0;
		for (i = 0; i < 2; i++)
			if (a.known[i]) strcpy(asus.dns[i], a.dns[i]);
	} else if (j->kind == PUSH) {
		t->pushing = 0;
		if (!j->stale) {
			lines = sched_result(&conf.svc[j->slot], t, at, &a.r, &n, line);
			for (i = 0; i < lines; i++) note("%s", line[i]);
			sent_save();
		}
	} else {
		t->checking = 0;
		for (i = 0; i < 2 && !j->stale; i++)
			if (a.known[i]) sched_checked(&conf.svc[j->slot], t, at, i, a.dns[i]);
	}
	j->kind = NONE;
}

/* Starts everything that is due. Returns until when it may sleep. */
static int64_t pump(void)
{
	struct now n = now();
	int64_t next = n.ms + 60000, t;
	int i, need[2];

	if (n.wall < CLOCK_SET) return n.ms + 5000;	/* no certificate would be valid */
	if (conf.src4 == SRC_WEB || (wan4[0] && conf.src4 == SRC_AUTO && !ip_public(wan4))) {
		for (i = 0; i < (int)(sizeof(jobs) / sizeof(jobs[0])) && jobs[i].kind != WEBIP; i++) ;
		if (wan4[0] && i == (int)(sizeof(jobs) / sizeof(jobs[0])) && n.ms >= webip_next) job_start(WEBIP, 0, NULL);
		if (webip_next > n.ms && webip_next < next) next = webip_next;
	}
	if (!ip4[0] && !ip6[0]) return next;
	for (i = 1; i <= SLOTS; i++) {
		if (!svc_active(&conf.svc[i])) continue;
		if (!st[i].pushing && sched_due(&conf, &conf.svc[i], &st[i], ip, &n, need) && job_start(PUSH, i, need)) {
			st[i].pushing = 1;
			sched_started(&conf.svc[i], &st[i], ip);
			/* The check would only see what was there before */
			st[i].verify = n.ms + ms_of(&n, 120);
		}
		if (!st[i].checking && n.ms >= st[i].verify && job_start(CHECK, i, NULL)) {
			st[i].checking = 1;
			st[i].verify = n.ms + ms_of(&n, conf.verify_min * 60);
		}
		t = sched_next(&conf.svc[i], &st[i], ip, &conf, &n);
		if (t < next) next = t;
	}
	if (asus.on && asus.name[0] && !asus.checking && n.ms >= asus.verify && job_start(CHECK, 0, NULL)) {
		asus.checking = 1;
		asus.verify = n.ms + ms_of(&n, conf.verify_min * 60);
	}
	if (asus.on && asus.verify < next) next = asus.verify;
	return next;
}

/* ---- the surroundings ---- */
static void look(void)
{
	char a4[IPLEN], a6[IPLEN], lan[32], name[HOSTLEN];

	addr4_wan(a4);
	nv_get("lan_ifname", lan, sizeof(lan));
	addr6_pick(proc_dir, lan[0] ? lan : "br0", conf.src6, a6);
	if (strcmp(a4, wan4)) {
		strcpy(wan4, a4);
		webip[0] = 0;
		webip_next = 0;
	}
	if (conf.src4 == SRC_WEB || (conf.src4 == SRC_AUTO && wan4[0] && !ip_public(wan4)))
		strcpy(a4, wan4[0] ? webip : "");
	if (strcmp(a4, ip4) || strcmp(a6, ip6)) dirty = 1;
	strcpy(ip4, a4);
	strcpy(ip6, a6);
	strcpy(name, asus.name);
	asus_read(&asus);
	if (strcmp(name, asus.name)) {
		asus.dns[0][0] = asus.dns[1][0] = 0;
		asus.verify = 0;
		dirty = 1;
	}
}

static void reset(int slot)
{
	struct state *t = &st[slot];
	int pushing = t->pushing, checking = t->checking, i;

	memset(t, 0, sizeof(*t));
	t->pushing = pushing;
	t->checking = checking;
	for (i = 0; i < (int)(sizeof(jobs) / sizeof(jobs[0])); i++)
		if (jobs[i].kind != NONE && jobs[i].kind != WEBIP && jobs[i].slot == slot) {
			jobs[i].stale = 1;
			jobs[i].until = 0;	/* and have it out of the way */
		}
	dirty = 1;
}

static void reload(void)
{
	static struct config c;
	int i;

	if (conf_read(&c, conf_path)) return;	/* keep what we have */
	for (i = 1; i <= SLOTS; i++)
		if (memcmp(&c.svc[i], &conf.svc[i], sizeof(c.svc[i]))) reset(i);
	if (c.src4 != conf.src4) webip_next = 0;
	conf = c;
	sent_save();
	look();
	dirty = 1;
}

/* ---- multiddns.sh ---- */
static int slot_busy(int slot)
{
	struct now n = now();
	int need[2];

	if (!conf.enabled || n.wall < CLOCK_SET || !svc_active(&conf.svc[slot])) return 0;
	return st[slot].pushing || ((ip4[0] || ip6[0]) && sched_due(&conf, &conf.svc[slot], &st[slot], ip, &n, need));
}

static void reply(struct client *c, const char *text)
{
	char t[300];

	snprintf(t, sizeof(t), "%s\n", text);
	if (send(c->fd, t, strlen(t), MSG_NOSIGNAL | MSG_DONTWAIT) < 0) { /* it has gone away */ }
	close(c->fd);
	c->fd = -1;
}

static void clients_serve(void)
{
	struct client *c;
	int i, busy;

	for (c = clients; c < clients + CLIENTS; c++) {
		if (c->fd < 0) continue;
		for (busy = 0, i = 1; i <= SLOTS; i++)
			if (!c->slot || c->slot == i) busy |= slot_busy(i);
		if (!busy || now().ms > c->until) reply(c, c->slot ? st[c->slot].error : "");
	}
}

static void command(int lfd)
{
	struct timeval tv = { 2, 0 };
	int fd = accept4(lfd, NULL, NULL, SOCK_CLOEXEC), slot = 0, i;
	char line[64], word[32], name[300];
	struct client one, *c;
	ssize_t n;

	if (fd < 0) return;
	setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
	n = recv(fd, line, sizeof(line) - 1, 0);
	line[n > 0 ? n : 0] = 0;
	one.fd = fd;
	if (sscanf(line, "%31s %d", word, &slot) < 1 || slot < 0 || slot > SLOTS) { reply(&one, "?"); return; }
	if (!strcmp(word, "reload")) reload();
	else if (!strcmp(word, "send")) {
		for (i = 1; i <= SLOTS; i++)
			if (!slot || slot == i) st[i].force = 1;
	}
	else if (!strcmp(word, "asus")) {	/* the firmware is working on its own DDNS */
		struct now t = now();

		look();
		asus.verify = t.ms + ms_of(&t, 60);
		dirty = 1;
		reply(&one, "");
		return;
	}
	else if (!strcmp(word, "clearlog")) { path(name, sizeof(name), "history"); unlink(name); dirty = 1; reply(&one, ""); return; }
	else if (!strcmp(word, "status")) { dirty = 1; reply(&one, ""); return; }
	else { reply(&one, "?"); return; }
	for (c = clients; c < clients + CLIENTS; c++)
		if (c->fd < 0) {
			c->fd = fd;
			c->slot = slot;
			/* Without a service it is only good to know: a provider
			 * that hangs must not hold up the page */
			c->until = now().ms + (slot ? CLIENT_MAX : 15) * 1000;
			return;
		}
	reply(&one, "");
}

static int socket_path(struct sockaddr_un *a)
{
	memset(a, 0, sizeof(*a));
	a->sun_family = AF_UNIX;
	return snprintf(a->sun_path, sizeof(a->sun_path), "%s/ctl", run_dir) < (int)sizeof(a->sun_path) ? 0 : -1;
}

static int listen_ctl(void)
{
	struct sockaddr_un a;
	mode_t old = umask(077);
	int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);

	if (fd >= 0 && !socket_path(&a)) {
		unlink(a.sun_path);
		if (bind(fd, (struct sockaddr *)&a, sizeof(a)) || listen(fd, 8)) { close(fd); fd = -1; }
	}
	umask(old);
	return fd;
}

/* multiddnsd -c RUN_DIR COMMAND [SLOT]: prints the error of that service */
static int tell(const char *word, const char *slot)
{
	struct timeval tv = { strcmp(word, "status") ? CLIENT_MAX + 15 : 8, 0 };
	struct sockaddr_un a;
	char t[300];
	int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	size_t n = 0;
	ssize_t k;

	if (fd < 0 || socket_path(&a) || connect(fd, (struct sockaddr *)&a, sizeof(a))) return 1;
	setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
	snprintf(t, sizeof(t), "%s %s\n", word, slot);
	if (send(fd, t, strlen(t), MSG_NOSIGNAL) < 0) return 1;
	while (n < sizeof(t) - 1 && (k = recv(fd, t + n, sizeof(t) - 1 - n, 0)) > 0) n += k;
	if (!n) return 1;
	t[n] = 0;
	t[strcspn(t, "\n")] = 0;
	if (!strcmp(t, "?")) return 1;
	if (t[0]) puts(t);
	return 0;
}

static int listen_kernel(void)
{
	struct sockaddr_nl a = { .nl_family = AF_NETLINK,
		.nl_groups = RTMGRP_IPV4_IFADDR | RTMGRP_IPV6_IFADDR | RTMGRP_IPV4_ROUTE | RTMGRP_IPV6_ROUTE };
	int fd = socket(AF_NETLINK, SOCK_RAW | SOCK_CLOEXEC | SOCK_NONBLOCK, NETLINK_ROUTE);

	if (fd >= 0 && bind(fd, (struct sockaddr *)&a, sizeof(a)) < 0) { close(fd); fd = -1; }
	return fd;
}

static void serve(int lfd, int nfd)
{
	enum { MAXJ = sizeof(jobs) / sizeof(jobs[0]) };
	struct pollfd p[2 + MAXJ];
	struct job *of[MAXJ];
	int64_t look_at = 0, next, t;
	char buf[8192];
	int i, n, k;

	while (!stopping) {
		t = now().ms;
		if (t >= look_at) {
			look();
			look_at = now().ms + 60000 / speed;
			dirty = 1;		/* at least once a minute, as a sign of life */
		}
		next = pump();
		clients_serve();
		if (dirty) {
			status_write(web_dir, run_dir, &conf, st, &asus, ip, 1);
			dirty = 0;
		}
		if (look_at < next) next = look_at;
		for (i = 0; i < CLIENTS; i++)
			if (clients[i].fd >= 0 && clients[i].until < next) next = clients[i].until;
		p[0].fd = lfd;
		p[1].fd = nfd;
		p[0].events = p[1].events = POLLIN;
		for (n = 2, i = 0; i < MAXJ; i++)
			if (jobs[i].kind != NONE) {
				p[n].fd = jobs[i].fd;
				p[n].events = POLLIN;
				of[n++ - 2] = &jobs[i];
				if (jobs[i].until < next) next = jobs[i].until;
			}
		t = next - now().ms;
		k = poll(p, n, t < 0 ? 0 : t > 60000 ? 60000 : (int)t + 1);
		if (k < 0) continue;
		t = now().ms;
		for (i = 2; i < n; i++) {
			if (!p[i].revents && t > of[i - 2]->until) kill(-of[i - 2]->pid, SIGKILL);	/* ends below */
			if (p[i].revents || t > of[i - 2]->until) {
				enum kind was = of[i - 2]->kind;

				job_end(of[i - 2]);
				if (was == WEBIP) look_at = 0;
			}
		}
		if (p[1].revents) {
			while (recv(nfd, buf, sizeof(buf), 0) > 0) ;
			/* Not put off again and again by a stream of them */
			if (look_at > t + SETTLE_MS) look_at = t + SETTLE_MS;
		}
		if (p[0].revents) command(lfd);
	}
	for (i = 0; i < MAXJ; i++)
		if (jobs[i].kind != NONE) kill(-jobs[i].pid, SIGKILL);
	sent_save();
}

static int usage(void)
{
	fprintf(stderr, "multiddnsd " VERSION ", run by multiddns.sh\n"
		"  multiddnsd RUN_DIR CONFIG WEB_DIR      the daemon, in the background\n"
		"  multiddnsd -s RUN_DIR CONFIG WEB_DIR   write the status while it is not running\n"
		"  multiddnsd -c RUN_DIR COMMAND [SLOT]   talk to it\n"
		"  multiddnsd -version\n");
	return 2;
}

int main(int argc, char **argv)
{
	struct sigaction sa = { .sa_handler = on_signal };
	char name[300];
	int lock, lfd, nfd, i, null, oneshot;
	const char *v;

	if (argc == 2 && !strcmp(argv[1], "-version")) { puts(VERSION); return 0; }
	if (argc >= 4 && !strcmp(argv[1], "-c")) {
		run_dir = argv[2];
		return tell(argv[3], argc > 4 ? argv[4] : "0");
	}
	oneshot = argc == 5 && !strcmp(argv[1], "-s");
	if (argc != 4 && !oneshot) return usage();
	run_dir = argv[1 + oneshot];
	conf_path = argv[2 + oneshot];
	web_dir = argv[3 + oneshot];
	proc_dir = (v = getenv("MULTIDDNS_PROC")) ? v : "/proc/net";
	if ((v = getenv("MULTIDDNS_SPEED")) && atoi(v) > 0) speed = atoi(v);
	for (i = 0; i < CLIENTS; i++) clients[i].fd = -1;
	if (conf_read(&conf, conf_path)) { perror(conf_path); return 1; }
	if (oneshot) {
		sent_load();
		asus_read(&asus);
		status_write(web_dir, run_dir, &conf, st, &asus, ip, 0);
		return 0;
	}

	path(name, sizeof(name), "pid");
	lock = open(name, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
	if (lock < 0) { perror(name); return 1; }
	if (flock(lock, LOCK_EX | LOCK_NB)) return 0;	/* there is one */
	if (daemon(0, 1)) { perror("daemon"); return 1; }
	if ((null = open("/dev/null", O_RDWR)) >= 0) {
		for (i = 0; i < 3; i++) dup2(null, i);
		if (null > 2) close(null);
	}
	openlog("multiddns", 0, LOG_USER);
	if (ftruncate(lock, 0) || dprintf(lock, "%d\n", (int)getpid()) < 0) syslog(LOG_WARNING, "could not write %s", name);
	signal(SIGPIPE, SIG_IGN);
	sigaction(SIGTERM, &sa, NULL);
	sigaction(SIGINT, &sa, NULL);
	tzset();
	sent_load();
	lfd = listen_ctl();
	nfd = listen_kernel();
	if (lfd < 0) { syslog(LOG_ERR, "could not open the control socket: %s", strerror(errno)); return 1; }
	if (nfd < 0) syslog(LOG_WARNING, "no news from the kernel, looking once a minute");
	serve(lfd, nfd);
	path(name, sizeof(name), "ctl");
	unlink(name);
	return 0;
}

/* The router's own addresses, and running other programs */
#include <arpa/inet.h>
#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
#include <fcntl.h>

#include "multiddnsd.h"

/* IFA_F_TEMPORARY, _DADFAILED, _DEPRECATED, _TENTATIVE */
#define NOT_LASTING	(0x01 | 0x08 | 0x20 | 0x40)

int ip_public(const char *ip)
{
	struct in_addr a4;
	struct in6_addr a6;
	uint32_t a;

	if (inet_pton(AF_INET, ip, &a4) == 1) {
		a = ntohl(a4.s_addr);
		return !(a >> 24 == 0 || a >> 24 == 10 || a >> 24 == 127 || a >> 16 == 0xa9fe || a >> 16 == 0xc0a8 ||
			 a >> 20 == 0xac1 || a >> 22 == 0x191 || a >> 29 == 7);
	}
	return inet_pton(AF_INET6, ip, &a6) == 1 && a6.s6_addr[0] >> 5 == 1;	/* 2000::/3 */
}

int ip_same(const char *a, const char *b)
{
	struct in6_addr x, y;

	if (!strcmp(a, b))
		return 1;
	return inet_pton(AF_INET6, a, &x) == 1 && inet_pton(AF_INET6, b, &y) == 1 && !memcmp(&x, &y, sizeof(x));
}

/* The interface of the IPv6 default route */
static void route6_if(const char *proc, char out[32])
{
	char path[256], line[256], dst[33], dev[32];
	unsigned int len, flags;
	FILE *f;

	out[0] = 0;
	snprintf(path, sizeof(path), "%s/ipv6_route", proc);
	if (!(f = fopen(path, "re")))
		return;
	while (fgets(line, sizeof(line), f)) {
		if (sscanf(line, "%32s %x %*s %*x %*s %*x %*x %*x %x %31s", dst, &len, &flags, dev) != 4)
			continue;
		/* up, not "reject" */
		if (len || strspn(dst, "0") != 32 || !(flags & 1) || flags & 0x200 || !strcmp(dev, "lo"))
			continue;
		snprintf(out, 32, "%s", dev);
		break;
	}
	fclose(f);
}

/* A public address of this interface that will stay */
static void if_addr6(const char *proc, const char *dev, char out[IPLEN])
{
	char path[256], line[128], hex[33], name[32];
	unsigned int scope, flags, i, byte;
	struct in6_addr a;
	FILE *f;

	out[0] = 0;
	snprintf(path, sizeof(path), "%s/if_inet6", proc);
	if (!*dev || !(f = fopen(path, "re")))
		return;
	while (!out[0] && fgets(line, sizeof(line), f)) {
		if (sscanf(line, "%32s %*x %*x %x %x %31s", hex, &scope, &flags, name) != 4 || strlen(hex) != 32)
			continue;
		if (scope || flags & NOT_LASTING || strcmp(name, dev) || (hex[0] != '2' && hex[0] != '3'))
			continue;
		for (i = 0; i < 16; i++) {
			if (sscanf(hex + 2 * i, "%2x", &byte) != 1)
				break;
			a.s6_addr[i] = byte;
		}
		if (i == 16)
			inet_ntop(AF_INET6, &a, out, IPLEN);
	}
	fclose(f);
}

void addr6_pick(const char *proc, const char *lan_if, enum source src, char out[IPLEN])
{
	char wan[32];

	out[0] = 0;
	route6_if(proc, wan);
	if (!wan[0])
		return;
	if (src != SRC_WAN)
		if_addr6(proc, lan_if, out);
	if (!out[0] && src != SRC_LAN)
		if_addr6(proc, wan, out);
}

/* The address of the primary WAN connection, as the firmware knows it */
void addr4_wan(char out[IPLEN])
{
	char key[32], v[8];
	struct in_addr a;
	int u;

	for (u = 0; u < 4; u++) {
		snprintf(key, sizeof(key), "wan%d_primary", u);
		nv_get(key, v, sizeof(v));
		if (!strcmp(v, "1"))
			break;
	}
	snprintf(key, sizeof(key), "wan%d_ipaddr", u & 3);
	nv_get(key, out, IPLEN);
	if (inet_pton(AF_INET, out, &a) != 1 || !a.s_addr)
		out[0] = 0;
}

void nv_get(const char *key, char *out, size_t size)
{
	char *argv[] = { "nvram", "get", (char *)key, NULL };

	run(argv, NULL, out, size, NULL, 0);
	out[strcspn(out, "\r\n")] = 0;
}

static void drain(struct pollfd *p, char *buf, size_t size, size_t *len)
{
	char rest[512];
	ssize_t n;

	if (!p->revents)
		return;
	if (*len + 1 < size)
		n = read(p->fd, buf + *len, size - 1 - *len);
	else
		n = read(p->fd, rest, sizeof(rest));
	if (n > 0 && *len + 1 < size)
		*len += n;
	if (n == 0 || (n < 0 && errno != EINTR)) {
		close(p->fd);
		p->fd = -1;
	}
}

/* Runs a program without a shell. Returns its exit code, -1 if it did not run. */
int run(char *const argv[], const char *in, char *out, size_t size, char *err, size_t esize)
{
	int i[2] = { -1, -1 }, o[2], e[2], status, null;
	size_t olen = 0, elen = 0, left;
	struct pollfd p[2];
	char none[1];
	pid_t pid;
	ssize_t n;

	if (!err)
		err = none, esize = sizeof(none);
	out[0] = err[0] = 0;
	if (pipe2(o, O_CLOEXEC) < 0)
		return -1;
	if (pipe2(e, O_CLOEXEC) < 0) {
		close(o[0]); close(o[1]);
		return -1;
	}
	if (in && pipe2(i, O_CLOEXEC) < 0) {
		close(o[0]); close(o[1]); close(e[0]); close(e[1]);
		return -1;
	}
	pid = fork();
	if (pid == 0) {
		null = open("/dev/null", O_RDWR);
		dup2(in ? i[0] : null, 0);
		dup2(o[1], 1);
		dup2(e[1], 2);
		signal(SIGPIPE, SIG_DFL);
		execvp(argv[0], argv);
		_exit(127);
	}
	close(o[1]);
	close(e[1]);
	if (in) {
		close(i[0]);
		/* Less than a pipe holds, so this never waits for the program */
		for (left = strlen(in); pid > 0 && left; in += n, left -= n)
			if ((n = write(i[1], in, left)) <= 0)
				break;
		close(i[1]);
	}
	p[0].fd = o[0];
	p[1].fd = e[0];
	p[0].events = p[1].events = POLLIN;
	while (p[0].fd >= 0 || p[1].fd >= 0) {
		if (poll(p, 2, -1) < 0) {
			if (errno == EINTR)
				continue;
			break;
		}
		if (p[0].fd >= 0)
			drain(&p[0], out, size, &olen);
		if (p[1].fd >= 0)
			drain(&p[1], err, esize, &elen);
	}
	if (p[0].fd >= 0) close(p[0].fd);
	if (p[1].fd >= 0) close(p[1].fd);
	out[olen] = err[elen] = 0;
	if (pid < 0)
		return -1;
	while (waitpid(pid, &status, 0) < 0)
		if (errno != EINTR)
			return -1;
	return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

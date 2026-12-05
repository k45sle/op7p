/* statusd.c: OnePlus 7 Pro (1440x3120 OLED) status screen daemon (M5b).
 * --dump-status: print card lines, exit 0 (no DRM/input).
 * --show <sec>: show card <sec>s, screen off, exit 0.
 * --screenshot <file.ppm>: render current card to a PPM P6 image, exit 0.
 * default: screen off, wake 30s on power key, refresh every 2s.
 * Build: gcc -O2 -Wall -Wextra -Werror statusd.c -o statusd */
#include <arpa/inet.h>
#include <dirent.h>
#include <drm/drm.h>
#include <drm/drm_mode.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <linux/input.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>
#ifndef DRM_MODE_CONNECTOR_DSI
#define DRM_MODE_CONNECTOR_DSI 16
#endif
#ifndef DRM_MODE_CONNECTED
#define DRM_MODE_CONNECTED 1
#endif
#define C_GREEN 0x004ADE80u
#define C_AMBER 0x00FFB300u
#define C_WHITE 0x00FFFFFFu
#define C_RED 0x00FF5555u
#define SCALE 8
#define MAXL 12
static const int PORTS[6] = { 2370, 3232, 8787, 8090, 8091, 8089 };
static const char *SN[6] = { "STR", "META", "XW", "WEB", "KOI", "HER" };
static const int OX[8] = { 0, 18, 36, 12, 30, 6, 24, 33 };
static const int OY[8] = { 0, 300, 600, 900, 1200, 1500, 1800, 2100 };
/* 5x7 row-major font, ASCII 32..126, 5 glyphs per row. Byte r = row r,
 * bits 4..0 are pixels left to right. */
static const unsigned char F[95][7] = {
	{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 }, { 0x04, 0x04, 0x04, 0x04, 0x04, 0x00, 0x04 }, { 0x0A, 0x0A, 0x0A, 0x00, 0x00, 0x00, 0x00 }, { 0x0A, 0x0A, 0x1F, 0x0A, 0x1F, 0x0A, 0x0A }, { 0x04, 0x0F, 0x14, 0x0E, 0x05, 0x1E, 0x04 },
	{ 0x19, 0x1A, 0x02, 0x04, 0x08, 0x0D, 0x13 }, { 0x0C, 0x12, 0x14, 0x08, 0x15, 0x12, 0x0D }, { 0x04, 0x04, 0x08, 0x00, 0x00, 0x00, 0x00 }, { 0x02, 0x04, 0x08, 0x08, 0x08, 0x04, 0x02 }, { 0x08, 0x04, 0x02, 0x02, 0x02, 0x04, 0x08 },
	{ 0x00, 0x04, 0x15, 0x0E, 0x15, 0x04, 0x00 }, { 0x00, 0x04, 0x04, 0x1F, 0x04, 0x04, 0x00 }, { 0x00, 0x00, 0x00, 0x00, 0x04, 0x04, 0x08 }, { 0x00, 0x00, 0x00, 0x1F, 0x00, 0x00, 0x00 }, { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04 },
	{ 0x01, 0x02, 0x02, 0x04, 0x08, 0x08, 0x10 }, { 0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E }, { 0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E }, { 0x0E, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1F }, { 0x1F, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0E },
	{ 0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02 }, { 0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E }, { 0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E }, { 0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08 }, { 0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E },
	{ 0x0E, 0x11, 0x11, 0x0F, 0x01, 0x02, 0x0C }, { 0x00, 0x04, 0x04, 0x00, 0x00, 0x04, 0x04 }, { 0x00, 0x04, 0x04, 0x00, 0x00, 0x04, 0x08 }, { 0x02, 0x04, 0x08, 0x10, 0x08, 0x04, 0x02 }, { 0x00, 0x00, 0x1F, 0x00, 0x1F, 0x00, 0x00 },
	{ 0x08, 0x04, 0x02, 0x01, 0x02, 0x04, 0x08 }, { 0x0E, 0x11, 0x01, 0x02, 0x04, 0x00, 0x04 }, { 0x0E, 0x11, 0x01, 0x0D, 0x15, 0x15, 0x0E }, { 0x0E, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11 }, { 0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E },
	{ 0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E }, { 0x1E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x1E }, { 0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F }, { 0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10 }, { 0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0F },
	{ 0x11, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11 }, { 0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E }, { 0x07, 0x02, 0x02, 0x02, 0x02, 0x12, 0x0C }, { 0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11 }, { 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F },
	{ 0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11 }, { 0x11, 0x19, 0x19, 0x15, 0x13, 0x13, 0x11 }, { 0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E }, { 0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10 }, { 0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D },
	{ 0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11 }, { 0x0E, 0x11, 0x10, 0x0E, 0x01, 0x11, 0x0E }, { 0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04 }, { 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E }, { 0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04 },
	{ 0x11, 0x11, 0x11, 0x15, 0x15, 0x1B, 0x11 }, { 0x11, 0x11, 0x0A, 0x04, 0x0A, 0x11, 0x11 }, { 0x11, 0x11, 0x0A, 0x04, 0x04, 0x04, 0x04 }, { 0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F }, { 0x0E, 0x08, 0x08, 0x08, 0x08, 0x08, 0x0E },
	{ 0x10, 0x08, 0x08, 0x04, 0x02, 0x02, 0x01 }, { 0x0E, 0x02, 0x02, 0x02, 0x02, 0x02, 0x0E }, { 0x04, 0x0A, 0x11, 0x00, 0x00, 0x00, 0x00 }, { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1F }, { 0x08, 0x04, 0x02, 0x00, 0x00, 0x00, 0x00 },
	{ 0x00, 0x00, 0x0E, 0x01, 0x0F, 0x11, 0x0F }, { 0x10, 0x10, 0x1E, 0x11, 0x11, 0x11, 0x1E }, { 0x00, 0x00, 0x0E, 0x10, 0x10, 0x11, 0x0E }, { 0x01, 0x01, 0x0F, 0x11, 0x11, 0x11, 0x0F }, { 0x00, 0x00, 0x0E, 0x11, 0x1F, 0x10, 0x0E },
	{ 0x06, 0x08, 0x08, 0x1E, 0x08, 0x08, 0x08 }, { 0x00, 0x00, 0x0F, 0x11, 0x11, 0x0F, 0x01 }, { 0x10, 0x10, 0x1E, 0x11, 0x11, 0x11, 0x11 }, { 0x04, 0x00, 0x0C, 0x04, 0x04, 0x04, 0x0E }, { 0x02, 0x00, 0x06, 0x02, 0x02, 0x12, 0x0C }, { 0x10, 0x10, 0x12, 0x14, 0x18, 0x14, 0x12 }, { 0x0C, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E }, { 0x00, 0x00, 0x1A, 0x15, 0x15, 0x11, 0x11 }, { 0x00, 0x00, 0x1E, 0x11, 0x11, 0x11, 0x11 },
	{ 0x00, 0x00, 0x0E, 0x11, 0x11, 0x11, 0x0E }, { 0x00, 0x00, 0x1E, 0x11, 0x11, 0x1E, 0x10 }, { 0x00, 0x00, 0x0F, 0x11, 0x11, 0x0F, 0x01 }, { 0x00, 0x00, 0x16, 0x19, 0x10, 0x10, 0x10 }, { 0x00, 0x00, 0x0F, 0x10, 0x0E, 0x01, 0x1E },
	{ 0x08, 0x08, 0x1E, 0x08, 0x08, 0x09, 0x06 }, { 0x00, 0x00, 0x11, 0x11, 0x11, 0x13, 0x0D }, { 0x00, 0x00, 0x11, 0x11, 0x11, 0x0A, 0x04 }, { 0x00, 0x00, 0x11, 0x11, 0x15, 0x1B, 0x11 }, { 0x00, 0x00, 0x11, 0x0A, 0x04, 0x0A, 0x11 },
	{ 0x00, 0x00, 0x11, 0x11, 0x0F, 0x01, 0x0E }, { 0x00, 0x00, 0x1F, 0x02, 0x04, 0x08, 0x1F }, { 0x02, 0x04, 0x04, 0x08, 0x04, 0x04, 0x02 }, { 0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04 }, { 0x08, 0x04, 0x04, 0x02, 0x04, 0x04, 0x08 },
	{ 0x00, 0x00, 0x00, 0x08, 0x15, 0x02, 0x00 },
};
static volatile sig_atomic_t quit;
static int g_fd = -1;
static uint32_t g_conn, g_crtc, g_fb, g_hdl, g_dpms, g_w, g_h, g_pitch;
static struct drm_mode_modeinfo g_mode;
static uint64_t g_size;
static void *g_map;
static char g_bl[512];
static int g_blmax;
static uint64_t now_ms(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)ts.tv_nsec / 1000000ULL;
}
struct St {
	int n, ok[6], bat, tmC;
	char bstat[32], ip[3][32], up[32];
};
static void on_sig(int s) { (void)s; quit = 1; }
static int rdline(const char *p, char *b, size_t n)
{
	FILE *f = fopen(p, "r");
	if (!f)
		return -1;
	int r = -1;
	if (fgets(b, (int)n, f)) {
		b[strcspn(b, "\r\n")] = 0;
		r = 0;
	}
	fclose(f);
	return r;
}
static int rdint(const char *p, long *v)
{
	char b[64];
	if (rdline(p, b, sizeof b))
		return -1;
	char *e = 0;
	long x = strtol(b, &e, 10);
	if (e == b)
		return -1;
	*v = x;
	return 0;
}
static void bl_find(void)
{
	DIR *d = opendir("/sys/class/backlight");
	if (!d)
		return;
	struct dirent *e;
	while ((e = readdir(d))) {
		char pb[512], mb[512];
		long mx = 0;
		if (e->d_name[0] == '.')
			continue;
		snprintf(pb, sizeof pb, "/sys/class/backlight/%s/brightness", e->d_name);
		snprintf(mb, sizeof mb, "/sys/class/backlight/%s/max_brightness", e->d_name);
		if (!rdint(mb, &mx) && mx > 0) {
			snprintf(g_bl, sizeof g_bl, "%s", pb);
			g_blmax = (int)mx;
			break;
		}
	}
	closedir(d);
}
static void bl_set(int v)
{
	FILE *f;
	if (!g_bl[0])
		return;
	f = fopen(g_bl, "w");
	if (f) {
		fprintf(f, "%d\n", v);
		fclose(f);
	}
}
static int pos_get(void)
{
	FILE *f = fopen("/var/lib/op7p/statusd.pos", "r");
	int v = 0;
	if (f) {
		if (fscanf(f, "%d", &v) != 1)
			v = 0;
		fclose(f);
	}
	return (v < 0 || v > 7) ? 0 : v;
}
static void pos_set(int v)
{
	FILE *f;
	mkdir("/var/lib/op7p", 0755);
	f = fopen("/var/lib/op7p/statusd.pos", "w");
	if (f) {
		fprintf(f, "%d\n", v);
		fclose(f);
	}
}
static int site_ok(int port)
{
	int s = socket(AF_INET, SOCK_STREAM, 0);
	struct sockaddr_in a;
	struct pollfd p;
	int fl, ok = 0;
	if (s < 0)
		return 0;
	fl = fcntl(s, F_GETFL, 0);
	if (fl >= 0)
		(void)fcntl(s, F_SETFL, fl | O_NONBLOCK);
	memset(&a, 0, sizeof a);
	a.sin_family = AF_INET;
	a.sin_port = htons((uint16_t)port);
	a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	if (connect(s, (struct sockaddr *)&a, sizeof a) == 0) {
		ok = 1;
	} else if (errno == EINPROGRESS) {
		p.fd = s;
		p.events = POLLOUT;
		p.revents = 0;
		if (poll(&p, 1, 200) > 0 && (p.revents & POLLOUT)) {
			int e = 0;
			socklen_t n = sizeof e;
			if (getsockopt(s, SOL_SOCKET, SO_ERROR, &e, &n) == 0 && e == 0)
				ok = 1;
		}
	}
	close(s);
	return ok;
}
static void collect(struct St *t)
{
	DIR *d;
	struct dirent *e;
	struct ifaddrs *l = 0;
	FILE *f;
	memset(t, 0, sizeof *t);
	t->bat = -1;
	t->tmC = -1;
	snprintf(t->bstat, sizeof t->bstat, "--");
	for (int i = 0; i < 3; i++)
		snprintf(t->ip[i], sizeof t->ip[i], "--");
	snprintf(t->up, sizeof t->up, "--");
	for (int i = 0; i < 6; i++) {
		t->ok[i] = site_ok(PORTS[i]);
		t->n += t->ok[i];
	}
	d = opendir("/sys/class/power_supply");
	if (d) {
		int best = -1;
		while ((e = readdir(d))) {
			char p[512], b[64];
			long c = -1;
			int good;
			if (e->d_name[0] == '.')
				continue;
			snprintf(p, sizeof p, "/sys/class/power_supply/%s/type", e->d_name);
			if (rdline(p, b, sizeof b) || strcmp(b, "Battery"))
				continue;
			good = strstr(e->d_name, "bq27") ? 1 : 0;
			if (best > good)
				continue;
			snprintf(p, sizeof p, "/sys/class/power_supply/%s/capacity", e->d_name);
			(void)rdint(p, &c);
			snprintf(p, sizeof p, "/sys/class/power_supply/%s/status", e->d_name);
			if (rdline(p, b, sizeof b))
				snprintf(b, sizeof b, "--");
			if (c >= 0 && c <= 100)
				t->bat = (int)c;
			snprintf(t->bstat, sizeof t->bstat, "%.31s", b);
			best = good;
			if (good)
				break;
		}
		closedir(d);
	}
	d = opendir("/sys/class/thermal");
	if (d) {
		while ((e = readdir(d))) {
			char p[512];
			long v = 0;
			if (strncmp(e->d_name, "thermal_zone", 12))
				continue;
			snprintf(p, sizeof p, "/sys/class/thermal/%s/temp", e->d_name);
			if (rdint(p, &v) || v < 0 || v > 150000)
				continue;
			if ((int)v > t->tmC)
				t->tmC = (int)v;
		}
		closedir(d);
	}
	if (!getifaddrs(&l)) {
		for (struct ifaddrs *a = l; a; a = a->ifa_next) {
			int k = -1;
			struct sockaddr_in *s4;
			if (!a->ifa_addr || !a->ifa_name || a->ifa_addr->sa_family != AF_INET)
				continue;
			if (!strcmp(a->ifa_name, "wlan0"))
				k = 0;
			else if (!strcmp(a->ifa_name, "tailscale0"))
				k = 1;
			else if (!strcmp(a->ifa_name, "usb0"))
				k = 2;
			if (k < 0 || strcmp(t->ip[k], "--"))
				continue;
			s4 = (struct sockaddr_in *)a->ifa_addr;
			inet_ntop(AF_INET, &s4->sin_addr, t->ip[k], sizeof t->ip[k]);
		}
		freeifaddrs(l);
	}
	f = fopen("/proc/uptime", "r");
	if (f) {
		double s = 0;
		if (fscanf(f, "%lf", &s) == 1 && s >= 0) {
			long x = (long)s, dd = x / 86400, hh = (x % 86400) / 3600, mm = (x % 3600) / 60;
			if (dd > 0)
				snprintf(t->up, sizeof t->up, "%ldd %ldh", dd, hh);
			else if (hh > 0)
				snprintf(t->up, sizeof t->up, "%ldh %ldm", hh, mm);
			else
				snprintf(t->up, sizeof t->up, "%ldm", mm);
		}
		fclose(f);
	}
}
static int card(char L[][64], uint32_t *fg, struct St *t)
{
	int k = 0;
	snprintf(L[k], 64, "ROP7P  UP");
	fg[k++] = t->n == 6 ? C_GREEN : C_AMBER;
	snprintf(L[k], 64, "SITES  %d/6", t->n);
	fg[k++] = t->n == 6 ? C_GREEN : (t->n > 0 ? C_AMBER : C_RED);
	if (t->n == 6) {
		snprintf(L[k], 64, "ALL SITES UP");
		fg[k++] = C_WHITE;
	} else if (t->n == 0) {
		snprintf(L[k], 64, "ALL SITES DOWN");
		fg[k++] = C_RED;
	} else {
		char dd[48] = "";
		size_t o = 0;
		for (int i = 0; i < 6; i++) {
			int w;
			if (t->ok[i])
				continue;
			w = snprintf(dd + o, sizeof dd - o, "%s%s", o ? " " : "", SN[i]);
			if (w < 0 || (size_t)w >= sizeof dd - o)
				break;
			o += (size_t)w;
		}
		snprintf(L[k], 64, "DOWN %s", dd);
		fg[k++] = C_RED;
	}
	if (t->bat >= 0)
		snprintf(L[k], 64, "BAT %d%% %s", t->bat, t->bstat);
	else
		snprintf(L[k], 64, "BAT --");
	fg[k++] = C_WHITE;
	if (t->tmC >= 0)
		snprintf(L[k], 64, "TEMP %d.%dC", t->tmC / 1000, (t->tmC % 1000) / 100);
	else
		snprintf(L[k], 64, "TEMP --");
	fg[k++] = C_WHITE;
	snprintf(L[k], 64, "WLAN %s", t->ip[0]);
	fg[k++] = C_WHITE;
	snprintf(L[k], 64, "TS %s", t->ip[1]);
	fg[k++] = C_WHITE;
	snprintf(L[k], 64, "USB %s", t->ip[2]);
	fg[k++] = C_WHITE;
	snprintf(L[k], 64, "UP %s", t->up);
	fg[k++] = C_WHITE;
	return k;
}
static int drm_open(void)
{
	for (int i = 0; i < 15; i++) {
		int f = open("/dev/dri/card0", O_RDWR | O_CLOEXEC);
		if (f >= 0)
			return f;
		sleep(1);
	}
	return -1;
}
/* Full connector fetch (modes + props). Caller frees *md, *pp, *vv. */
static int get_conn(uint32_t id, struct drm_mode_modeinfo **md, uint32_t *nm,
	    uint32_t *enc, uint32_t *cid, uint32_t *ct, uint32_t **pp, uint64_t **vv, uint32_t *np)
{
	struct drm_mode_get_connector c;
	struct drm_mode_modeinfo *m = 0;
	uint32_t *e = 0, *p = 0;
	uint64_t *v = 0;
	memset(&c, 0, sizeof c);
	c.connector_id = id;
	if (ioctl(g_fd, DRM_IOCTL_MODE_GETCONNECTOR, &c) < 0)
		return -1;
	if (c.count_modes) {
		m = calloc(c.count_modes, sizeof *m);
		if (!m)
			return -1;
		c.modes_ptr = (uint64_t)(uintptr_t)m;
	}
	if (c.count_encoders) {
		e = calloc(c.count_encoders, sizeof *e);
		if (!e) {
			free(m);
			return -1;
		}
		c.encoders_ptr = (uint64_t)(uintptr_t)e;
	}
	if (c.count_props) {
		p = calloc(c.count_props, sizeof *p);
		v = calloc(c.count_props, sizeof *v);
		if (!p || !v) {
			free(m);
			free(e);
			free(p);
			free(v);
			return -1;
		}
		c.props_ptr = (uint64_t)(uintptr_t)p;
		c.prop_values_ptr = (uint64_t)(uintptr_t)v;
	}
	if (ioctl(g_fd, DRM_IOCTL_MODE_GETCONNECTOR, &c) < 0) {
		free(m);
		free(e);
		free(p);
		free(v);
		return -1;
	}
	free(e);
	*md = m;
	*nm = c.count_modes;
	*enc = c.encoder_id;
	*cid = c.connector_id;
	*ct = c.connector_type;
	*pp = p;
	*vv = v;
	*np = c.count_props;
	return (int)c.connection;
}
static int drm_setup(void)
{
	struct drm_mode_card_res r;
	struct drm_mode_modeinfo *pm = 0;
	uint32_t *conns, *crtcs, *encs, *pprops = 0;
	uint64_t *pvals = 0;
	uint32_t pnm = 0, penc = 0, pcid = 0, pnp = 0;
	int any = 0;
	memset(&r, 0, sizeof r);
	if (ioctl(g_fd, DRM_IOCTL_MODE_GETRESOURCES, &r) < 0 || !r.count_connectors || !r.count_crtcs)
		return -1;
	conns = calloc(r.count_connectors, sizeof *conns);
	crtcs = calloc(r.count_crtcs, sizeof *crtcs);
	encs = calloc(r.count_encoders ? r.count_encoders : 1, sizeof *encs);
	if (!conns || !crtcs || !encs) {
		free(conns);
		free(crtcs);
		free(encs);
		return -1;
	}
	r.connector_id_ptr = (uint64_t)(uintptr_t)conns;
	r.crtc_id_ptr = (uint64_t)(uintptr_t)crtcs;
	r.encoder_id_ptr = (uint64_t)(uintptr_t)encs;
	r.count_fbs = 0;
	if (ioctl(g_fd, DRM_IOCTL_MODE_GETRESOURCES, &r) < 0) {
		free(conns);
		free(crtcs);
		free(encs);
		return -1;
	}
	free(encs);
	for (uint32_t i = 0; i < r.count_connectors; i++) {
		struct drm_mode_modeinfo *m = 0;
		uint32_t nm = 0, enc = 0, cid = 0, ct = 0, np = 0, *pp = 0;
		uint64_t *vv = 0;
		int conn = get_conn(conns[i], &m, &nm, &enc, &cid, &ct, &pp, &vv, &np);
		if (conn != DRM_MODE_CONNECTED || !nm) {
			free(m);
			free(pp);
			free(vv);
			continue;
		}
		if (ct == (uint32_t)DRM_MODE_CONNECTOR_DSI) {
			free(pm);
			free(pprops);
			free(pvals);
			pm = m;
			pnm = nm;
			penc = enc;
			pcid = cid;
			pprops = pp;
			pvals = vv;
			pnp = np;
			any = 1;
			break;
		}
		if (!any) {
			pm = m;
			pnm = nm;
			penc = enc;
			pcid = cid;
			pprops = pp;
			pvals = vv;
			pnp = np;
			any = 1;
		} else {
			free(m);
			free(pp);
			free(vv);
		}
	}
	free(conns);
	if (!any) {
		free(crtcs);
		return -1;
	}
	g_conn = pcid;
	g_mode = pm[0];
	for (uint32_t i = 0; i < pnm; i++) {
		if (pm[i].vrefresh == 60) {
			g_mode = pm[i];
			break;
		}
	}
	if (g_mode.vrefresh != 60) {
		for (uint32_t i = 0; i < pnm; i++) {
			if (pm[i].type & DRM_MODE_TYPE_PREFERRED) {
				g_mode = pm[i];
				break;
			}
		}
	}
	g_crtc = crtcs[0];
	if (penc) {
		struct drm_mode_get_encoder ge;
		memset(&ge, 0, sizeof ge);
		ge.encoder_id = penc;
		if (ioctl(g_fd, DRM_IOCTL_MODE_GETENCODER, &ge) == 0) {
			for (int j = 0; j < 32 && (uint32_t)j < r.count_crtcs; j++) {
				if (ge.possible_crtcs & ((uint32_t)1 << (uint32_t)j)) {
					g_crtc = crtcs[j];
					break;
				}
			}
		}
	}
	free(crtcs);
	g_dpms = 0;
	for (uint32_t i = 0; i < pnp; i++) {
		struct drm_mode_get_property pr;
		memset(&pr, 0, sizeof pr);
		pr.prop_id = pprops[i];
		if (ioctl(g_fd, DRM_IOCTL_MODE_GETPROPERTY, &pr) < 0)
			continue;
		if (!strcmp(pr.name, "DPMS")) {
			g_dpms = pprops[i];
			break;
		}
	}
	free(pm);
	free(pprops);
	free(pvals);
	return 0;
}
static void set_dpms(int on)
{
#ifdef DRM_IOCTL_MODE_OBJ_SETPROPERTY
	struct drm_mode_obj_set_property s;
	if (!g_dpms)
		return;
	memset(&s, 0, sizeof s);
	s.obj_id = g_conn;
	s.obj_type = DRM_MODE_OBJECT_CONNECTOR;
	s.prop_id = g_dpms;
	s.value = on ? (uint64_t)DRM_MODE_DPMS_ON : (uint64_t)DRM_MODE_DPMS_OFF;
	(void)ioctl(g_fd, DRM_IOCTL_MODE_OBJ_SETPROPERTY, &s);
#else
	(void)on;
#endif
}
static void drm_killfb(void)
{
	if (g_map) {
		munmap(g_map, (size_t)g_size);
		g_map = 0;
	}
	if (g_fb) {
		uint32_t id = g_fb;
		(void)ioctl(g_fd, DRM_IOCTL_MODE_RMFB, &id);
		g_fb = 0;
	}
	if (g_hdl) {
		struct drm_mode_destroy_dumb d;
		memset(&d, 0, sizeof d);
		d.handle = g_hdl;
		(void)ioctl(g_fd, DRM_IOCTL_MODE_DESTROY_DUMB, &d);
		g_hdl = 0;
	}
}
static void screen_off(void)
{
	if (g_fb || g_map)
		bl_set(0);
	if (g_fd >= 0 && g_crtc) {
		struct drm_mode_crtc c;
		memset(&c, 0, sizeof c);
		c.crtc_id = g_crtc;
		(void)ioctl(g_fd, DRM_IOCTL_MODE_SETCRTC, &c);
	}
	set_dpms(0);
	drm_killfb();
}
static int screen_alloc(void)
{
	struct drm_mode_create_dumb c;
	struct drm_mode_fb_cmd f;
	struct drm_mode_map_dumb m;
	if (g_fd < 0)
		return -1;
	drm_killfb();
	memset(&c, 0, sizeof c);
	c.width = g_mode.hdisplay;
	c.height = g_mode.vdisplay;
	c.bpp = 32;
	if (ioctl(g_fd, DRM_IOCTL_MODE_CREATE_DUMB, &c) < 0)
		return -1;
	g_hdl = c.handle;
	g_pitch = c.pitch;
	g_size = c.size;
	g_w = c.width;
	g_h = c.height;
	memset(&f, 0, sizeof f);
	f.width = c.width;
	f.height = c.height;
	f.pitch = c.pitch;
	f.bpp = 32;
	f.depth = 24;
	f.handle = c.handle;
	if (ioctl(g_fd, DRM_IOCTL_MODE_ADDFB, &f) < 0) {
		drm_killfb();
		return -1;
	}
	g_fb = f.fb_id;
	memset(&m, 0, sizeof m);
	m.handle = c.handle;
	if (ioctl(g_fd, DRM_IOCTL_MODE_MAP_DUMB, &m) < 0) {
		drm_killfb();
		return -1;
	}
	g_map = mmap(0, (size_t)c.size, PROT_READ | PROT_WRITE, MAP_SHARED, g_fd, (off_t)m.offset);
	if (g_map == MAP_FAILED) {
		g_map = 0;
		drm_killfb();
		return -1;
	}
	return 0;
}
static int screen_commit(void)
{
	struct drm_mode_crtc s;
	if (g_fd < 0 || !g_fb)
		return -1;
	memset(&s, 0, sizeof s);
	s.crtc_id = g_crtc;
	s.fb_id = g_fb;
	s.set_connectors_ptr = (uint64_t)(uintptr_t)&g_conn;
	s.count_connectors = 1;
	s.mode_valid = 1;
	s.mode = g_mode;
	if (ioctl(g_fd, DRM_IOCTL_MODE_SETCRTC, &s) < 0) {
		drm_killfb();
		return -1;
	}
	set_dpms(1);
	if (g_blmax > 0)
		bl_set(g_blmax * 35 / 100);
	return 0;
}
static void px(int x, int y, uint32_t c)
{
	if (!g_map || x < 0 || y < 0 || (uint32_t)x >= g_w || (uint32_t)y >= g_h)
		return;
	((uint32_t *)g_map)[(size_t)y * ((size_t)g_pitch / 4) + (size_t)x] = c;
}
static void glyph(int x, int y, char ch, uint32_t c)
{
	const unsigned char *g;
	if (ch < 32 || ch > 126)
		ch = '?';
	g = F[(int)ch - 32];
	for (int r = 0; r < 7; r++) {
		for (int cc = 0; cc < 5; cc++) {
			if (!(g[r] & (unsigned char)(1 << (4 - cc))))
				continue;
			for (int dy = 0; dy < SCALE; dy++)
				for (int dx = 0; dx < SCALE; dx++)
					px(x + cc * SCALE + dx, y + r * SCALE + dy, c);
		}
	}
}
static void text(int x, int y, const char *s, uint32_t c)
{
	while (*s) {
		glyph(x, y, *s, c);
		x += 6 * SCALE;
		s++;
	}
}
static void draw(char L[][64], uint32_t *fg, int n, int ox, int oy)
{
	if (!g_map)
		return;
	memset(g_map, 0, (size_t)g_pitch * (size_t)g_h);
	for (int i = 0; i < n; i++)
		text(60 + ox, 200 + oy + i * 10 * SCALE, L[i], fg[i]);
#ifdef DRM_IOCTL_MODE_DIRTYFB
	if (g_fd >= 0 && g_fb) {
		struct drm_mode_fb_dirty_cmd d;
		memset(&d, 0, sizeof d);
		d.fb_id = g_fb;
		(void)ioctl(g_fd, DRM_IOCTL_MODE_DIRTYFB, &d);
	}
#endif
}
static int write_ppm(const char *path)
{
	FILE *f;
	unsigned char *row;
	if (!g_map || !g_w || !g_h)
		return -1;
	f = fopen(path, "wb");
	if (!f)
		return -1;
	if (fprintf(f, "P6\n%u %u\n255\n", g_w, g_h) < 0) {
		fclose(f);
		return -1;
	}
	row = malloc((size_t)g_w * 3);
	if (!row) {
		fclose(f);
		return -1;
	}
	for (uint32_t y = 0; y < g_h; y++) {
		const uint32_t *src = (const uint32_t *)g_map + (size_t)y * ((size_t)g_pitch / 4);
		for (uint32_t x = 0; x < g_w; x++) {
			uint32_t c = src[x];
			row[x * 3 + 0] = (unsigned char)((c >> 16) & 0xff);
			row[x * 3 + 1] = (unsigned char)((c >> 8) & 0xff);
			row[x * 3 + 2] = (unsigned char)(c & 0xff);
		}
		if (fwrite(row, 1, (size_t)g_w * 3, f) != (size_t)g_w * 3) {
			free(row);
			fclose(f);
			return -1;
		}
	}
	free(row);
	return fclose(f) == 0 ? 0 : -1;
}
static int open_pkey(void)
{
	int best = -1;
	for (int i = 0; i < 32; i++) {
		char path[64], nm[128] = "";
		unsigned long ev[8] = { 0 }, ky[16] = { 0 };
		size_t eb, kb;
		int f, ebit, kbit;
		snprintf(path, sizeof path, "/dev/input/event%d", i);
		f = open(path, O_RDONLY);
		if (f < 0)
			continue;
		(void)ioctl(f, EVIOCGNAME(sizeof nm), nm);
		if (ioctl(f, EVIOCGBIT(0, sizeof ev), ev) < 0 ||
		    ioctl(f, EVIOCGBIT(EV_KEY, sizeof ky), ky) < 0) {
			close(f);
			continue;
		}
		eb = (size_t)EV_KEY / (8 * sizeof ev[0]);
		kb = (size_t)KEY_POWER / (8 * sizeof ky[0]);
		ebit = (int)((ev[eb] >> ((size_t)EV_KEY % (8 * sizeof ev[0]))) & 1);
		kbit = (int)((ky[kb] >> ((size_t)KEY_POWER % (8 * sizeof ky[0]))) & 1);
		if (!ebit || !kbit) {
			close(f);
			continue;
		}
		if (strstr(nm, "pm8941_pwrkey")) {
			if (best >= 0)
				close(best);
			return f;
		}
		if (best < 0)
			best = f;
		else
			close(f);
	}
	return best;
}
static int show_card(int ox, int oy, int modeset)
{
	struct St t;
	char L[MAXL][64];
	uint32_t fg[MAXL] = { 0 };
	int n;
	collect(&t);
	n = card(L, fg, &t);
	if (modeset || !g_map) {
		if (screen_alloc() < 0)
			return -1;
		draw(L, fg, n, ox, oy);
		return screen_commit();
	}
	draw(L, fg, n, ox, oy);
	return 0;
}
int main(int argc, char **argv)
{
	struct sigaction sa;
	struct pollfd pp;
	int pf, on = 0, ox = 0, oy = 0;
	uint64_t end_ms = 0, next_refresh_ms = 0;
	memset(&sa, 0, sizeof sa);
	sa.sa_handler = on_sig;
	sigaction(SIGTERM, &sa, 0);
	sigaction(SIGINT, &sa, 0);
	if (argc == 2 && !strcmp(argv[1], "--dump-status")) {
		struct St t;
		char L[MAXL][64];
		uint32_t fg[MAXL] = { 0 };
		int n;
		collect(&t);
		n = card(L, fg, &t);
		for (int i = 0; i < n; i++)
			puts(L[i]);
		return 0;
	}
	if (argc == 3 && !strcmp(argv[1], "--show")) {
		char *e = 0;
		long s = strtol(argv[2], &e, 10);
		int idx;
		if (!e || *e || s <= 0 || s > 86400) {
			fprintf(stderr, "usage: statusd --show <sec>\n");
			return 2;
		}
		g_fd = drm_open();
		if (g_fd < 0 || drm_setup() < 0) {
			fprintf(stderr, "statusd: no DRM\n");
			return 1;
		}
		bl_find();
		idx = pos_get();
		pos_set((idx + 1) % 8);
		if (show_card(OX[idx], OY[idx], 1)) {
			fprintf(stderr, "statusd: display failed\n");
			return 1;
		}
		for (long i = 0; i < s && !quit; i++)
			sleep(1);
		screen_off();
		return 0;
	}
	if (argc == 3 && !strcmp(argv[1], "--screenshot")) {
		struct St t;
		char L[MAXL][64];
		uint32_t fg[MAXL] = { 0 };
		int n, idx, rc;
		g_w = 1440;
		g_h = 3120;
		g_fd = drm_open();
		if (g_fd >= 0 && drm_setup() == 0 && g_mode.hdisplay && g_mode.vdisplay) {
			g_w = g_mode.hdisplay;
			g_h = g_mode.vdisplay;
		}
		if (g_fd >= 0) {
			close(g_fd);
			g_fd = -1;
		}
		g_pitch = g_w * 4;
		g_map = calloc((size_t)g_h, (size_t)g_pitch);
		if (!g_map) {
			fprintf(stderr, "statusd: out of memory\n");
			return 1;
		}
		idx = pos_get();
		collect(&t);
		n = card(L, fg, &t);
		draw(L, fg, n, OX[idx], OY[idx]);
		rc = write_ppm(argv[2]);
		free(g_map);
		g_map = 0;
		if (rc < 0) {
			fprintf(stderr, "statusd: cannot write %s\n", argv[2]);
			return 1;
		}
		return 0;
	}
	if (argc != 1) {
		fprintf(stderr, "usage: statusd [--dump-status|--show <sec>|--screenshot <file.ppm>]\n");
		return 2;
	}
	g_fd = drm_open();
	if (g_fd < 0 || drm_setup() < 0) {
		fprintf(stderr, "statusd: no DRM (/dev/dri/card0 unavailable, headless rescue?), exiting\n");
		return 0;
	}
	bl_find();
	screen_off();
	pf = open_pkey();
	if (pf < 0) {
		fprintf(stderr, "statusd: no power key input\n");
		return 1;
	}
	pp.fd = pf;
	pp.events = POLLIN;
	pp.revents = 0;
	for (;;) {
		int timeout = -1;
		if (on) {
			uint64_t now = now_ms();
			uint64_t dl = end_ms < next_refresh_ms ? end_ms : next_refresh_ms;
			timeout = dl > now ? (int)(dl - now) : 0;
		}
		int r = poll(&pp, 1, timeout);
		if (quit)
			break;
		if (r > 0 && (pp.revents & POLLIN)) {
			struct input_event ev[32];
			ssize_t n = read(pf, ev, sizeof ev);
			if (n > 0) {
				size_t m = (size_t)n / sizeof ev[0];
				for (size_t i = 0; i < m; i++) {
					int idx;
					if (ev[i].type != EV_KEY || ev[i].code != KEY_POWER || ev[i].value != 1)
						continue;
					if (!on) {
						idx = pos_get();
						pos_set((idx + 1) % 8);
						ox = OX[idx];
						oy = OY[idx];
						if (!show_card(ox, oy, 1)) {
							on = 1;
							end_ms = now_ms() + 30000;
							next_refresh_ms = now_ms() + 2000;
						}
					} else {
						screen_off();
						on = 0;
					}
					break;
				}
			}
		} else if (r == 0 && on) {
			uint64_t now = now_ms();
			if (now >= end_ms || quit) {
				screen_off();
				on = 0;
			} else if (now >= next_refresh_ms) {
				(void)show_card(ox, oy, 0);
				next_refresh_ms = now + 2000;
			}
		} else if (r < 0 && errno != EINTR) {
			break;
		}
	}
	screen_off();
	return 0;
}

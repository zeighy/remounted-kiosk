/*
 * adw-fbsplash: boot splash drawn straight into the framebuffer (/dev/fb0).
 *
 * Started in the background from the initramfs (init-top). Waits for the display to appear, paints a
 * dark background with "Starting..." and animates a spinner until the kiosk compositor takes over the
 * screen or the time limit is reached. It never holds DRM master and nothing waits for it, so if it
 * fails the boot simply continues without a splash.
 *
 * Data (BGRA, pre-blended on the background colour):
 *   msg.raw   600x70             spin.raw  36 frames of 72x72
 * Usage: adw-fbsplash [datadir] [seconds]
 */
#include <fcntl.h>
#include <linux/fb.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define MSG_W 600
#define MSG_H 70
#define SP_W 72
#define SP_H 72
#define SP_N 36
#define BG 0xFF0D0F14u /* ARGB of the background (matches the pre-rendered images) */

static void msleep(long ms) { struct timespec t = { ms / 1000, (ms % 1000) * 1000000L }; nanosleep(&t, NULL); }

static void *load(const char *dir, const char *name, size_t want) {
	char path[256];
	snprintf(path, sizeof path, "%s/%s", dir, name);
	FILE *f = fopen(path, "rb");
	if (!f) return NULL;
	void *buf = malloc(want);
	size_t got = buf ? fread(buf, 1, want, f) : 0;
	fclose(f);
	if (got != want) { free(buf); return NULL; }
	return buf;
}

static void blit(uint8_t *fb, long stride, int x0, int y0, const uint8_t *src, int w, int h, int xres, int yres) {
	for (int y = 0; y < h; y++) {
		int yy = y0 + y;
		if (yy < 0 || yy >= yres) continue;
		int x = x0 < 0 ? -x0 : 0, n = w - x;
		if (x0 + w > xres) n -= (x0 + w - xres);
		if (n > 0) memcpy(fb + yy * stride + (long)(x0 + x) * 4, src + ((long)y * w + x) * 4, (size_t)n * 4);
	}
}

int main(int argc, char **argv) {
	const char *dir = argc > 1 ? argv[1] : "/usr/share/adw-splash";
	int seconds = argc > 2 ? atoi(argv[2]) : 45;
	uint8_t *msg = load(dir, "msg.raw", MSG_W * MSG_H * 4);
	uint8_t *spin = load(dir, "spin.raw", (size_t)SP_N * SP_W * SP_H * 4);
	if (!msg || !spin) return 1;

	int fd = -1;
	for (int i = 0; i < 400 && fd < 0; i++) {            /* wait up to 20 s for the display */
		fd = open("/dev/fb0", O_RDWR);
		if (fd < 0) msleep(50);
	}
	if (fd < 0) return 1;

	struct fb_var_screeninfo v;
	struct fb_fix_screeninfo fx;
	if (ioctl(fd, FBIOGET_VSCREENINFO, &v) || ioctl(fd, FBIOGET_FSCREENINFO, &fx) || v.bits_per_pixel != 32) return 1;
	uint8_t *fb = mmap(NULL, fx.smem_len, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
	if (fb == MAP_FAILED) return 1;
	if (v.yoffset) { v.yoffset = 0; ioctl(fd, FBIOPAN_DISPLAY, &v); }
	uint8_t *vis = fb;                                 /* visible page (yoffset 0) */
	long stride = fx.line_length;
	int W = v.xres, H = v.yres;

	for (int y = 0; y < H; y++) {                      /* background */
		uint32_t *row = (uint32_t *)(vis + y * stride);
		for (int x = 0; x < W; x++) row[x] = BG;
	}
	int sx = W / 2 - SP_W / 2, sy = H / 2 - SP_H / 2 - 30;
	blit(vis, stride, W / 2 - MSG_W / 2, sy + SP_H + 6, msg, MSG_W, MSG_H, W, H);

	time_t end = time(NULL) + seconds;
	for (int i = 0; time(NULL) < end; i = (i + 1) % SP_N) {
		/* someone else took the console framebuffer (fbcon redraw) or the screen size changed: stop */
		struct fb_var_screeninfo now;
		if (ioctl(fd, FBIOGET_VSCREENINFO, &now) || now.xres != v.xres || now.yres != v.yres) break;
		blit(vis, stride, sx, sy, spin + (size_t)i * SP_W * SP_H * 4, SP_W, SP_H, W, H);
		msleep(40);
	}
	return 0;
}

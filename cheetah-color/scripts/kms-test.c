// SPDX-License-Identifier: MIT
// Run with the shell stopped and an active fbdev console. Uses only DRM UAPI.
#include <drm.h>
#include <drm_fourcc.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#define PTR(x) ((uintptr_t)(x))
#define ARRAY_SIZE(x) (sizeof(x) / sizeof((x)[0]))
static int fd;
static uint32_t crtc_id, connector_id;
static struct drm_mode_crtc crtc;

static void check(int ok, const char *what)
{
	if (!ok) {
		perror(what);
		exit(1);
	}
}

#define CALL(name, arg) check(!ioctl(fd, DRM_IOCTL_##name, &(arg)), #name)

static uint32_t prop(const char *name, uint64_t *value)
{
	uint32_t ids[64];
	uint64_t values[64];
	struct drm_mode_obj_get_properties props = {
		.obj_id = crtc_id, .obj_type = DRM_MODE_OBJECT_CRTC,
		.props_ptr = PTR(ids), .prop_values_ptr = PTR(values),
		.count_props = ARRAY_SIZE(ids),
	};

	CALL(MODE_OBJ_GETPROPERTIES, props);
	check(props.count_props <= ARRAY_SIZE(ids), "too many CRTC properties");
	for (unsigned i = 0; i < props.count_props; i++) {
		struct drm_mode_get_property p = { .prop_id = ids[i] };

		CALL(MODE_GETPROPERTY, p);
		if (!strcmp(name, p.name)) {
			if (value)
				*value = values[i];
			return p.prop_id;
		}
	}
	fprintf(stderr, "missing %s\n", name);
	exit(1);
}

static uint32_t property(const char *name)
{
	return prop(name, NULL);
}

/* Read-only: compare the active CRTC with the unmodified exported profile.
 * Run alongside the compositor with night/contrast controls off.
 */
static void verify_lut(const char *name, uint16_t *src, unsigned count, int shared)
{
	struct drm_color_lut lut[4913];
	uint64_t id;
	struct drm_mode_get_blob request = {};

	prop(name, &id);
	if (!count) {
		check(!id, "unexpected transform");
		printf("%s bypass\n", name);
		return;
	}
	check(id != 0, "missing transform");
	request.blob_id = id;
	request.data = PTR(lut);
	request.length = count * sizeof(*lut);
	CALL(MODE_GETPROPBLOB, request);
	check(request.length == count * sizeof(*lut), "wrong LUT size");
	for (unsigned i = 0; i < count; ++i) {
		uint16_t rgb[] = { lut[i].red, lut[i].green, lut[i].blue };

		for (unsigned c = 0; c < 3; c++) {
			unsigned v = (rgb[c] * 4096U + 32767) / 65535;

			if (v != src[shared ? i : 3 * i + c]) {
				fprintf(stderr, "%s mismatch at %u channel %u\n", name, i, c);
				exit(1);
			}
		}
	}
	printf("%s matches %u nodes\n", name, count);
}

static void verify(const char *path)
{
	uint16_t samples[65 + 195 + 4913 * 3];
	char header[8];
	FILE *file = fopen(path, "rb");

	check(file != NULL, path);
	check(fread(header, sizeof(header), 1, file) == 1 && !memcmp(header, "GS201v1", 7),
	      "invalid profile");
	check(fread(samples, sizeof(samples), 1, file) == 1, "short profile");
	fclose(file);
	verify_lut("GS_GAMMA_MATRIX", NULL, 0, 0);
	verify_lut("CTM", NULL, 0, 0);
	verify_lut("DEGAMMA_LUT", samples, header[7] ? 65 : 0, 1);
	verify_lut("GAMMA_LUT", samples + 65, 65, 0);
	verify_lut("GS_CGC_LUT", samples + 260, 4913, 0);
}

static uint32_t blob(struct drm_color_lut *lut, size_t count)
{
	struct drm_mode_create_blob create = {
		.data = PTR(lut), .length = count * sizeof(*lut),
	};

	CALL(MODE_CREATEPROPBLOB, create);
	return create.blob_id;
}

static void color(uint32_t degamma, uint32_t gamma, int invalid)
{
	uint32_t ids[] = { property("DEGAMMA_LUT"), property("GAMMA_LUT") };
	uint32_t count = ARRAY_SIZE(ids);
	uint64_t values[] = { degamma, gamma };
	struct drm_mode_atomic req = {
		.flags = invalid ? DRM_MODE_ATOMIC_TEST_ONLY : 0,
		.count_objs = 1, .objs_ptr = PTR(&crtc_id),
		.count_props_ptr = PTR(&count), .props_ptr = PTR(ids),
		.prop_values_ptr = PTR(values),
	};

	if (invalid) {
		int ret = ioctl(fd, DRM_IOCTL_MODE_ATOMIC, &req);

		check(ret == -1 && errno == EINVAL, "invalid LUT must fail with EINVAL");
	} else {
		CALL(MODE_ATOMIC, req);
	}
}

static uint32_t pattern_ex(uint32_t format, int probe)
{
	unsigned bits = format == DRM_FORMAT_XRGB8888 ? 8 : 10;
	unsigned max = (1U << bits) - 1;
	uint32_t w = crtc.mode.hdisplay, h = crtc.mode.vdisplay;
	struct drm_mode_create_dumb buf = { .width = w, .height = h, .bpp = 32 };
	struct drm_mode_map_dumb map = { 0 };
	struct drm_mode_fb_cmd2 fb = { .width = w, .height = h, .pixel_format = format };
	uint8_t *base;

	CALL(MODE_CREATE_DUMB, buf);
	map.handle = buf.handle;
	CALL(MODE_MAP_DUMB, map);
	base = mmap(NULL, buf.size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, map.offset);
	check(base != MAP_FAILED, "mmap");
	for (unsigned y = 0; y < h; y++) {
		uint32_t *row = (uint32_t *)(base + y * buf.pitch);

		for (unsigned x = 0; x < w; x++) {
			unsigned v = x * max / (w - 1);
			unsigned grey = (v << (bits * 2)) | (v << bits) | v;
			unsigned rgb = (max / 2) << ((2 - (3 * x / w)) * bits);
			unsigned alpha = format == DRM_FORMAT_ARGB2101010 ? 3U << 30 : 0;

			if (probe == 2) {
				static const unsigned levels[] = {
					0, 12, 24, 36, 48, 64, 80, 96, 128, 160, 192, 255
				};
				unsigned level = levels[x * ARRAY_SIZE(levels) / w];

				level = (level * max + 127) / 255;
				row[x] = alpha | (level << (2 * bits)) | (level << bits) | level;
			} else if (probe) {
				/* Left to right: 1/8, 1/2 references, diagonal
				 * midpoint, off-axis quarter/half/three-quarter.
				 */
				static const uint32_t points[] = {
					1023U << 20, 1023U << 10,
					(32U << 20) | (32U << 10) | 32U,
					(16U << 20) | (32U << 10) | 48U,
					1023U,
				};

				row[x] = points[x * ARRAY_SIZE(points) / w];
			} else {
				row[x] = alpha | (y < h / 2 ? rgb : grey);
			}
		}
	}
	munmap(base, buf.size);
	fb.handles[0] = buf.handle;
	fb.pitches[0] = buf.pitch;
	CALL(MODE_ADDFB2, fb);
	return fb.fb_id;
}

static uint32_t pattern(uint32_t format)
{
	return pattern_ex(format, 0);
}

static void show(uint32_t fb, const char *label, unsigned delay)
{
	crtc.fb_id = fb;
	crtc.set_connectors_ptr = PTR(&connector_id);
	crtc.count_connectors = 1;
	CALL(MODE_SETCRTC, crtc);
	puts(label);
	usleep(delay);
}

static void stage(const char *label, unsigned matrix, unsigned linear, unsigned cube)
{
	uint32_t ids[] = { property("GS_GAMMA_MATRIX"), property("CTM"), property("GS_CGC_LUT") };
	uint32_t count = ARRAY_SIZE(ids);
	uint64_t values[] = { matrix, linear, cube };
	struct drm_mode_atomic req = {
		.count_objs = 1, .objs_ptr = PTR(&crtc_id),
		.count_props_ptr = PTR(&count), .props_ptr = PTR(ids),
		.prop_values_ptr = PTR(values),
	};

	CALL(MODE_ATOMIC, req);
	puts(label);
	sleep(2);
}

static uint32_t table(FILE *file, unsigned count, int shared)
{
	struct drm_color_lut lut[4913] = { 0 };

	for (unsigned i = 0; i < count; i++) {
		uint16_t rgb[3] = { 0 };
		unsigned n = shared ? 1 : 3;

		check(fread(rgb, sizeof(*rgb), n, file) == n, "short LUT");
		for (unsigned j = 0; j < n; j++) {
			check(rgb[j] <= 4096, "invalid sample");
			rgb[j] = (rgb[j] * 65535U + 2048) / 4096;
		}
		lut[i].red = rgb[0];
		lut[i].green = shared ? rgb[0] : rgb[1];
		lut[i].blue = shared ? rgb[0] : rgb[2];
	}
	return blob(lut, count);
}

static void levels(const char *profile)
{
	struct drm_mode_modeinfo modes[8];
	struct drm_mode_get_connector connector = {
		.connector_id = connector_id, .count_modes = ARRAY_SIZE(modes),
		.modes_ptr = PTR(modes),
	};
	struct drm_mode_crtc off = { .crtc_id = crtc_id };
	struct drm_mode_modeinfo fast = { 0 }, slow = { 0 };
	uint32_t eight = pattern_ex(DRM_FORMAT_XRGB8888, 2);
	uint32_t ten = pattern_ex(DRM_FORMAT_XRGB2101010, 2);
	FILE *file = fopen(profile, "rb");
	char header[8];
	uint32_t input, output, cube;

	check(file != NULL, profile);
	check(fread(header, sizeof(header), 1, file) == 1 && !memcmp(header, "GS201v1", 7),
	      "invalid profile");
	input = table(file, 65, 1);
	output = table(file, 65, 0);
	cube = table(file, 4913, 0);
	fclose(file);
	CALL(MODE_GETCONNECTOR, connector);
	check(connector.count_modes <= ARRAY_SIZE(modes), "too many modes");
	for (unsigned i = 0; i < connector.count_modes; i++) {
		if (modes[i].vrefresh == 120)
			fast = modes[i];
		if (modes[i].vrefresh == 60)
			slow = modes[i];
	}
	check(slow.clock && fast.clock, "missing 60/120 modes");
	crtc.mode = fast;
	color(0, 0, 0);
	show(eight, "XR24 native 120", 2500000);
	crtc.mode = slow;
	show(eight, "XR24 native 60", 2000000);
	color(header[7] ? input : 0, output, 0);
	stage("XR24 calibrated 60", 0, 0, cube);
	crtc.mode = fast;
	show(eight, "XR24 calibrated 120", 2000000);
	show(ten, "XR30 calibrated 120", 2000000);
	show(eight, "XR24 calibrated 120 again", 2000000);
	CALL(MODE_SETCRTC, off);
	puts("sleep");
	sleep(2);
	show(eight, "XR24 calibrated 120 wake", 2500000);
	verify(profile);
	color(0, 0, 0);
	stage("XR24 native 120 again", 0, 0, 0);
}

static void cycles(void)
{
	struct drm_mode_crtc off = { .crtc_id = crtc_id };
	uint32_t fb = pattern_ex(DRM_FORMAT_XRGB8888, 2);

	show(fb, "XR24 before sleep", 2000000);
	for (int i = 0; i < 6; i++) {
		CALL(MODE_SETCRTC, off);
		sleep(1);
		show(fb, "XR24 after wake", 2000000);
	}
}

static void interpolation(void)
{
	struct drm_color_lut lut[4913] = { 0 };
	struct drm_color_lut high = { 65535, 65535, 65535, 0 };
	struct drm_color_lut quarter = { 16384, 16384, 16384, 0 };
	struct drm_color_lut eighth = { 8192, 8192, 8192, 0 };
	struct drm_color_lut half = { 32768, 32768, 32768, 0 };

	/* A single bright corner gives min(x,y,z) for tetrahedral
	 * interpolation along the main diagonal and xyz for trilinear.
	 */
	lut[289 + 17 + 1] = high;
	lut[16 * 289] = eighth;
	lut[16 * 17] = half;
	lut[16] = quarter;
	show(pattern_ex(DRM_FORMAT_XRGB2101010, 1), "XR30 probe", 1700000);
	stage("1/8, 1/2, midpoint, (1/4,1/2,3/4), 1/4", 0, 0, blob(lut, 4913));
	stage("bypass", 0, 0, 0);
}

static void matrices(void)
{
	uint64_t one = 1ULL << 32;
	struct drm_color_ctm ctm = { .matrix = { one, 0, 0, 0, one, 0, 0, 0, one } };
	struct drm_color_lut lut[4913] = { 0 };
	uint32_t id = blob((void *)&ctm, 9);
	uint32_t half;

	ctm.matrix[0] = one / 2;
	ctm.matrix[1] = (1ULL << 63) | (one / 2);
	half = blob((void *)&ctm, 9);
	show(pattern(DRM_FORMAT_XRGB8888), "baseline", 2000000);
	stage("gamma identity", id, 0, 0);
	stage("gamma red = (R-G)/2", half, 0, 0);
	stage("linear identity", 0, id, 0);
	stage("linear red = (R-G)/2", 0, half, 0);
	for (unsigned i = 0; i < ARRAY_SIZE(lut); i++) {
		lut[i].red = (i / 289) * 65535 / 16;
		lut[i].green = (i / 17 % 17) * 65535 / 16;
		lut[i].blue = (i % 17) * 65535 / 16;
	}
	stage("cube B fast", 0, 0, blob(lut, 4913));
	for (unsigned i = 0; i < ARRAY_SIZE(lut); i++) {
		lut[i].red = (i % 17) * 65535 / 16;
		lut[i].blue = (i / 289) * 65535 / 16;
	}
	stage("cube R fast", 0, 0, blob(lut, 4913));
	for (unsigned i = 0; i < ARRAY_SIZE(lut); i++)
		lut[i].red = lut[i].green = lut[i].blue = i % 2 ? 32768 : 0;
	stage("alternating cube nodes", 0, 0, blob(lut, 4913));
	stage("bypass", 0, 0, 0);
}

int main(int argc, char **argv)
{
	struct drm_set_client_cap cap = { .capability = DRM_CLIENT_CAP_ATOMIC, .value = 1 };
	struct drm_mode_card_res res = {
		.count_crtcs = 1, .crtc_id_ptr = PTR(&crtc_id),
		.count_connectors = 1, .connector_id_ptr = PTR(&connector_id),
	};
	struct drm_color_lut lut[65] = { 0 };
	uint32_t id, split, short_lut, fb;
	unsigned delay = 200000;

	int readonly = argc == 3 && !strcmp(argv[1], "verify");

	int compare = argc == 3 && !strcmp(argv[1], "levels");

	if (!readonly && !compare && (argc != 2 || (strcmp(argv[1], "cycles") && strcmp(argv[1], "probe") && strcmp(argv[1], "matrix") && strcmp(argv[1], "lut") && strcmp(argv[1], "ten") &&
			  strcmp(argv[1], "visual") && strcmp(argv[1], "sleep")))) {
		fprintf(stderr, "usage: %s verify PROFILE | levels PROFILE | cycles|probe|matrix|lut|ten|visual|sleep\n", argv[0]);
		return 2;
	}
	setbuf(stdout, NULL);
	fd = open("/dev/dri/by-path/platform-1c240000.display-controller-card", O_RDWR);
	check(fd >= 0, "open gs-decon");
	CALL(SET_CLIENT_CAP, cap);
	CALL(MODE_GETRESOURCES, res);
	check(res.count_crtcs == 1 && res.count_connectors == 1, "unexpected resources");
	crtc.crtc_id = crtc_id;
	CALL(MODE_GETCRTC, crtc);
	check(crtc.mode_valid && crtc.mode.hdisplay == 1440 && crtc.mode.vdisplay == 3120,
	      "expected an active 1440x3120 fbdev console");
	if (compare) {
		levels(argv[2]);
		close(fd);
		return 0;
	}
	if (readonly) {
		verify(argv[2]);
		close(fd);
		return 0;
	}
	if (!strcmp(argv[1], "cycles")) {
		cycles();
		close(fd);
		return 0;
	}
	if (!strcmp(argv[1], "probe")) {
		interpolation();
		close(fd);
		return 0;
	}
	if (!strcmp(argv[1], "matrix")) {
		matrices();
		close(fd);
		return 0;
	}
	if (!strcmp(argv[1], "visual"))
		delay = 4000000;
	for (unsigned i = 0; i < ARRAY_SIZE(lut); i++)
		lut[i].red = lut[i].green = lut[i].blue = (i * 65535 + 32) / 64;
	id = blob(lut, 65);
	short_lut = blob(lut, 64);
	for (unsigned i = 0; i < ARRAY_SIZE(lut); i++)
		lut[i].red = 0;
	split = blob(lut, 65);
	color(short_lut, 0, 1);
	color(0, short_lut, 1);
	color(split, id, 1);
	puts("three invalid LUTs rejected");
	fb = pattern(DRM_FORMAT_XRGB8888);
	show(fb, "XR24 RGB + grey", delay);
	color(id, id, 0);
	puts("identity LUTs");
	usleep(delay);
	color(id, split, 0);
	puts("gamma without red");
	usleep(delay);
	color(0, 0, 0);
	puts("LUTs bypassed");
	usleep(delay);
	if (strcmp(argv[1], "lut")) {
		uint32_t xr30 = pattern(DRM_FORMAT_XRGB2101010);
		uint32_t ar30 = pattern(DRM_FORMAT_ARGB2101010);

		show(xr30, "XR30 RGB + grey", delay);
		show(ar30, "AR30 RGB + grey", delay);
		if (!strcmp(argv[1], "sleep")) {
			struct drm_mode_crtc off = { .crtc_id = crtc_id };

			color(id, id, 0);
			usleep(delay);
			CALL(MODE_SETCRTC, off);
			puts("CRTC disabled from AR30 with both LUTs");
			sleep(2);
			show(xr30, "XR30 after wake", delay);
			color(0, 0, 0);
		}
		show(fb, "XR24 restored", delay);
	}
	close(fd);
	return 0;
}

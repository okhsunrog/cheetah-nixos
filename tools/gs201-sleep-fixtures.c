// SPDX-License-Identifier: GPL-2.0-only
/* Offline fixtures for test-gs201-sleep.py. No device files or firmware IPC. */
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
#define U32_MAX UINT32_MAX
#define __iomem
#define IS_ALIGNED(x, a) (!((x) & ((a) - 1)))
#define ARRAY_SIZE(x) (sizeof(x) / sizeof((x)[0]))
#define BUILD_BUG_ON(x) _Static_assert(!(x), #x)
#define BIT(n) (1u << (n))
#define GENMASK(h, l) ((UINT32_MAX >> (31 - (h))) & (UINT32_MAX << (l)))
#define FIELD_GET(mask, v) (((v) & (mask)) >> __builtin_ctz(mask))
#define memcpy_fromio memcpy

static u8 readb(const void *p)
{
	return *(const u8 *)p;
}

static u32 readl(const void *p)
{
	u32 v;
	memcpy(&v, p, sizeof(v));
	return v;
}

#include "exynos-acpm-flexpmu.h"
#include "retention-state.h"

static void test_buffer(void)
{
	u32 mem[1024] = {0}, pos = 0;
	u8 *b = (u8 *)mem;
	const u32 size = sizeof(mem);
#define FIND() gs201_find_flexpmu(mem, sizeof(mem), 32, 2, &pos)
	assert(FIND() == -ENOENT);
	assert(gs201_find_flexpmu(mem, size, 32, 33, &pos) == -EINVAL);
	assert(gs201_find_flexpmu(mem, size, 0xfffffff0, 2, &pos) == -EINVAL);
	mem[(32 + 48 + 12) / 4] = 256;
	mem[(256 + 68) / 4] = 512;
	mem[(512 + 8) / 4] = 544;
	mem[544 / 4] = 384;
	mem[(544 + 4) / 4] = size - 384;
	memcpy(b + 544 + 12, "FLEXPMU_DBG", 12);
	assert(FIND() == -ENOENT);
	b[256 + 64] = 1;
	assert(FIND() == 0 && pos == size - 384);
	b[256 + 63] = 1;
	assert(FIND() == -ENOENT);
	b[256 + 63] = 0;
	mem[544 / 4] = 383;
	assert(FIND() == -EINVAL);
	mem[544 / 4] = 385;
	assert(FIND() == -EINVAL);
	mem[544 / 4] = 384;
	mem[(544 + 4) / 4] = 0xfffffff0;
	assert(FIND() == -EINVAL);
	mem[(544 + 4) / 4] = size - 384;
	mem[(544 + 8) / 4] = 512;
	/* A second matching node is rejected before the walk limit. */
	assert(FIND() == -EINVAL);
	b[544 + 23] = '!';
	assert(FIND() == -ELOOP);
	mem[(544 + 8) / 4] = 0;
	assert(FIND() == -ENOENT);
	b[544 + 23] = 0;
	mem[(32 + 12) / 4] = 256;
	assert(FIND() == -EINVAL);
	mem[(32 + 12) / 4] = 0;
	for (u32 offset = 0; offset < size; offset++) {
		mem[(512 + 8) / 4] = offset;
		(void)FIND();
	}
#undef FIND
	puts("FlexPMU buffer size, alignment, versions, duplicate names and cycles passed");
}

struct acpm_handle;
struct pmic_ops {
	int (*read_reg)(struct acpm_handle *, int, int, u8, int, u8 *);
	int (*update_reg)(struct acpm_handle *, int, int, u8, int, u8, u8);
};
struct acpm_ops { struct pmic_ops pmic; };
struct acpm_handle {
	const struct acpm_ops *ops;
	u8 value[4], writes[16];
	unsigned int calls, count, fault;
	bool after_write, lose_write;
};
#include "retention-code.h"

static int index_of(int ipc, int bank, u8 addr, int channel)
{
	static const u8 allowed[] = {0x13, 0x15, 0x1b, 0x1f};
	assert(ipc == 2 && bank == 1 && channel == 1);
	for (int i = 0; i < 4; i++)
		if (allowed[i] == addr)
			return i;
	assert(!"unexpected register");
	return -1;
}

static int read_reg(struct acpm_handle *h, int ipc, int bank, u8 addr, int ch, u8 *v)
{
	const int i = index_of(ipc, bank, addr, ch);
	if (++h->calls == h->fault)
		return -ETIMEDOUT;
	*v = h->value[i];
	return 0;
}

static int write_reg(struct acpm_handle *h, int ipc, int bank, u8 addr, int ch, u8 val, u8 mask)
{
	const int i = index_of(ipc, bank, addr, ch);
	assert(mask == BIT(6) && !(val & ~mask));
	assert(h->value[i] & BIT(7));
	assert(h->count < ARRAY_SIZE(h->writes));
	const bool fail = ++h->calls == h->fault;
	if (!fail || h->after_write) {
		h->writes[h->count++] = i;
		if (!h->lose_write)
			h->value[i] = (h->value[i] & ~mask) | val;
	}
	return fail ? -ETIMEDOUT : 0;
}

static const struct acpm_ops ops = { .pmic = {read_reg, write_reg} };

static void setup(struct gs201_sleep *s, struct acpm_handle *h, unsigned int bitmap)
{
	*h = (struct acpm_handle){ .ops = &ops };
	*s = (struct gs201_sleep){ .acpm = h };
	for (int i = 0; i < 4; i++)
		h->value[i] = ((bitmap & BIT(i)) ? 0x80 : 0xc0) | (9 * i + 1);
}

static void test_rails(void)
{
	struct acpm_handle h;
	struct gs201_sleep s;
	u8 prior[4];

	for (unsigned int mask = 0; mask < 16; mask++) {
		setup(&s, &h, mask);
		memcpy(prior, h.value, sizeof(prior));
		assert(!gs201_rails_prepare(&s, false));
		assert(!h.count && !s.rails.attempted);
		assert(!gs201_rails_prepare(&s, true));
		assert(s.rails.attempted == mask && s.rails.verified == mask);
		for (int i = 0; i < 4; i++) {
			assert(h.value[i] == (prior[i] | BIT(6)));
			/* Firmware may change other bits between phases. */
			h.value[i] ^= 0x25;
		}
		const unsigned int count = h.count;
		assert(!gs201_rails_finish(&s));
		assert(s.rails.restored == mask && h.count == 2 * count);
		for (unsigned int i = 0; i < count; i++)
			assert(h.writes[i] == h.writes[h.count - i - 1]);
		for (int i = 0; i < 4; i++)
			assert(h.value[i] == (prior[i] ^ 0x25));
	}
	for (int i = 0; i < 4; i++) {
		for (int mode = 0; mode < 2; mode++) {
			setup(&s, &h, 15);
			h.value[i] = mode << 6;
			assert(gs201_rails_prepare(&s, true) == -EINVAL);
			assert(!h.count && !s.rails.attempted);
		}
	}
	/* Every preflight, update and readback can time out. A write might land. */
	for (int fault = 1; fault <= 16; fault++) {
		for (int after = 0; after <= 1; after++) {
			setup(&s, &h, 15);
			memcpy(prior, h.value, sizeof(prior));
			h.after_write = after;
			h.fault = fault;
			assert(gs201_rails_prepare(&s, true) == -ETIMEDOUT);
			assert(!gs201_rails_finish(&s));
			assert(!memcmp(h.value, prior, sizeof(prior)));
		}
	}
	setup(&s, &h, 15);
	h.lose_write = true;
	assert(gs201_rails_prepare(&s, true) == -EIO);
	assert(!gs201_rails_finish(&s));
	/* A rollback error must not suppress restoration of the other rails. */
	for (int fault = 1; fault <= 12; fault++) {
		for (int after = 0; after <= 1; after++) {
			setup(&s, &h, 15);
			memcpy(prior, h.value, sizeof(prior));
			assert(!gs201_rails_prepare(&s, true));
			h.after_write = after;
			h.fault = h.calls + fault;
			assert(gs201_rails_finish(&s) == -ETIMEDOUT);
			const int failed = 3 - (fault - 1) / 3;
			assert(s.rails.restored == (15 ^ BIT(failed)));
			for (int i = 0; i < 4; i++) {
				if (i != failed)
					assert(h.value[i] == prior[i]);
			}
			assert(!gs201_rails_finish(&s));
			assert(!memcmp(h.value, prior, sizeof(prior)));
		}
	}
	for (int i = 0; i < 4; i++) {
		setup(&s, &h, 15);
		assert(!gs201_rails_prepare(&s, true));
		h.value[i] = 0x40;
		assert(gs201_rails_finish(&s) == -ESTALE);
		assert(s.rails.restored == (15 ^ BIT(i)) && h.value[i] == 0x40);
	}
	puts("PMIC mode combinations, masked writes, timeouts and reverse rollback passed");
}

struct regmap {
	u32 regs[0x4000 / sizeof(u32)];
};

static struct regmap pmu, intr;
static unsigned int accesses, fail_at;
static bool late_error;

static u32 *at(struct regmap *map, u32 offset)
{
	assert(offset < sizeof(map->regs) && !(offset & 3));
	return &map->regs[offset / 4];
}

static int regmap_read(struct regmap *map, u32 reg, u32 *v)
{
	if (++accesses == fail_at)
		return -ETIMEDOUT;
	*v = *at(map, reg);
	return 0;
}

static int regmap_write(struct regmap *map, u32 reg, u32 value)
{
	bool fail = ++accesses == fail_at;
	if (fail && !late_error)
		return -ETIMEDOUT;
	/* Secure firmware consumes one wake source on the board. */
	if (map == &pmu && reg == GS101_TOP_INT_EN)
		value &= ~BIT(7);
	if (map == &intr && (reg & 0xff) == 12)
		*at(map, reg - 4) &= ~value;
	else
		*at(map, reg) = value;
	return fail ? -ETIMEDOUT : 0;
}

static int regmap_set_bits(struct regmap *map, u32 reg, u32 bits)
{
	return regmap_write(map, reg, *at(map, reg) | bits);
}

static int regmap_clear_bits(struct regmap *map, u32 reg, u32 bits)
{
	return regmap_write(map, reg, *at(map, reg) & ~bits);
}

static void gs201_mark(struct gs201_sleep *s, u32 step)
{
	if (s->record)
		memcpy(s->record + 4, &step, sizeof(step));
}

int gs201_read_wakeup(struct gs201_sleep *s);
#include "wake-code.h"

static void init_wake(struct gs201_sleep *s)
{
	memset(&pmu, 0, sizeof(pmu));
	memset(&intr, 0, sizeof(intr));
	*s = (struct gs201_sleep){ .pmu = &pmu, .intr = &intr };
	accesses = fail_at = 0;
	*at(&pmu, 0x3a80) = 0xffffffff;
	*at(&pmu, 0x3a84) = 0xbff7e33f;
	*at(&pmu, 0x3a88) = 7;
	*at(&pmu, 0x1044) = 0x22;
	*at(&intr, 0x200) = 0x20;
	for (int i = 0; i < 7; i++)
		*at(&pmu, 0x3cb0 + 4 * i) = 0xa0000000 + i;
}

static void assert_cleanup(void)
{
	assert(!*at(&pmu, 0x860));
	assert(!*at(&pmu, 0x3944) && !*at(&pmu, 0x3964));
	assert(*at(&pmu, 0x1044) == 0x22 && *at(&intr, 0x200) == 0x20);
	for (int i = 0; i < 7; i++)
		assert(*at(&pmu, 0x3cb0 + 4 * i) == 0xa0000000u + i);
}

static void test_wake(void)
{
	struct gs201_sleep s;
	const u32 busy[] = {0x1084, 0x1404, 0x1604, 0x3ec0, 0x3ec4, 0x3ec8,
			    0x3944, 0x3964, 0x860};

	for (size_t i = 0; i < ARRAY_SIZE(busy); i++) {
		init_wake(&s);
		*at(&pmu, busy[i]) = 1;
		assert(gs201_wake_check(&s) == -EIO && s.wake.bad_reg == busy[i]);
	}
	init_wake(&s);
	*at(&pmu, 0x3a80) &= ~BIT(19);
	assert(gs201_wake_check(&s) == -ENXIO);
	init_wake(&s);
	*at(&pmu, 0x3a84) |= BIT(11);
	assert(gs201_wake_check(&s) == -ENXIO);

	unsigned int steps = 0;
	for (int collapsed = 0; collapsed <= 1; collapsed++) {
		init_wake(&s);
		assert(!gs201_wake_check(&s));
		accesses = 0;
		assert(!gs201_wake_arm(&s));
		assert(!gs201_wake_enter(&s));
		steps = accesses;
		assert(*at(&pmu, 0x860) == 4 && *at(&pmu, 0x1044) == 0x2a);
		assert(*at(&pmu, 0x3cc8) == 0xa000066c);
		assert(*at(&pmu, 0x3944) == 0x1001f03f && *at(&pmu, 0x3964) == 0x1f0);
		assert(*at(&intr, 0x200) == 0x21);
		*at(&pmu, 0x3a10) = BIT(14) | BIT(4);
		*at(&intr, 0x108) = *at(&intr, 0x208) = *at(&intr, 0x408) = 3;
		*at(&intr, 0x1b08) = *at(&intr, 0x1f08) = UINT32_MAX;
		assert(!gs201_wake_disarm(&s, collapsed));
		assert_cleanup();
		assert(*at(&pmu, 0x3a10) == (collapsed ? BIT(14) | BIT(4) : BIT(4)));
		assert(*at(&intr, 0x108) == (collapsed ? 3u : 2u));
		assert(*at(&intr, 0x208) == (collapsed ? 2u : 3u));
		assert(*at(&intr, 0x408) == (collapsed ? 3u : 2u));
		assert(!*at(&intr, 0x1b08) && !*at(&intr, 0x1f08));
	}

	for (unsigned int fault = 1; fault <= steps; fault++) {
		for (int after = 0; after <= 1; after++) {
			init_wake(&s);
			assert(!gs201_wake_check(&s));
			accesses = 0;
			fail_at = fault;
			late_error = after;
			int rc = gs201_wake_arm(&s);
			if (!rc)
				rc = gs201_wake_enter(&s);
			assert(rc == -ETIMEDOUT);
			assert(!gs201_wake_disarm(&s, false));
			assert_cleanup();
		}
	}
	printf("Wake masks, both exit paths and %u PMU fault positions passed\n", steps);
}

#include "gs201-sleep-transactions.c"

int main(void)
{
	test_buffer();
	test_rails();
	test_wake();
	test_transactions();
	return 0;
}

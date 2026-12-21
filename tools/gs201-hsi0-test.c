// SPDX-License-Identifier: GPL-2.0-only
/* Exercise Cheetah clock-island sequencing with no device or real MMIO. */
#include <assert.h>
#include <errno.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

typedef uint32_t u32;
typedef uint16_t u16;
#define __iomem
#define ARRAY_SIZE(x) (sizeof(x) / sizeof((x)[0]))
#define BIT(n) (1u << (n))
#define GS101_SUBBBLK_OFFSET_HSI0 0
#define GS101_SUBBLK_STATUS(b) ((b) + 1)
#define GS101_PHY_CTRL_USB20 2
#define GS101_PHY_CTRL_USBDP 3
#define EXYNOS4_PHY_ENABLE 1
#define dev_err(...) do {} while (0)
#define dev_dbg(...) do {} while (0)
#define dev_get_drvdata(dev) ((dev)->driver_data)
struct regmap { unsigned int values[4]; };
struct device { void *driver_data; };
struct regulator { bool enabled; };
struct arm_smccc_res { unsigned long a0; };
enum failure {
	NONE, READ_FAIL, SAVE_FAIL, DOWN_TIMEOUT, UP_TIMEOUT, VDD_OFF, VDD_ON,
	PLL_OFF, PLL_ON, PLL_LOCK, RESTORE_FAIL, OWNER_CHANGE, DMA_READBACK,
};
static enum failure fail;
static struct regulator vdd, pll;
static struct regmap pmu;
static u32 cmu[0x4000 / 4], sysreg[0x200 / 4], owner;
static unsigned transactions;
static int regulator_enable(struct regulator *r)
{
	assert(!r->enabled);
	if (r == &pll) assert(vdd.enabled);
	if ((fail == PLL_ON && r == &pll) || (fail == VDD_ON && r == &vdd))
		return -EIO;
	r->enabled = true;
	return 0;
}
static int regulator_disable(struct regulator *r)
{
	assert(!pmu.values[1]);
	assert(r->enabled);
	if (r == &vdd) assert(!pll.enabled);
	if ((fail == PLL_OFF && r == &pll) || (fail == VDD_OFF && r == &vdd))
		return -EIO;
	r->enabled = false;
	return 0;
}
static int regmap_read(struct regmap *m, int reg, unsigned int *val)
{
	if (fail == READ_FAIL) return -EIO;
	*val = m->values[reg];
	return 0;
}
static int regmap_update_bits(struct regmap *m, int reg, unsigned int mask, unsigned int value)
{
	assert(!reg && mask == 1 && pll.enabled && vdd.enabled);
	m->values[0] = value;
	if ((value && fail == UP_TIMEOUT) || (!value && fail == DOWN_TIMEOUT))
		return 0;
	m->values[1] = value;
	if (!value) {
		memset(cmu, 0, sizeof(cmu));
		memset(sysreg, 0, sizeof(sysreg));
		owner = 1;
	}
	return 0;
}
static u32 readl(void *p)
{
	assert(pmu.values[1] && vdd.enabled && pll.enabled);
	return *(u32 *)p;
}
static void writel(u32 val, void *p)
{
	assert(pmu.values[1] && vdd.enabled && pll.enabled);
	if (p == &owner && fail == DMA_READBACK) return;
	*(u32 *)p = val;
}
#define regmap_read_poll_timeout(m,r,v,cond,us,max) \
	(regmap_read(m, r, &(v)) == 0 && (cond) ? 0 : -ETIMEDOUT)
#define readl_poll_timeout(r,val,cond,us,max) \
	(((val) = readl(r)), fail != PLL_LOCK && (cond) ? 0 : -ETIMEDOUT)
static void arm_smccc_smc(u32 command, bool restore, u32 gate, u32 group,
		u32 a, u32 b, u32 c, u32 d, struct arm_smccc_res *r)
{
	assert(command && gate && group == 2 && !a && !b && !c && !d);
	assert(pmu.values[1]);
	transactions++;
	r->a0 = restore ? fail == RESTORE_FAIL : fail == SAVE_FAIL;
}

#include "hsi0-kernel.inc"

static struct gs201_hsi0 h;
static struct device dev = { &h };

static void reset(void)
{
	fail = NONE;
	vdd.enabled = pll.enabled = true;
	owner = transactions = 0;
	pmu = (struct regmap) { { 1, 1, 0, 0 } };
	h = (struct gs201_hsi0) { .dev = &dev, .pmu = &pmu, .cmu = cmu, .sysreg = sysreg,
		.s2mpu = &owner, .vdd = &vdd, .pll = &pll, .vdd_on = true, .pll_on = true };
	for (unsigned i = 0; i < ARRAY_SIZE(hsi0_cal_offsets); i++)
		cmu[hsi0_cal_offsets[i] / 4] = i + 1;
	cmu[HSI0_PLL_CTL / 4] |= HSI0_PLL_ENABLE | HSI0_PLL_LOCKED;
	sysreg[HSI0_DRCG / 4] = 0x64;
	sysreg[HSI0_MEMCLK / 4] = 0x12;
}
static void healthy(void)
{
	assert(!h.saved && pmu.values[1] && vdd.enabled && pll.enabled);
	assert(h.pll_on && h.vdd_on && !owner);
	assert(sysreg[HSI0_DRCG / 4] == 0x64 && sysreg[HSI0_MEMCLK / 4] == 0x12);
	for (unsigned i = 0; i < ARRAY_SIZE(hsi0_cal_offsets); i++) {
		u32 expected = i + 1;
		if (hsi0_cal_offsets[i] == HSI0_PLL_CTL)
			expected |= HSI0_PLL_ENABLE | HSI0_PLL_LOCKED;
		assert(cmu[hsi0_cal_offsets[i] / 4] == expected);
	}
}
int main(void)
{
	reset();
	assert(gs201_hsi0_restore(&h) == -EACCES);
	for (int i = 0; i < 4; i++) {
		pmu.values[i] ^= 1;
		assert(gs201_hsi0_suspend(&dev) == -EBUSY);
		pmu.values[i] ^= 1;
	}
	assert(!transactions);
	fail = READ_FAIL;
	assert(gs201_hsi0_suspend(&dev) == -EBUSY && !transactions);
	fail = NONE;
	owner = 1;
	assert(gs201_hsi0_suspend(&dev) == -EBUSY && !transactions && owner == 1);
	owner = 0;
	for (int i = 0; i < 64; i++) {
		assert(!gs201_hsi0_suspend(&dev));
		assert(h.saved && !pmu.values[1] && !vdd.enabled && !pll.enabled);
		assert(!gs201_hsi0_resume(&dev));
		healthy();
	}
	for (int i = SAVE_FAIL; i <= DMA_READBACK; i++) {
		reset();
		if (i == SAVE_FAIL || i == DOWN_TIMEOUT) {
			fail = i;
			assert(gs201_hsi0_suspend(&dev) == -EBUSY && h.veto);
			healthy();
			continue;
		}
		if (i == VDD_OFF || i == PLL_OFF) {
			fail = i;
			assert(!gs201_hsi0_suspend(&dev));
			assert(h.vdd_on && vdd.enabled);
			fail = NONE;
		} else {
			assert(!gs201_hsi0_suspend(&dev));
			fail = i;
			if (i == OWNER_CHANGE) h.ctrl0 = 1;
			assert(gs201_hsi0_resume(&dev) < 0 && h.saved && owner == 1);
			h.ctrl0 = 0;
			fail = NONE;
		}
		assert(!gs201_hsi0_resume(&dev));
		healthy();
	}
	puts("PASS: HSI0 vetoes, context restoration, ordered supply and recovery failures");
}

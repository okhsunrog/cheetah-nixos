// SPDX-License-Identifier: GPL-2.0-only
/* Exercise the kernel's role transitions, enable fields and supply sequencing. */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <errno.h>
#include <string.h>
#include <dt-bindings/regulator/samsung,s2mpg12-regulator.h>

typedef uint32_t u32;
#define ARRAY_SIZE(x) (sizeof(x) / sizeof((x)[0]))
#define BIT(n) (1ul << (n))
#define __ffs(n) __builtin_ctz(n)
#define hweight32(n) __builtin_popcount(n)
#define dev_err(...) do {} while (0)
#define EXYNOS4_PHY_ENABLE BIT(0)
struct regmap { unsigned int values[8]; };
static int regmap_read(struct regmap *map, int reg, unsigned int *val)
{
	if (!map) return -EIO;
	*val = map->values[reg];
	return 0;
}
static int regmap_update_bits(struct regmap *map, int reg, unsigned mask, unsigned value)
{
	map->values[reg] = (map->values[reg] & ~mask) | (value & mask);
	return 0;
}
enum {
	REGULATOR_MODE_INVALID = 0, REGULATOR_MODE_NORMAL = 2,
	REGULATOR_MODE_STANDBY = 8,
};
struct s2mps11_info { unsigned long suspend_state[1]; bool hsi0_supply; };
struct regulator_desc { unsigned int enable_mask, enable_reg; };
struct regulator_dev {
	struct s2mps11_info *data;
	struct regulator_desc *desc;
	struct regmap *regmap;
	unsigned int id;
};
#define rdev_get_drvdata(r) ((r)->data)
#define rdev_get_id(r) ((r)->id)
#define assign_bit(n, dst, v) ((dst)[0] = ((dst)[0] & ~BIT(n)) | ((v) ? BIT(n) : 0))
#define test_bit(n, src) ((src)[0] & BIT(n))
static int regulator_enable_regmap(struct regulator_dev *r)
{
	return regmap_update_bits(r->regmap, r->desc->enable_reg, r->desc->enable_mask,
				  r->desc->enable_mask);
}
#ifdef TEST_HSI0_LDO
static struct regmap mock_pmu;
static bool pmu_missing;
#define S2MPG12_LDO7 6
#define GS101_SUBBBLK_OFFSET_HSI0 0
#define GS101_SUBBLK_STATUS(b) ((b) + 1)
#define IS_ERR(ptr) ((ptr) == NULL)
#define PTR_ERR(ptr) (-ENODEV)
#define exynos_get_pmu_regmap() (pmu_missing ? NULL : &mock_pmu)
static int regulator_disable_regmap(struct regulator_dev *r)
{
	return regmap_update_bits(r->regmap, r->desc->enable_reg, r->desc->enable_mask, 0);
}
#endif
struct regulator_bulk_data { int consumer; };
struct phy_usb_instance { struct regmap *reg_pmu; unsigned int pmu_offset; };
struct exynos5_usbdrd_phy {
	struct phy_usb_instance phys[2];
	struct regulator_bulk_data *regulators;
	unsigned long supply_votes;
	struct { int n_regulators; } *drv_data;
};
static unsigned int held, order;
static int fail_on = -1, fail_off = -1;
static int regulator_enable(int n)
{
	assert(!(held & BIT(n)));
	if (n == fail_on) return -EIO;
	held |= BIT(n);
	order = order * 10 + n + 1;
	return 0;
}
static int regulator_disable(int n)
{
	assert(held & BIT(n));
	if (n == fail_off) return -EIO;
	held &= ~BIT(n);
	return 0;
}

enum usb_role { USB_ROLE_NONE, USB_ROLE_HOST, USB_ROLE_DEVICE };
enum { DWC3_GCTL_PRTCAP_HOST = 1, DWC3_GCTL_PRTCAP_DEVICE = 2, USB_DR_MODE_HOST = 1 };
struct dwc3 {
	bool role_switch_pm, role_pm_held;
	int role_switch_default_mode, mode;
	int *dev;
};
struct usb_role_switch { struct dwc3 *d; };
#define usb_role_switch_get_drvdata(sw) ((sw)->d)
#define dwc3_pre_set_role(d,r) do {} while (0)
#define dwc3_set_mode(d,m) ((d)->mode = (m))
static bool fail_resume;
static void pm_runtime_put_autosuspend(int *ref)
{
	assert(*ref == 1);
	--*ref;
}
static int pm_runtime_resume_and_get(int *ref)
{
	assert(!*ref);
	if (fail_resume) return -EIO;
	++*ref;
	return 0;
}

#include "usb-kernel.inc"

static void modes(void)
{
	struct regmap map = {};
	struct s2mps11_info info = {};
	struct regulator_desc desc = { 0xc0, 0 };
	struct regulator_dev r = { &info, &desc, &map, 7 };
	assert(s2mpg12_ldo_map_mode(2) == REGULATOR_MODE_INVALID);
	assert(s2mpg12_ldo_map_mode(3) == REGULATOR_MODE_NORMAL);
	assert(s2mpg12_ldo_map_mode(1) == REGULATOR_MODE_STANDBY);
	for (int i = 0; i < 256; i++) {
		for (unsigned shift = 0; shift <= 6; shift += 6) {
			desc.enable_mask = 3 << shift;
			map.values[0] = i;
			assert(!s2mpg12_ldo_set_mode(&r, REGULATOR_MODE_STANDBY));
			assert(map.values[0] == (unsigned)i);
			assert(!s2mpg12_ldo_enable(&r));
			assert(map.values[0] == ((i & ~desc.enable_mask) | BIT(shift)));
			assert(!s2mpg12_ldo_set_mode(&r, REGULATOR_MODE_NORMAL));
			assert(!s2mpg12_ldo_enable(&r));
			assert(map.values[0] == (i | desc.enable_mask));
		}
	}
	desc.enable_mask = BIT(7);
	assert(s2mpg12_ldo_set_mode(&r, REGULATOR_MODE_STANDBY) == -EINVAL);
	assert(s2mpg12_ldo_set_mode(&r, 255) == -EINVAL);
#ifdef TEST_HSI0_LDO
	r.id = S2MPG12_LDO7;
	desc.enable_mask = 3;
	info.hsi0_supply = true;
	map.values[0] = 0xb7;
	pmu_missing = true;
	assert(s2mpg12_ldo_disable(&r) == -ENODEV);
	pmu_missing = false;
	mock_pmu.values[1] = 1;
	assert(s2mpg12_ldo_disable(&r) == -EBUSY);
	assert(map.values[0] == 0xb7);
	mock_pmu.values[1] = 0;
	assert(!s2mpg12_ldo_disable(&r));
	assert(map.values[0] == 0xb4);
#endif
}
static void rails(void)
{
	struct regmap map = {};
	struct regulator_bulk_data r[6];
	struct exynos5_usbdrd_phy p = { .phys = { { &map, 0 }, { &map, 1 } }, .regulators = r };
	typeof(*p.drv_data) drv = { 6 };
	p.drv_data = &drv;
	for (int i = 0; i < 6; i++) r[i].consumer = i;
	for (int i = 0; i < 6; i++) {
		fail_on = i;
		assert(gs201_supplies_on(&p) == -EIO);
		assert(!held && !p.supply_votes);
		fail_on = -1;
		order = 0;
		assert(!gs201_supplies_on(&p));
		assert(order == 123456);
		assert(!gs201_supplies_on(&p));
		assert(order == 123456);
		map.values[i % 2] = EXYNOS4_PHY_ENABLE;
		gs201_supplies_off(&p);
		assert(held == 63 && p.supply_votes == 63);
		map.values[i % 2] = 0;
		p.phys[0].reg_pmu = NULL;
		gs201_supplies_off(&p);
		assert(held == 63 && p.supply_votes == 63);
		p.phys[0].reg_pmu = &map;
		fail_off = i;
		gs201_supplies_off(&p);
		assert(held == BIT(i) && p.supply_votes == BIT(i));
		fail_off = -1;
		assert(!gs201_supplies_on(&p));
		assert(held == 63 && p.supply_votes == 63);
		gs201_supplies_off(&p);
		assert(!held && !p.supply_votes);
	}
}
static void roles(void)
{
	/* All 3^8 sequences, including repeated detach and host to gadget. */
	for (int v = 0; v < 6561; v++) {
		int ref = 1, code = v;
		struct dwc3 d = { .dev = &ref, .role_switch_pm = true, .role_pm_held = true,
				  .mode = DWC3_GCTL_PRTCAP_DEVICE };
		struct usb_role_switch sw = { &d };
		for (int i = 0; i < 8; i++, code /= 3) {
			enum usb_role r = code % 3;
			if (!ref && r != USB_ROLE_NONE) {
				fail_resume = true;
				assert(dwc3_usb_role_switch_set(&sw, r) == -EIO);
				assert(!d.role_pm_held && !ref);
				fail_resume = false;
			}
			assert(!dwc3_usb_role_switch_set(&sw, r));
			assert(ref == (r != USB_ROLE_NONE));
			assert(d.role_pm_held == !!ref);
			assert(d.mode == (r == USB_ROLE_HOST ? DWC3_GCTL_PRTCAP_HOST :
					  DWC3_GCTL_PRTCAP_DEVICE));
		}
		dwc3_role_pm_put(&d);
		assert(!ref);
	}
	int ref = 0;
	struct dwc3 d = { .dev = &ref, .role_switch_default_mode = USB_DR_MODE_HOST };
	struct usb_role_switch sw = { &d };
	assert(!dwc3_usb_role_switch_set(&sw, USB_ROLE_NONE));
	assert(!ref && d.mode == DWC3_GCTL_PRTCAP_HOST);
}
int main(void)
{
	modes();
	rails();
	roles();
	puts("PASS: masked selectors, supply failures, isolation checks and 6561 role sequences");
}

// SPDX-License-Identifier: GPL-2.0-only
/* Experiment: switch the BO power domain off and on, after the vendor's sequence. */
#include <linux/arm-smccc.h>
#include <linux/delay.h>
#include <linux/io.h>
#include <linux/ktime.h>
#include <linux/module.h>
#include <linux/regmap.h>
#include <linux/soc/samsung/exynos-pmu.h>

#define PD_CFG 0x2880
#define PD_STAT 0x2884
#define TZPC 0x1ca10204
static const u16 cmu_regs[] = { 0x1800, 0x0600, 0x3014, 0x3018, 0x301c, 0x3020, 0x3024, 0x3028,
	0x302c, 0x3030, 0x3034, 0x3038, 0x303c, 0x3040, 0x3044, 0x0800 };
static void __iomem *cmu, *sysreg, *s2mpu;
static struct regmap *pmu;
static u32 val[ARRAY_SIZE(cmu_regs)], drcg, memclk, ctrl0;
static bool off;

static int tz(bool restore)
{
	struct arm_smccc_res res;

	arm_smccc_smc(0x82000410, restore, TZPC, 2, 0, 0, 0, 0, &res);
	pr_info("bo-pd: tz %s %ld\n", restore ? "restore" : "save", (long)res.a0);
	return res.a0 ? -EIO : 0;
}

static int sw(bool on)
{
	unsigned int v;
	int ret = regmap_update_bits(pmu, PD_CFG, BIT(0), on);

	return ret ?: regmap_read_poll_timeout(pmu, PD_STAT, v, (v & 1) == on, 10, 100000);
}

static int set_on(const char *s, const struct kernel_param *kp)
{
	ktime_t t = ktime_get();
	bool on;
	int i, ret = kstrtobool(s, &on);

	if (ret || on == !off)
		return ret;
	if (!on) {
		ctrl0 = readl(s2mpu);
		pr_info("bo-pd: s2mpu ctrl0 %#x\n", ctrl0);
		if (ctrl0)
			return -EBUSY;
		for (i = 0; i < ARRAY_SIZE(cmu_regs); i++)
			val[i] = readl(cmu + cmu_regs[i]);
		drcg = readl(sysreg + 0x104);
		memclk = readl(sysreg + 0x108);
		ret = tz(false);
		if (ret)
			return ret;
		writel(readl(cmu + 0x800) & ~BIT(24), cmu + 0x800);
		ret = sw(false);
		off = !ret;
	} else {
		int changed = 0;

		ret = sw(true);
		if (!ret)
			ret = tz(true);
		if (ret)
			return ret;
		for (i = 0; i < ARRAY_SIZE(cmu_regs); i++) {
			u32 v = readl(cmu + cmu_regs[i]);

			if (v != val[i]) {
				changed++;
				writel(val[i], cmu + cmu_regs[i]);
			}
		}
		pr_info("bo-pd: %d cmu registers lost, sysreg %#x/%#x %#x/%#x, s2mpu %#x\n", changed,
			readl(sysreg + 0x104), drcg, readl(sysreg + 0x108), memclk, readl(s2mpu));
		writel(drcg, sysreg + 0x104);
		writel(memclk, sysreg + 0x108);
		writel(ctrl0, s2mpu);
		off = false;
	}
	pr_info("bo-pd: %s %d, %lld us\n", on ? "on" : "off", ret, ktime_us_delta(ktime_get(), t));
	return ret;
}
static const struct kernel_param_ops ops = { .set = set_on, .get = param_get_bool };
module_param_cb(on, &ops, &off, 0644);

static int __init m_init(void)
{
	unsigned int v;

	pmu = exynos_get_pmu_regmap();
	if (IS_ERR(pmu))
		return PTR_ERR(pmu);
	if (regmap_read(pmu, PD_STAT, &v) || !(v & 1))
		return -ENXIO;
	cmu = ioremap(0x1ca00000, 0x4000);
	sysreg = ioremap(0x1ca20000, 0x1000);
	s2mpu = ioremap(0x1ca60000, 0x1000);
	return cmu && sysreg && s2mpu ? 0 : -ENOMEM;
}
module_init(m_init);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("BO power domain experiment");

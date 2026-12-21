#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Compile the actual charger control functions against simulated peripheral
# registers. No phone or kernel build is required. This tests state changes
# and limits, not kernel locking, workqueue timing or actual power transfer.
set -euo pipefail
export TMPDIR=${TMPDIR:-"$HOME/tmp_zfs/codex_tmp/cheetah-qi"}
mkdir -p "$TMPDIR"
B=$(mktemp -d "$TMPDIR/wcin-test.XXXXXXXX")
trap 'rm -f "$B/wcin-test-host.c" "$B/wcin-test-host"; rmdir "$B"' EXIT
cd "${1:-$(dirname "$0")/../kernel/src-7.3.8}"
S=drivers/power/supply
f=$S/max77759_charger.c
{
cat <<'C'
#include <stdio.h>
#include <stdbool.h>
#include <errno.h>
#include <assert.h>
#include <string.h>
#include <sys/types.h>
#define GENMASK(a, b) ((~0U >> (31 - (a))) & (~0U << (b)))
#define BIT(x) (1U << (x))
#define FIELD_GET(mask, v) (((v) & (mask)) >> __builtin_ctz(mask))
#define READ_ONCE(v) (v)
#define THERM_LEVELS 26
#define clamp(x,lo,hi) min(max(x,lo),hi)
#define min(a, b) ((a) < (b) ? (a) : (b))
#define max(a, b) ((a) > (b) ? (a) : (b))
#define lockdep_assert_held(x)
#define guard(x) (void)
#define scoped_guard(x, y) if (1)
#define dev_info(...)
#define dev_err(...)
#define IS_ERR(p) (!(p))
#define PTR_ERR(p) (-ENODEV)
#define POWER_SUPPLY_PROP_CURRENT_MAX 1
#define of_machine_is_compatible(s) 1
#define sysfs_streq(a, b) (!strcmp(a, b))
#define dev_get_drvdata(d) ((struct max77759_charger *)(d))
#define msecs_to_jiffies(ms) (ms)
#define time_before(x, y) ((x) < (y))
C
grep -E '^#define[[:space:]]+MAX77759_CHGR_REG_CHG_(CNFG_(00|02|04|06|10|12)|INT_(OK|CHGIN|WCIN)|DETAILS_(00|02))' include/linux/mfd/max77759.h
sed -n '/^enum max77759_chgr_mode {/,/^};/p' include/linux/mfd/max77759.h
cat <<'C'
struct device;
struct device_attribute;
static struct thermal_zone_device {
	int i;
} zone;
static struct power_supply {
	int i;
} supply;
union power_supply_propval {
	int intval;
};
static unsigned int r[256], n, fail, mode_writes, sleeps, stop_at;
static unsigned long jiffies;
static bool temp_guard = true;
static int present, scenario, skin, batt, ua, soc, cell, amps;
static bool charge, delivered;
static struct max77759_charger {
	int lock;
	void *regmap;
	bool wcin_auto, wcin_blocked, cheetah_profile;
	unsigned int wcin_droops, wcin_lost_steps;
	unsigned int cc_max_ua;
	unsigned int wcin_step, wcin_ticks, wcin_cc;
	unsigned int wcin_pi_level;
	unsigned long wcin_pi_next;
	int wcin_integral;
	bool wcin_pi_active;
	unsigned int wcin_previous_cc;
	unsigned long wcin_settle_until, wcin_resume_after;
	bool wcin_cooling;
	unsigned int wcin_absent, wcin_samples, wcin_ilim, wcin_skin_level;
	bool wcin_selected, wcin_busy, otg_stopped, bypass, guard_inhibit,
		guard_no_reading;
	unsigned int therm_level, saved_wcin_ilim, limit_end, guard_cc_ua,
		base_cc_ua, guard_fv_mv, guard_programmed_fv_mv, fv_max_mv;
	bool wcin_charging, inhibit, user_hold, limit_hold;
	enum max77759_chgr_mode mode;
} chg;
static int regmap_write_bits(void *m, int a, unsigned mask, unsigned value)
{
	if (a == MAX77759_CHGR_REG_CHG_CNFG_00) {
		assert(value == 4 || value == 0 || value == 5);
		if (value == 5) {
			assert(charge && (r[0xb9] & 15) == 4 &&
			       (r[0xbb] & 63) == 3 && (r[0xc5] & 0x60) == 0x40);
			delivered = true;
		}
		if (value == 4) {
			mode_writes++;
			assert((r[0xc5] & 0x60) == 0x40 && (r[0xc3] & 63) == 7);
		}
	}
	if (a == 0xc5 && value == 0x20 && chg.wcin_charging)
		assert((r[0xbb] & 63) == 3);
	if (a == 0xc5)
		assert(!(r[0xb9] & 15) && (value == 0x20 || value == 0x40));
	r[a] = (r[a] & ~mask) | value;
	return ++n == fail ? -EIO : 0;
}
static int regmap_read(void *m, int a, unsigned *v)
{
	*v = r[a];
	return ++n == fail ? -EIO : 0;
}
#define regmap_read_bypassed regmap_read
static struct thermal_zone_device *thermal_zone_get_zone_by_name(const char *s)
{
	return &zone;
}
static int thermal_zone_get_temp(void *z, int *v)
{
	*v = skin;
	return scenario == 9 && sleeps == stop_at ? -EIO : 0;
}
static int guard_read(int *b, int *v, int *i)
{
	*b = batt;
	*v = cell;
	*i = amps;
	return scenario == 10 && sleeps == stop_at ? -EIO : 0;
}
static struct power_supply *power_supply_get_by_name(const char *s)
{
	return scenario == 11 && sleeps == stop_at ? NULL : &supply;
}
static int power_supply_get_property(void *rx, int p,
				     union power_supply_propval *val)
{
	val->intval = p == 1 ? ua : (p == 3 ? present : soc);
	return 0;
}
static void power_supply_put(void *rx)
{
}
static int msleep_interruptible(int ms);
#define POWER_SUPPLY_PROP_CAPACITY 2
#define guard_psy "battery"
static void charger_apply_limits(struct max77759_charger *c)
{
	assert(!c->wcin_selected && !c->wcin_charging);
	r[0xbb] = 22;
}
C
echo '#define THERM_MAIN_UA(level) (4000000 - 140000 * (level))'
echo 'typedef unsigned int u32;'
cat <<'C'
#define MAX77759_IIn 0xd0
struct regmap { unsigned int dummy; };
C
sed -n '/^static int max77759_input_sample(/,/^}/p' "$f"
sed -n '/^static u32 guard_main_current(/,/^}/p' "$f"
sed -n '/^#define WCIN_ILIM_MASK/,/^static int charger_set_mode(/{ /^static int charger_set_mode(/!p; }' "$f"
sed -n '/^static int wcin_environment(/,/^static DEVICE_ATTR_WO(wcin_test)/{ /^static DEVICE_ATTR_WO(wcin_test)/!p; }' "$f"
cat <<'C'
struct work_struct {
	int unused;
};
static unsigned int prepare, delay_ms;
static int prep_ret, race;
#define POWER_SUPPLY_PROP_ONLINE 4
#define POWER_SUPPLY_PROP_PRESENT 3
static struct max77759_charger *fixture = &chg;
#define container_of(w, t, m) fixture
#define __pm_wakeup_event(ws, d) ((void)0)
#define power_supply_changed(x) ((void)0)
#define sysfs_notify(a, b, c) ((void)0)
#define queue_delayed_work(q, w, d) (delay_ms = (d))
static int power_supply_set_property(struct power_supply *rx, int p,
				     const union power_supply_propval *val)
{
	assert(p == 4 && !chg.wcin_selected);
	if (!val->intval) {
		assert(chg.wcin_blocked);
		return 0;
	}
	assert(val->intval == 1);
	prepare++;
	if (race == 1)
		r[0xb4] |= 64;
	if (race == 2)
		chg.wcin_auto = false;
	return prep_ret;
}
C
sed -n '/^static int wcin_request_rx(/,/^static ssize_t wcin_state_show(/{ /^static ssize_t wcin_state_show(/!p; }' "$f"
cat <<'C'
static int msleep_interruptible(int ms)
{
	jiffies += ms;
	sleeps++;
	if (sleeps != stop_at)
		return 0;
	switch (scenario) {
	case 1:
		r[0xb4] |= 64;
		break;
	case 2:
		skin = 47000;
		break;
	case 3:
		batt = 400;
		break;
	case 4:
		ua = 0;
		break;
	case 5:
		r[0xb7] = 0;
		break;
	case 6:
		chg.therm_level = 26;
		break;
	case 7:
		chg.guard_inhibit = true;
		break;
	case 8:
		return 1;
	case 12:
		r[0xb5] = 0;
		break;
	case 13:
		r[0xb7] = 48;
		break;
	case 14:
		assert(!wcin_stop(&chg));
		break;
	case 15:
		chg.inhibit = true;
		break;
	case 16:
		chg.limit_hold = true;
		break;
	case 17:
		chg.user_hold = true;
		break;
	case 18:
		chg.guard_cc_ua = 0;
		break;
	case 19:
		cell = 4170000;
		break;
	case 20:
		amps = 350000;
		break;
	case 21:
		soc = 80;
		break;
	case 22:
		r[0xbd] = 25;
		break;
	case 23:
		r[0xbb] = 42;
		break;
	case 24:
		chg.base_cc_ua = 150000;
		break;
	}
	return 0;
}
static void reset(void)
{
	chg = (struct max77759_charger){ 0 };
	memset(r, 0, sizeof(r));
	r[0xb4] = 32;
	r[0xb5] = 24;
	r[0xb7] = 16;
	r[0xc5] = 0xa1;
	r[0xc3] = 0x9a;
	skin = 35000;
	batt = 320;
	ua = 250000;
	r[0xbd] = 20;
	r[0xbb] = 22;
	cell = 3850000;
	amps = 0;
	soc = 55;
	chg.limit_end = 80;
	chg.guard_fv_mv = 4200;
	chg.guard_programmed_fv_mv = 4200;
	chg.fv_max_mv = 4450;
	chg.base_cc_ua = chg.guard_cc_ua = 1000000;
	delivered = false;
	scenario = fail = n = jiffies = mode_writes = sleeps = 0;
	stop_at = 1;
}
static int trial(void)
{
	int rc =
		wcin_test_store((void *)&chg, NULL, charge ? "charge" : "1", 1);
	assert(!chg.wcin_busy && !chg.wcin_selected && !chg.wcin_charging);
	if (charge)
		assert(r[0xbb] == 22);
	assert(r[0xc5] == 0xa1 && r[0xc3] == 0x9a && (r[0xbf] & 12) == 0);
	assert(!(r[0xb9] & 15));
	return rc;
}
static void tick(int count)
{
	for (int i = 0; i < count; i++) {
		delay_ms = 0;
		wcin_work_item(NULL);
		jiffies += delay_ms;
		if (chg.wcin_auto)
			assert(delay_ms);
	}
}
static void on_pad(void)
{
	reset();
	prepare = 0;
	prep_ret = race = 0;
	present = 1;
	chg.wcin_auto = true;
	charge = true;
}
static void autotest(void)
{
	on_pad();
	ua = 1000000;
	chg.cc_max_ua = 1466730;
	chg.guard_cc_ua = 4926000;
	assert(guard_main_current(&chg, chg.guard_cc_ua) == 1466730);
	chg.cheetah_profile = true;
	assert(guard_main_current(&chg, 0) == 0);
	assert(guard_main_current(&chg, 492600) == 492600);
	assert(guard_main_current(&chg, 2463000) == 2463000);
	chg.base_cc_ua = guard_main_current(&chg, chg.guard_cc_ua);
	assert(chg.base_cc_ua == 4000000);
	puts("PASS main charger profile, cold tier, inhibition and other boards");
	tick(7);
	for (int step = 1; step <= 8; step++) {
		tick(4);
		assert(chg.wcin_step == step - 1);
		tick(1);
		assert(chg.wcin_step == step && chg.wcin_ilim == 7 + 3 * step);
		assert((r[0xbb] & 63) == 3 + step * 31 / 8);
	}
	amps = 2120000;
	tick(10);
	assert(chg.wcin_charging && chg.wcin_cc == 34);
	ua = 812500;
	tick(2);
	assert(chg.wcin_step == 6 && chg.wcin_charging);
	amps = 1400000;
	tick(5);
	ua = 1000000;
	tick(140);
	assert(chg.wcin_step == 6);
	tick(25);
	assert(chg.wcin_step == 8);
	ua = 250000;
	tick(3);
	assert(chg.wcin_charging && chg.wcin_cc == 3);
	amps = 199000;
	ua = 1000000;
	tick(50);
	assert(chg.wcin_droops == 1 && chg.wcin_ilim == 7 && chg.wcin_cc == 3);
	tick(150);
	assert(chg.wcin_ilim == 31);
	ua = 250000;
	tick(2);
	ua = 1000000;
	tick(210);
	assert(chg.wcin_droops == 2 && chg.wcin_ilim == 28);
	r[0xb5] = present = 0;
	tick(3);
	assert(!chg.wcin_selected && !chg.wcin_lost_steps && !chg.wcin_droops);
	on_pad();
	ua = 1000000;
	tick(60);
	assert(chg.wcin_ilim == 31 && chg.wcin_cc == 14);
	skin = 41000;
	tick(1);
	assert(chg.wcin_ilim == 31 && chg.wcin_cc == 14);
	skin = 38000;
	tick(6);
	assert(chg.wcin_step == 8);
	amps = 1800000;
	tick(1);
	assert(chg.wcin_blocked && !chg.wcin_selected);
	on_pad();
	ua = 1000000;
	tick(40);
	r[0xc3] ^= 1;
	tick(1);
	assert(chg.wcin_blocked && !chg.wcin_selected);
	on_pad();
	ua = 1000000;
	tick(60);
	amps = 900000;
	ua = 625000;
	tick(1);
	assert(chg.wcin_step == 4);
	ua = 250000;
	tick(8);
	assert(chg.wcin_blocked && !chg.wcin_selected);
	on_pad();
	chg.cheetah_profile = true;
	cell = 4233000;
	chg.guard_fv_mv = 4300;
	chg.guard_programmed_fv_mv = 4320;
	r[0xbd] = 32;
	tick(15);
	assert(chg.wcin_charging);
	r[0xbd]++;
	tick(1);
	assert(!chg.wcin_selected && chg.wcin_blocked);
	on_pad();
	chg.cheetah_profile = true;
	cell = 4450000;
	tick(10);
	assert(!chg.wcin_selected);
	puts("PASS profiled EPP, verified CV and cell ceiling");
	puts("PASS gauge lag, persistent excess current, thermal backoff and recovery");
	puts("PASS EPP ramp, guard rounding, bounded droop recovery, thermal recovery and overcurrent");
	on_pad();
	tick(5);
	assert(!prepare && !chg.wcin_selected);
	tick(1);
	assert(prepare == 1 && chg.wcin_selected && !chg.wcin_charging);
	tick(1000);
	assert(prepare == 1 && chg.wcin_charging && delivered);
	r[0xb5] = 0;
	present = 0;
	tick(1);
	assert(!chg.wcin_selected && chg.wcin_blocked);
	tick(2);
	assert(!chg.wcin_blocked);
	r[0xb5] = 24;
	present = 1;
	tick(7);
	assert(chg.wcin_charging && prepare == 2);
	r[0xb4] |= 64;
	tick(1);
	assert(!chg.wcin_selected && !chg.wcin_blocked);
	tick(20);
	assert(prepare == 2);
	r[0xb4] = 32;
	tick(7);
	assert(chg.wcin_charging && prepare == 3);
	for (int fault = 0; fault < 9; fault++) {
		on_pad();
		tick(8);
		assert(chg.wcin_charging);
		switch (fault) {
		case 0:
			skin = 1000;
			break;
		case 1:
			batt = 400;
			break;
		case 2:
			ua = 0;
			break;
		case 3:
			cell = 4160000;
			break;
		case 4:
			amps = 320000;
			break;
		case 5:
			r[0xbb] = 20;
			break;
		case 6:
			r[0xb7] = 0;
			break;
		case 7:
			r[0xb9] = 4;
			break;
		case 8:
			fail = n + 1;
			break;
		}
		tick(1);
		assert(!chg.wcin_selected && chg.wcin_blocked);
		tick(10);
		assert(prepare == 1);
		r[0xb5] = 0;
		tick(3);
		assert(chg.wcin_blocked);
		present = 0;
		tick(2);
		assert(!chg.wcin_blocked);
	}
	on_pad();
	prep_ret = -EBUSY;
	tick(20);
	assert(chg.wcin_blocked && prepare == 1);
	on_pad();
	prep_ret = -EAGAIN;
	tick(7);
	assert(!chg.wcin_selected);
	prep_ret = 0;
	tick(2);
	assert(chg.wcin_charging);
	on_pad();
	chg.mode = MAX77759_CHGR_MODE_OTG_BOOST_ON;
	tick(8);
	assert(!prepare);
	on_pad();
	skin = 40000;
	tick(8);
	assert(chg.wcin_charging);
	on_pad();
	race = 1;
	tick(8);
	assert(!chg.wcin_selected);
	on_pad();
	race = 2;
	tick(8);
	assert(!chg.wcin_selected);
	on_pad();
	tick(9);
	soc = 80;
	tick(2);
	assert(!chg.wcin_selected);
	on_pad();
	chg.inhibit = true;
	tick(10);
	assert(!prepare);
	puts("PASS auto: startup, 1000 ticks, unplug/replug, nine faults, detach latch, USB, OTG, holds and races");
	on_pad();
	ua = 1000000;
	tick(9);
	assert(chg.wcin_charging && chg.wcin_ilim == 7);
	assert(wcin_skin_level(0, (45000 * 35 + 32000 * 65) / 100 - 650) == 0);
	ua = 1000000;
	tick(60);
	assert(chg.wcin_ilim == 31);
	skin = 41000;
	tick(1);
	assert(chg.wcin_ilim == 31);
	skin = 45000;
	tick(1);
	assert(chg.wcin_ilim == 17);
	skin = 44000;
	tick(1);
	assert(chg.wcin_ilim == 17);
	skin = 42999;
	tick(1);
	assert(chg.wcin_ilim == 31);
	skin = 35000;
	chg.therm_level = 18;
	tick(1);
	assert(chg.wcin_ilim == 18);
	chg.therm_level = 25;
	tick(1);
	assert(chg.wcin_ilim == 11);
	chg.therm_level = 0;
	skin = 47000;
	tick(2);
	assert(!chg.wcin_selected && !chg.wcin_blocked);
	skin = 45100;
	tick(8);
	assert(!chg.wcin_selected);
	skin = 38000;
	tick(9);
	assert(chg.wcin_charging && chg.wcin_ilim == 10);
	on_pad();
	ua = 1000000;
	tick(50);
	skin = 43800;
	tick(350);
	assert(chg.wcin_pi_level >= 8 && chg.wcin_ilim < 31 && chg.wcin_charging);
	skin = 32000;
	tick(1);
	assert(!chg.wcin_pi_level && chg.wcin_ilim == 31);
	puts("PASS gradual PI budget and cool reset");
	assert(wcin_skin_level(1, 36100) == 1 && !wcin_skin_level(1, 36099));
	assert(wcin_skin_level(19, 43100) == 19 && wcin_skin_level(19, 43099) == 1);
	assert(wcin_skin_level(26, 45100) == 26 && wcin_skin_level(26, 45099) == 19);
	puts("PASS skin: CP4A hysteresis, cooling overrides, off + recovery");
}
int main(void)
{
	reset();
	r[0xb9] = 5;
	r[0xb4] = 64;
	r[0xd0] = 17600;
	assert(max77759_input_sample(&chg, NULL) == -ENODATA);
	r[0xb7] = 32;
	assert(max77759_input_sample(&chg, NULL) == 2200000);
	r[0xc5] = 64;
	assert(max77759_input_sample(&chg, NULL) == -ENODATA);
	r[0xb4] = 32;
	r[0xd0] = 6250;
	r[0xb7] = 16;
	assert(max77759_input_sample(&chg, NULL) == 975000);
	fail = n + 5;
	assert(max77759_input_sample(&chg, NULL) == -EIO);
	chg.bypass = true;
	assert(max77759_input_sample(&chg, NULL) == -ENODATA);
	puts("PASS M5 ADC CHGIN and WCIN scaling, routing mismatch, fault and bypass");
	reset();
	assert(trial() == 1 && mode_writes == 1 && jiffies == 10000);
	unsigned total = n;
	for (int s = 1; s <= 14; s++) {
		reset();
		scenario = s;
		assert(trial() < 0 && sleeps == 1);
	}
	for (unsigned i = 1; i <= total; i++) {
		reset();
		fail = i;
		int rc = trial();
		assert(rc < 0 || sleeps == 50);
	}
	reset();
	chg.mode = MAX77759_CHGR_MODE_OTG_BOOST_ON;
	assert(trial() == -EBUSY && !n);
	reset();
	chg.bypass = true;
	assert(trial() == -EBUSY && !n);
	reset();
	r[0xb4] |= 64;
	assert(trial() == -EBUSY && !mode_writes);
	reset();
	ua = 0;
	assert(trial() < 0 && !n);
	printf("PASS: 10 s buck-only, 14 aborts, four entry refusals, %u transfer failure positions\n",
	       total);
	charge = true;
	reset();
	assert(trial() == 1 && delivered && jiffies == 10000);
	total = n;
	for (int s = 1; s <= 24; s++) {
		reset();
		scenario = s;
		stop_at = 2;
		assert(trial() < 0 && sleeps == 2);
	}
	for (unsigned i = 1; i <= total; i++) {
		reset();
		fail = i;
		int rc = trial();
		assert(rc < 0 || sleeps == 50);
	}
	reset();
	chg.limit_hold = true;
	assert(trial() < 0 && !delivered);
	reset();
	chg.user_hold = true;
	assert(trial() < 0 && !delivered);
	printf("PASS charge: verified CC, 24 aborts, %u transfer failure positions, hold checks\n",
	       total);
	autotest();
}
C
} >"$B/wcin-test-host.c"
cc -Wall -Werror -O2 "$B/wcin-test-host.c" -o "$B/wcin-test-host"
"$B/wcin-test-host"

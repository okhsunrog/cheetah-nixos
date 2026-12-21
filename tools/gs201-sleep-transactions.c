// SPDX-License-Identifier: GPL-2.0-only
/* Included by gs201-sleep-fixtures.c. Only the leaf devices are mocked.
 * The PMU, PMIC modes and coordinator run the code from the kernel tree.
 */
#include <stdlib.h>

#define __init
#define DEFINE_MUTEX(n) bool n
#define READ_ONCE(v) (v)
#define WRITE_ONCE(v, i) ((v) = (i))
#define module_param(...)
#define MODULE_PARM_DESC(...)
#define pr_info(...) ((void)0)
#define pr_err(...) ((void)0)
#define panic(...) abort()
#define PM_SUSPEND_MEM 3
#define CPU_PM_ENTER 0
#define NOTIFY_DONE 0
#define NOTIFY_OK 1
#define notifier_from_errno(err) (err)

struct notifier_block;
struct task_struct;
static int task, other_task;
static struct task_struct *current;
static int pm_suspend_target_state;
static u32 record[3];
static struct acpm_handle pmic;
static struct gs201_sleep_stats totals;
static bool pending, gpu_saved, eh_saved, bus_prepared;
static bool registered, board;
static unsigned int snapshot, idle_reads, restore;
static int setup_rc, gs201_core;

static bool mutex_trylock(bool *lock)
{
	if (*lock)
		return false;
	return *lock = true;
}

static void mutex_unlock(bool *lock)
{
	assert(*lock);
	*lock = false;
}

static void writel(u32 value, void *p)
{
	memcpy(p, &value, sizeof(value));
}

static bool of_machine_is_compatible(const char *compatible)
{
	assert(!strcmp(compatible, "google,gs201-cheetah"));
	return board;
}

static void register_syscore(int *core)
{
	assert(core == &gs201_core && !registered);
	registered = true;
}

static int gs201_sleep_setup(void)
{
	assert(registered);
	return setup_rc;
}

static void pm_system_wakeup(void) { pending = true; }
static bool pm_wakeup_pending(void) { return pending; }
static unsigned int smp_processor_id(void) { return 0; }
static unsigned int num_online_cpus(void) { return 1; }

enum failure {
	NONE, FIRST_STATS, FIRST_IDLE, PADS, AOC, GPU_SAVE_FAIL, GPU_OFF, EH_OFF,
	CONTEXT, BUS, SECOND_STATS, SECOND_IDLE, BUS_RETURN, RETRY_STATS,
};
static enum failure fail;

static int gs201_acpm_sleep_stats(struct acpm_handle *acpm, struct gs201_sleep_stats *out)
{
	assert(acpm == &pmic);
	snapshot++;
	if ((snapshot == 1 && fail == FIRST_STATS) || (snapshot == 2 && fail == SECOND_STATS))
		return -EIO;
	if ((snapshot == 3 || snapshot == 4) && fail == RETRY_STATS)
		return -EAGAIN;
	*out = totals;
	return 0;
}

static int gs201_acpm_check_idle(struct acpm_handle *acpm)
{
	assert(acpm == &pmic);
	idle_reads++;
	if ((idle_reads == 1 && fail == FIRST_IDLE) || (idle_reads == 2 && fail == SECOND_IDLE))
		return -EBUSY;
	return 0;
}

static int gs201_pads_check(struct gs201_sleep *s)
{
	assert(s->rails.verified == 15);
	return fail == PADS ? -EINVAL : 0;
}

static int gs201_aoc_check(struct gs201_sleep *s, u32 votes)
{
	assert(s->acpm == &pmic && votes == 3);
	return fail == AOC ? -EBUSY : 0;
}

static int gs201_gpu_save(struct gs201_sleep *s)
{
	assert(!gpu_saved && !eh_saved && s->record == record);
	gpu_saved = fail != GPU_SAVE_FAIL;
	return gpu_saved ? 0 : -EIO;
}

static int gs201_gpu_down(struct gs201_sleep *s)
{
	assert(gpu_saved && s->rails.verified == 15);
	return fail == GPU_OFF ? -EIO : 0;
}

static int gs201_eh_down(struct gs201_sleep *s)
{
	assert(gpu_saved && !eh_saved && s->rails.verified == 15);
	eh_saved = true;
	return fail == EH_OFF ? -EIO : 0;
}

static int gs201_context_save(struct gs201_sleep *s)
{
	assert(eh_saved && gpu_saved && !bus_prepared && s->wake.hint);
	return fail == CONTEXT ? -EIO : 0;
}

static int gs201_bus_prepare(struct gs201_sleep *s)
{
	assert(s->wake.hint && gpu_saved && eh_saved);
	bus_prepared = true;
	return fail == BUS ? -ETIMEDOUT : 0;
}

static int gs201_context_restore_units(struct gs201_sleep *s)
{
	assert(bus_prepared && restore == 0 && s->wake.hint);
	restore++;
	return 0;
}

static int gs201_pads_restore(struct gs201_sleep *s)
{
	assert(bus_prepared && restore == 1 && s->wake.hint);
	restore++;
	return 0;
}

static int gs201_context_exit(struct gs201_sleep *s)
{
	assert(bus_prepared && restore == 2 && s->acpm == &pmic);
	assert(!*at(&pmu, 0x860));
	restore++;
	return 0;
}

static int gs201_bus_finish(struct gs201_sleep *s)
{
	assert(s->acpm == &pmic && (restore == 0 || restore == 3));
	bus_prepared = false;
	return fail == BUS_RETURN ? -EIO : 0;
}

static int gs201_eh_up(struct gs201_sleep *s)
{
	assert(!bus_prepared && s->record == record);
	eh_saved = false;
	return 0;
}

static int gs201_gpu_up(struct gs201_sleep *s)
{
	assert(!eh_saved && gpu_saved && s->record == record);
	gpu_saved = false;
	return 0;
}

#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-parameter"
#include "transaction-code.h"
#pragma GCC diagnostic pop

static void fresh(enum failure reason)
{
	assert(!armed && !request_lock && !owner);
	assert(!gpu_saved && !eh_saved && !bus_prepared);
	faulted = pending = rehearsed = false;
	snapshot = idle_reads = restore = 0;
	fail = reason;
	current = (struct task_struct *)&task;
	pm_suspend_target_state = PM_SUSPEND_MEM;
	totals = (struct gs201_sleep_stats){ .soc_down = 70, .mif_down = 60, .mif_requests = 3 };
	setup(&soc, &pmic, 15);
	init_wake(&soc);
	soc.acpm = &pmic;
	soc.record = record;
}

static void balanced(void)
{
	assert(!armed && !request_lock && !owner);
	assert(!gpu_saved && !eh_saved && !bus_prepared);
	assert(!faulted && !last.undo && !last.rail_rc);
	for (int i = 0; i < 4; i++)
		assert(pmic.value[i] == 0x80 + 9 * i + 1);
	assert_cleanup();
}

static void test_transactions(void)
{
	/* A failed setup must preserve the last-CPU veto even without debugfs. */
	assert(gs201_sleep_init() == -ENODEV && !registered);
	board = true;
	setup_rc = -ENODEV;
	assert(gs201_sleep_init() == -ENODEV && registered);
	current = (struct task_struct *)&task;
	pm_suspend_target_state = PM_SUSPEND_MEM;
	assert(gs201_syscore_suspend(&soc) == -EPERM);
	pm_suspend_target_state = 1;
	assert(!gs201_system_prepare(NULL));
	assert(!gs201_syscore_suspend(&soc));
	gs201_syscore_resume(&soc);
	gs201_system_complete(NULL);
	assert(!armed && !owner && !request_lock);

	fresh(NONE);
	assert(gs201_begin(SLEEP_ONCE) == -EPERM);
	pmic.fault = 8;
	pmic.after_write = true;
	assert(gs201_system_prepare(NULL) < 0);
	balanced();

	/* A driver veto before syscore, e.g. active DECON. */
	fresh(NONE);
	assert(!gs201_system_prepare(NULL));
	assert(gs201_begin(SYSTEM_SLEEP) == -EBUSY);
	current = (struct task_struct *)&other_task;
	assert(gs201_syscore_suspend(&soc) == -EPERM);
	gs201_system_complete(NULL);
	assert(request_lock && owner != current);
	current = (struct task_struct *)&task;
	gs201_system_complete(NULL);
	assert(last.rc == -EAGAIN && snapshot == 0);
	balanced();

	for (int fault = FIRST_STATS; fault <= SECOND_IDLE; fault++) {
		fresh(fault);
		assert(!gs201_system_prepare(NULL));
		int rc = gs201_syscore_suspend(&soc);
		assert(rc < 0 && last.rc == rc);
		assert(!armed && !last.resumed);
		gs201_system_complete(NULL);
		assert(last.rc == rc && !last.last_cpu);
		balanced();
	}

	/* A wake or a later veto after arming must use the early exit path. */
	for (int bad_hint = 0; bad_hint < 2; bad_hint++) {
		fresh(NONE);
		assert(!gs201_system_prepare(NULL) && !gs201_syscore_suspend(&soc));
		assert(armed && last.reached == 0x701);
		if (bad_hint)
			*at(&pmu, 0x860) = 6;
		int notify = gs201_cpu_pm(NULL, CPU_PM_ENTER, NULL);
		assert(notify == (bad_hint ? -EIO : NOTIFY_OK));
		gs201_syscore_resume(&soc);
		assert(last.resumed && !last.collapsed && !restore);
		gs201_system_complete(NULL);
		assert(last.rc == -EAGAIN);
		balanced();
	}

	/* Rehearsal has an external owner, never a second rail transaction. */
	fresh(NONE);
	assert(!gs201_begin(REHEARSE) && !gs201_rails_prepare(&soc, true));
	owner = current;
	assert(!gs201_system_prepare(NULL) && !gs201_syscore_suspend(&soc));
	assert(pending && armed && last.reached == 0x700);
	assert(gs201_cpu_pm(NULL, CPU_PM_ENTER, NULL) == NOTIFY_OK);
	gs201_syscore_resume(&soc);
	gs201_system_complete(NULL);
	assert(owner == current && request_lock);
	owner = NULL;
	assert(gs201_finish(-EBUSY) == -EBUSY && rehearsed);
	balanced();

	for (int retry = 0; retry <= 1; retry++) {
		fresh(retry ? RETRY_STATS : NONE);
		assert(!gs201_system_prepare(NULL) && !gs201_syscore_suspend(&soc));
		assert(gs201_cpu_pm(NULL, CPU_PM_ENTER, NULL) == NOTIFY_OK);
		totals.soc_down++;
		totals.mif_down++;
		gs201_syscore_resume(&soc);
		gs201_syscore_resume(&soc);
		gs201_system_complete(NULL);
		gs201_system_complete(NULL);
		assert(last.collapsed && last.resumed && last.last_cpu && restore == 3);
		assert(snapshot == (retry ? 5 : 3) && !last.rc);
		balanced();
	}

	/* An unsafe undo blocks subsequent attempts, including debugfs. */
	for (int bus = 0; bus < 2; bus++) {
		fresh(bus ? BUS_RETURN : NONE);
		assert(!gs201_system_prepare(NULL) && !gs201_syscore_suspend(&soc));
		gs201_syscore_resume(&soc);
		if (!bus)
			pmic.value[2] = 0;
		gs201_system_complete(NULL);
		assert(faulted && last.rc < 0 && !request_lock && !owner);
		assert(gs201_system_prepare(NULL) == -EIO);
		assert(gs201_begin(REHEARSE) == -EIO);
	}
	puts("Coordinator setup veto, owner isolation, 11 rollback points, resume ordering and fault latching passed");
}

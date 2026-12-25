// SPDX-License-Identifier: GPL-2.0-only
/*
 * The hypervisor's watchdog in the way of Samsung's driver (gh_virt_wdt and
 * qcom_wdt_core): the bark time and the bite time in two calls, 11 and 14
 * seconds, then on, then one pet. It never pets again, prints the state each
 * second and switches the watchdog off after `seconds`, or when it unloads. So
 * the tablet either restarts at the bite or goes on as before.
 *
 * Nothing else may use the watchdog meanwhile (/dev/watchdog closed).
 */
#include <linux/arm-smccc.h>
#include <linux/kthread.h>
#include <linux/delay.h>
#include <linux/module.h>

#define WDT_CALL(n) ARM_SMCCC_CALL_VAL(ARM_SMCCC_FAST_CALL, ARM_SMCCC_SMC_32, \
				       ARM_SMCCC_OWNER_VENDOR_HYP, n)
#define WDT_CONTROL	WDT_CALL(0x0005)
#define WDT_STATUS	WDT_CALL(0x0006)
#define WDT_PET		WDT_CALL(0x0007)
#define WDT_SET_TIME	WDT_CALL(0x0008)
#define WDT_NO_CHANGE	0xffff

static int bark = 11000;
module_param(bark, int, 0444);
static int bite = 14000;
module_param(bite, int, 0444);
static int seconds = 10;
module_param(seconds, int, 0444);
MODULE_PARM_DESC(seconds, "Off after so many seconds (10). More than bite/1000: the tablet must restart");
static bool busy = true;
module_param(busy, bool, 0444);
MODULE_PARM_DESC(busy, "Keep one CPU awake (yes)");

static struct task_struct *task;

static long call(u32 id, u32 a, u32 b)
{
	struct arm_smccc_res res;

	arm_smccc_1_1_smc(id, a, b, &res);
	return (int)res.a0;
}

static void show(int second)
{
	struct arm_smccc_res res;

	arm_smccc_1_1_smc(WDT_STATUS, 0, 0, &res);
	pr_info("%d s: call %d, on %lu, bark over %lu, last pet %lu ms ago\n", second,
		(int)res.a0, res.a1 & 1, (res.a1 >> 31) & 1, res.a2 & 0xffffffff);
}

static int run(void *unused)
{
	int second;
	long time[2], on, pet;

	time[0] = call(WDT_SET_TIME, bark, WDT_NO_CHANGE);
	time[1] = call(WDT_SET_TIME, WDT_NO_CHANGE, bite);
	on = call(WDT_CONTROL, 3, 0);
	pet = call(WDT_PET, 0, 0);
	pr_info("bark %d ms: %ld, bite %d ms: %ld, on: %ld, pet: %ld (0 is good)\n",
		bark, time[0], bite, time[1], on, pet);
	for (second = 0; second < seconds && !kthread_should_stop(); second++) {
		unsigned long end = jiffies + HZ;

		show(second);
		while (time_before(jiffies, end) && !kthread_should_stop()) {
			if (busy) {
				udelay(100);
				cond_resched();
			} else {
				msleep(50);
			}
		}
	}
	show(second);
	pr_info("off: %ld. The tablet did not restart\n", call(WDT_CONTROL, 2, 0));
	while (!kthread_should_stop()) {
		set_current_state(TASK_INTERRUPTIBLE);
		if (!kthread_should_stop())
			schedule();
		__set_current_state(TASK_RUNNING);
	}
	return 0;
}

static int __init gunyah_wdt_raw_init(void)
{
	if (call(WDT_STATUS, 0, 0))
		return -ENODEV;
	task = kthread_run(run, NULL, "gunyah_wdt_raw");
	return PTR_ERR_OR_ZERO(task);
}

static void __exit gunyah_wdt_raw_exit(void)
{
	kthread_stop(task);
	call(WDT_CONTROL, 2, 0);
}

module_init(gunyah_wdt_raw_init);
module_exit(gunyah_wdt_raw_exit);
MODULE_DESCRIPTION("One run of the Gunyah watchdog with Samsung's values");
MODULE_LICENSE("GPL");

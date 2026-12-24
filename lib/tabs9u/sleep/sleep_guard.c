// SPDX-License-Identifier: GPL-2.0-only
/*
 * A way back from a suspend or a resume that hangs, for sleep tests.
 *
 * When a suspend begins, two timers on two CPUs start. When it is not over after
 * `seconds`, they restart the tablet. The time stands still while the tablet
 * really sleeps, so only the ways down and up count. A sleep without an end is not
 * covered, and neither is a stop of all CPUs.
 *
 * At each emergency restart (this one, SysRq b, a panic) the end of the kernel log
 * goes to the last 128 KiB of Samsung's sec-debug-pool, which keeps its contents in
 * a warm restart. After it, load this module again: the log of the restart before
 * is in /sys/kernel/debug/sleep_guard/last.
 */
#include <linux/debugfs.h>
#include <linux/io.h>
#include <linux/kmsg_dump.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/of_reserved_mem.h>
#include <linux/reboot.h>
#include <linux/sizes.h>
#include <linux/suspend.h>
#include <linux/timer.h>
#include <linux/vmalloc.h>

#define POOL		"/reserved-memory/sec-debug-pool@880100000"
#define POOL_UPSTREAM	"/reserved-memory/sec-debug-pool-region@880100000"
#define KEEP		SZ_128K
#define MAGIC		0x53394c53	/* SL9S */

static int seconds = 45;
module_param(seconds, int, 0644);
MODULE_PARM_DESC(seconds, "Longest way down and up, without the sleep (45)");
static bool saves;
module_param(saves, bool, 0444);
MODULE_PARM_DESC(saves, "The log of an emergency restart is kept");

struct kept_log {
	u32 magic;
	u32 length;
	char text[KEEP - 2 * sizeof(u32)];
};

static struct kept_log *kept;		/* In the pool, not cached */
static struct debugfs_blob_wrapper last;
static struct dentry *folder;
static struct timer_list timers[2];
static bool dumping;

static void dump(struct kmsg_dumper *dumper, struct kmsg_dump_detail *detail)
{
	struct kmsg_dump_iter iter;
	size_t length = 0;

	if (xchg(&dumping, true))
		return;
	kept->magic = 0;
	kmsg_dump_rewind(&iter);
	kmsg_dump_get_buffer(&iter, true, kept->text, sizeof(kept->text), &length);
	kept->length = length;
	wmb();	/* The text is complete before the magic says so */
	kept->magic = MAGIC;
	mb();
}

static struct kmsg_dumper dumper = { .dump = dump, .max_reason = KMSG_DUMP_EMERG };

static void too_long(struct timer_list *timer)
{
	pr_emerg("suspend or resume is not over after %d seconds. Restarting\n", seconds);
	emergency_restart();
}

static int event(struct notifier_block *block, unsigned long action, void *data)
{
	int i, cpu = 0;

	switch (action) {
	case PM_SUSPEND_PREPARE:
		pr_info("armed, %d seconds\n", seconds);
		for (i = 0; i < ARRAY_SIZE(timers); i++) {
			timers[i].expires = jiffies + (seconds + i) * HZ;
			add_timer_on(&timers[i], cpu);
			cpu = cpumask_last(cpu_online_mask);
		}
		break;
	case PM_POST_SUSPEND:
		for (i = 0; i < ARRAY_SIZE(timers); i++)
			timer_delete_sync(&timers[i]);
		pr_info("disarmed\n");
		break;
	}
	return NOTIFY_OK;
}

/* The first notifier, so that the others are watched when a suspend begins */
static struct notifier_block block = { .notifier_call = event, .priority = INT_MAX };

static void find_pool(void)
{
	struct device_node *node = of_find_node_by_path(POOL);
	struct reserved_mem *pool;

	if (!node)
		node = of_find_node_by_path(POOL_UPSTREAM);
	pool = node ? of_reserved_mem_lookup(node) : NULL;
	of_node_put(node);
	if (!pool || pool->size < KEEP)
		return;
	kept = memremap(pool->base + pool->size - KEEP, KEEP, MEMREMAP_WC);
	if (!kept)
		return;
	if (kept->magic == MAGIC && kept->length <= sizeof(kept->text)) {
		last.data = vmalloc(kept->length + 1);
		if (last.data) {
			memcpy(last.data, kept->text, kept->length);
			last.size = kept->length;
			folder = debugfs_create_dir("sleep_guard", NULL);
			debugfs_create_blob("last", 0400, folder, &last);
			pr_info("found the log of the last emergency restart, %zu bytes\n", (size_t)last.size);
		}
	}
	saves = !kmsg_dump_register(&dumper);
}

static int __init sleep_guard_init(void)
{
	int ret;

	timer_setup(&timers[0], too_long, TIMER_PINNED);
	timer_setup(&timers[1], too_long, TIMER_PINNED);
	find_pool();
	ret = register_pm_notifier(&block);
	if (ret && saves)
		kmsg_dump_unregister(&dumper);
	return ret;
}

static void __exit sleep_guard_exit(void)
{
	int i;

	unregister_pm_notifier(&block);
	for (i = 0; i < ARRAY_SIZE(timers); i++)
		timer_delete_sync(&timers[i]);
	if (saves)
		kmsg_dump_unregister(&dumper);
	debugfs_remove(folder);
	vfree(last.data);
	if (kept)
		memunmap(kept);
}

module_init(sleep_guard_init);
module_exit(sleep_guard_exit);
MODULE_DESCRIPTION("Restart when a suspend or resume hangs, and keep the kernel log");
MODULE_LICENSE("GPL");

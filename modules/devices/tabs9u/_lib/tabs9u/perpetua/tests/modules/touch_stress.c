// SPDX-License-Identifier: GPL-2.0-only
/*
 * Repeat the bus traffic of the touchscreen driver without a finger.
 *
 * For each touch event goodix_berlin reads 26 bytes at the touch data address
 * and then writes a zero to the status byte there. This module does the same
 * transfers on the same adapter to the same chip, and counts what fails. The
 * driver stays bound: the adapter takes one transfer at a time.
 *
 * It changes nothing in the controller. It writes the zero only when the status
 * byte that it has just read is zero already, and it writes nowhere else.
 *
 * Results: /sys/module/touch_stress/parameters and the kernel log.
 */
#include <linux/delay.h>
#include <linux/i2c.h>
#include <linux/kthread.h>
#include <linux/ktime.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/slab.h>
#include <linux/unaligned.h>

#define VERSION_ADDR	0x10014	/* GOODIX_BERLIN_FW_VERSION_INFO_ADDR_D */
#define INFO_ADDR	0x10070	/* GOODIX_BERLIN_IC_INFO_ADDR_D */
#define INFO_MAX	1024
#define CHUNK		32
#define EVENT_LEN	26	/* Header 8, one contact 16, checksum 2 */
#define OTHER_MAX	20

static int iterations = 20000;
module_param(iterations, int, 0444);
MODULE_PARM_DESC(iterations, "Rounds of read and write (20000)");
static int gap_us = -1;
module_param(gap_us, int, 0444);
MODULE_PARM_DESC(gap_us, "Pause after each round. -1: in turn 0, 1000 and 4000 for 500 rounds each");
static int idle_ms = 400;
module_param(idle_ms, int, 0444);
MODULE_PARM_DESC(idle_ms, "Pause after each 500 rounds, so that the controller suspends (it does after 250)");
static int max_timeouts = 25;
module_param(max_timeouts, int, 0444);
MODULE_PARM_DESC(max_timeouts, "Stop after so many timeouts; each one takes a second");

static int done, reads, writes, read_timeouts, write_timeouts, other_errors, mismatches, touched;
static bool finished;
module_param(done, int, 0444);
module_param(reads, int, 0444);
module_param(writes, int, 0444);
module_param(read_timeouts, int, 0444);
module_param(write_timeouts, int, 0444);
module_param(other_errors, int, 0444);
module_param(mismatches, int, 0444);
module_param(touched, int, 0444);
module_param(finished, bool, 0444);

static struct i2c_client *client;
static struct task_struct *task;

static int chip_read(u32 addr, u8 *data, u16 len)
{
	__be32 *reg __free(kfree) = kmalloc(sizeof(*reg), GFP_KERNEL);
	struct i2c_msg msgs[2] = {
		{ .addr = client->addr, .len = sizeof(*reg) },
		{ .addr = client->addr, .flags = I2C_M_RD, .len = len, .buf = data },
	};
	int ret;

	if (!reg)
		return -ENOMEM;
	*reg = cpu_to_be32(addr);
	msgs[0].buf = (u8 *)reg;
	ret = i2c_transfer(client->adapter, msgs, 2);
	return ret == 2 ? 0 : ret < 0 ? ret : -EIO;
}

/* The driver's regmap_write(touch_data_addr, 0) */
static int chip_clear_status(u32 addr)
{
	u8 *data __free(kfree) = kzalloc(5, GFP_KERNEL);
	struct i2c_msg msg = { .addr = client->addr, .len = 5, .buf = data };
	int ret;

	if (!data)
		return -ENOMEM;
	put_unaligned_be32(addr, data);
	ret = i2c_transfer(client->adapter, &msg, 1);
	return ret == 1 ? 0 : ret < 0 ? ret : -EIO;
}

/* The touch data address, as goodix_berlin_parse_ic_info() finds it. */
static u32 find_touch_data(void)
{
	u8 *info __free(kfree) = kzalloc(INFO_MAX, GFP_KERNEL);
	u16 length, sum = 0;
	u32 addr;
	int i, at;

	if (!info || chip_read(INFO_ADDR, info, 2))
		return 0;
	length = get_unaligned_le16(info);
	if (length < 64 || length >= INFO_MAX)
		return 0;
	for (i = 0; i < length; i += CHUNK)
		if (chip_read(INFO_ADDR + i, info + i, min(CHUNK, length - i)))
			return 0;
	for (i = 0; i < length - 2; i++)
		sum += info[i];
	if (sum != get_unaligned_le16(info + length - 2))
		return 0;

	at = 2 + 16 + 10 + 4;	/* Length, version, feature, four counts */
	for (i = 0; i < 5; i++) {	/* Five lists of 16-bit values */
		if (at >= length)
			return 0;
		at += 1 + 2 * info[at];
	}
	at += 44;	/* touch_data_addr in struct goodix_berlin_ic_info_misc */
	if (at + 6 > length)
		return 0;
	addr = get_unaligned_le32(info + at);
	/* The length of the header follows it and is always 8 here. */
	return get_unaligned_le16(info + at + 4) == 8 ? addr : 0;
}

static void count(int error, int *timeouts, const char *what, ktime_t start)
{
	if (error == -ETIMEDOUT)
		(*timeouts)++;
	else
		other_errors++;
	pr_info("round %d: %s failed: %d after %lld ms\n", done, what, error,
		ktime_ms_delta(ktime_get(), start));
}

static int stress(void *unused)
{
	static const int gaps[] = { 0, 1000, 4000 };
	u8 *event __free(kfree) = kmalloc(EVENT_LEN, GFP_KERNEL);
	u8 *version __free(kfree) = kmalloc(EVENT_LEN, GFP_KERNEL);
	u32 addr = find_touch_data();
	ktime_t begin = ktime_get(), start;
	int error, gap;

	if (!event || !version || !addr || chip_read(VERSION_ADDR, version, EVENT_LEN)) {
		pr_err("no answer from the controller. Is the screen on?\n");
		other_errors++;
		goto out;
	}
	pr_info("touch data at 0x%x, %d rounds\n", addr, iterations);

	while (done < iterations && !kthread_should_stop() &&
	       read_timeouts + write_timeouts < max_timeouts && other_errors < OTHER_MAX) {
		start = ktime_get();
		error = chip_read(addr, event, EVENT_LEN);
		reads++;
		if (error) {
			count(error, &read_timeouts, "read", start);
		} else if (event[0]) {
			touched++;	/* A real event: the driver clears it. */
		} else {
			start = ktime_get();
			error = chip_clear_status(addr);
			writes++;
			if (error)
				count(error, &write_timeouts, "write", start);
		}
		/* Constant data: a transfer that ends too early shows here. */
		if (done % 8 == 7) {
			start = ktime_get();
			memset(event, 0x5a, EVENT_LEN);
			error = chip_read(VERSION_ADDR, event, EVENT_LEN);
			reads++;
			if (error)
				count(error, &read_timeouts, "read", start);
			else if (memcmp(event, version, EVENT_LEN))
				mismatches++;
		}
		done++;
		gap = gap_us >= 0 ? gap_us : gaps[done / 500 % ARRAY_SIZE(gaps)];
		if (gap)
			usleep_range(gap, gap + gap / 8 + 1);
		else
			cond_resched();
		if (idle_ms && done % 500 == 0)
			msleep(idle_ms);
	}
out:
	pr_info("%s: %d rounds in %lld s, %d reads, %d writes, timeouts: %d in reads, %d in writes, other errors %d, wrong data %d, real touches %d\n",
		read_timeouts + write_timeouts + other_errors + mismatches ? "FAULT" :
		done == iterations ? "CLEAN" : "STOPPED",
		done, ktime_ms_delta(ktime_get(), begin) / 1000, reads, writes,
		read_timeouts, write_timeouts, other_errors, mismatches, touched);
	WRITE_ONCE(finished, true);
	while (!kthread_should_stop()) {
		set_current_state(TASK_INTERRUPTIBLE);
		if (!kthread_should_stop())
			schedule();
		__set_current_state(TASK_RUNNING);
	}
	return 0;
}

static int __init touch_stress_init(void)
{
	struct device_node *np = of_find_compatible_node(NULL, NULL, "goodix,gt9916");

	client = of_find_i2c_device_by_node(np);
	of_node_put(np);
	if (!client)
		return -ENODEV;
	task = kthread_run(stress, NULL, "touch_stress");
	if (IS_ERR(task)) {
		put_device(&client->dev);
		return PTR_ERR(task);
	}
	return 0;
}

static void __exit touch_stress_exit(void)
{
	kthread_stop(task);
	put_device(&client->dev);
}

module_init(touch_stress_init);
module_exit(touch_stress_exit);
MODULE_DESCRIPTION("Bus traffic of the Goodix touchscreen driver without a finger");
MODULE_LICENSE("GPL");

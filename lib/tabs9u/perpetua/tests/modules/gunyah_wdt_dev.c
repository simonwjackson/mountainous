// SPDX-License-Identifier: GPL-2.0-only
/*
 * The device for gunyah_wdt on a kernel without patches/0012. It prints the
 * UUID of the hypervisor and the state of the watchdog, and then adds the
 * device, unless the kernel has it already. It starts nothing.
 */
#include <linux/arm-smccc.h>
#include <linux/module.h>
#include <linux/platform_device.h>

#define WDT_STATUS ARM_SMCCC_CALL_VAL(ARM_SMCCC_FAST_CALL, ARM_SMCCC_SMC_32, \
				      ARM_SMCCC_OWNER_VENDOR_HYP, 0x0006)

static struct platform_device *device;

static int __init gunyah_wdt_dev_init(void)
{
	struct arm_smccc_res uid, state;
	struct device *old;

	arm_smccc_1_1_smc(ARM_SMCCC_VENDOR_HYP_CALL_UID_FUNC_ID, &uid);
	arm_smccc_1_1_smc(WDT_STATUS, 0, 0, &state);
	pr_info("hypervisor %08lx %08lx %08lx %08lx, watchdog status %ld: %lx, last ping %lu ms ago\n",
		uid.a0 & 0xffffffff, uid.a1 & 0xffffffff, uid.a2 & 0xffffffff, uid.a3 & 0xffffffff,
		(long)(int)state.a0, state.a1, state.a2);
	if ((int)state.a0)
		return -ENODEV;

	old = bus_find_device_by_name(&platform_bus_type, NULL, "gunyah-wdt");
	if (old) {
		put_device(old);
		pr_info("the kernel has the device already\n");
		return 0;
	}
	device = platform_device_register_simple("gunyah-wdt", -1, NULL, 0);
	return PTR_ERR_OR_ZERO(device);
}

static void __exit gunyah_wdt_dev_exit(void)
{
	platform_device_unregister(device);
}

module_init(gunyah_wdt_dev_init);
module_exit(gunyah_wdt_dev_exit);
MODULE_DESCRIPTION("Device for the watchdog of the Gunyah hypervisor");
MODULE_LICENSE("GPL");

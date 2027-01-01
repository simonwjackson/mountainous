// SPDX-License-Identifier: GPL-2.0-only
/*
 * Turn on PM8150L L8, 1.8 V, until the next restart. Samsung's kernel does this
 * before it starts the sensor DSP ("sensor_vdd" of qcom,ssc@5c00000). For a trial
 * only; light-supply.dts does it for good. No exit: other sensors may use the rail.
 */
#include <linux/err.h>
#include <linux/module.h>
#include <linux/regulator/consumer.h>

static int __init tabs6_sensor_rail_init(void)
{
	/* No device and no supply map: the regulator's own name finds it. */
	struct regulator *rail = regulator_get_optional(NULL, "ldo8");
	int ret, uV;

	if (IS_ERR(rail))
		return PTR_ERR(rail);

	uV = regulator_get_voltage(rail);
	if (uV != 1800000) {
		pr_err("tabs6_sensor_rail: %d uV, not the 1.8 V rail\n", uV);
		regulator_put(rail);
		return -ENODEV;
	}

	ret = regulator_enable(rail);
	if (ret) {
		regulator_put(rail);
		return ret;
	}

	pr_info("tabs6_sensor_rail: L8C is on at %d uV\n", uV);
	return 0;
}
module_init(tabs6_sensor_rail_init);

MODULE_DESCRIPTION("Trial: the sensor supply of the Galaxy Tab S6");
MODULE_LICENSE("GPL");

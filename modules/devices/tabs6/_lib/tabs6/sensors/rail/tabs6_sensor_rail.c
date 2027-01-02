// SPDX-License-Identifier: GPL-2.0-only
/*
 * Turn on the two supplies that Samsung's kernel keeps on for the sensors, until the
 * next restart: PM8150 L13 (the light sensor, inferred) and PM8150L L8 ("sensor_vdd"
 * of qcom,ssc@5c00000). For a trial only; light-supply.dts does it for good. At the
 * voltage of the installed device tree, 2.704 and 1.8 V; Samsung's are 2.8 and 1.8 V.
 * No exit: other sensors may use them.
 */
#include <linux/err.h>
#include <linux/module.h>
#include <linux/regulator/consumer.h>

static int __init tabs6_sensor_rail_on(const char *name, int min_uV, int max_uV)
{
	/* No device and no supply map: the regulator's own name finds it. */
	struct regulator *rail = regulator_get_optional(NULL, name);
	int ret, uV;

	if (IS_ERR(rail))
		return PTR_ERR(rail);

	uV = regulator_get_voltage(rail);
	if (uV < min_uV || uV > max_uV) {
		pr_err("tabs6_sensor_rail: %s is for %d uV\n", name, uV);
		regulator_put(rail);
		return -ENODEV;
	}

	ret = regulator_enable(rail);
	if (ret) {
		regulator_put(rail);
		return ret;
	}

	/* What Linux asked of the power controller, not a measurement. */
	pr_info("tabs6_sensor_rail: %s on, %d uV\n", name, uV);
	return 0;
}

static int __init tabs6_sensor_rail_init(void)
{
	int ret;

	/* One that fails must not take the module away: the other stays on. */
	ret = tabs6_sensor_rail_on("ldo13", 2704000, 2900000);
	if (ret)
		pr_err("tabs6_sensor_rail: ldo13 failed: %d\n", ret);
	ret = tabs6_sensor_rail_on("ldo8", 1800000, 1800000);
	if (ret)
		pr_err("tabs6_sensor_rail: ldo8 failed: %d\n", ret);
	return 0;
}
module_init(tabs6_sensor_rail_init);

MODULE_DESCRIPTION("Trial: the sensor supplies of the Galaxy Tab S6");
MODULE_LICENSE("GPL");

/* SPDX-License-Identifier: GPL-2.0 */
#ifndef BATTERY_CYCLES_H
#define BATTERY_CYCLES_H

/* How often the battery of this one tablet was charged. Stock picks the full
 * voltage by that number alone: battery->batt_cycle, sec_battery.c:2904, set at
 * sec_battery_sysfs.c:2706, which also puts it into cisd_data as its eighth
 * number (CISD_DATA_CYCLE, sec_cisd.h:39).
 */
/* That eighth number in sec_efs of Simon's SM-T860, last written 2026-09-25. Its
 * batt_discharge_level of 2409 fits: percent, so 24 times 100.
 */
#define BATTERY_CYCLES_STOCK	24
/* Nobody counted from then to 2027-01-01. One a day is a guess to the safe side. */
#define BATTERY_CYCLES_GAP	98
/* From there this program counts what goes into the battery. */
#define BATTERY_MAH		7040	/* battery,battery_full_capacity */
#define BATTERY_SAVE_MAH	70	/* one percent */

/* Below 0: unknown, which charges it as an old one. */
static inline int battery_cycles(long charged_mah)
{
	if (charged_mah < 0)
		return -1;
	return BATTERY_CYCLES_STOCK + BATTERY_CYCLES_GAP + charged_mah / BATTERY_MAH;
}
#endif

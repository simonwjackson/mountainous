// SPDX-License-Identifier: GPL-2.0-only
/*
 * tcpm.c, sm5714_usbpd.c and sm5440_direct.c with a fake SM5714, a fake SM5440
 * and a fake 60 W charger with PPS and without VDMs. The registers behave as
 * Samsung's driver describes them, the times are those of a log of 2026-12-25.
 */
#include <linux/delay.h>
#include <linux/i2c.h>
#include <linux/interrupt.h>
#include <linux/irq.h>
#include <linux/module.h>
#include <linux/power_supply.h>
#include <linux/property.h>
#include <linux/reboot.h>
#include <linux/usb/pd.h>
#include <linux/usb/typec.h>
#include <linux/unaligned.h>
#include <linux/workqueue.h>

#define INT(n)		(0x00 + (n))
#define STATUS1		0x0b
#define CC_STATUS	0x28
#define PD_CNTL1	0x38
#define PD_CNTL4	0x3b
#define PD_STATE3	0xd8
#define PACK_MV		3850

enum answer { NONE, NOT_SUPP, ACCEPT, REJECT, SOFT_ACCEPT };

static DEFINE_MUTEX(em);
static struct workqueue_struct *wq;
static u8 pd[256], dc[256];
static int irq;
/* The charger */
static bool plugged, dead, refuse, contracted, pps, want_pps;
static int vbus_mv, mv, ma, want_mv, want_ma, caps_left;
static u8 msgid;
static enum answer answer;
static __le16 tx_header;
static u32 tx_payload;
/* What happened */
static int questions, dropped, refused, too_much, pps_starts, hard_resets;

static const u32 caps[] = {
	PDO_FIXED(5000, 3000, PDO_FIXED_EXTPOWER), PDO_FIXED(9000, 3000, 0),
	PDO_FIXED(12000, 3000, 0), PDO_FIXED(15000, 3000, 0), PDO_FIXED(20000, 3000, 0),
	PDO_PPS_APDO(4000, 11000, 3000), PDO_PPS_APDO(4000, 21000, 3000),
};

static void tx_fn(struct work_struct *w), answer_fn(struct work_struct *w);
static void ready_fn(struct work_struct *w), caps_fn(struct work_struct *w);
static void off_fn(struct work_struct *w), on_fn(struct work_struct *w);
static void alive_fn(struct work_struct *w), late_fn(struct work_struct *w);
static DECLARE_DELAYED_WORK(tx_work, tx_fn);
static DECLARE_DELAYED_WORK(answer_work, answer_fn);
static DECLARE_DELAYED_WORK(ready_work, ready_fn);
static DECLARE_DELAYED_WORK(caps_work, caps_fn);
static DECLARE_DELAYED_WORK(off_work, off_fn);
static DECLARE_DELAYED_WORK(on_work, on_fn);
static DECLARE_DELAYED_WORK(alive_work, alive_fn);
static DECLARE_DELAYED_WORK(late_work, late_fn);

static void at(struct delayed_work *w, int ms)
{
	mod_delayed_work(wq, w, msecs_to_jiffies(ms));
}
static void raise(int n, u8 bit)
{
	pd[INT(n)] |= bit;
	generic_handle_irq_safe(irq);
}
static bool deaf(void) { return pd[PD_STATE3] & 0x06; }

/* A message of the charger. False when the chip does not take it. */
static bool say(u8 type, const u32 *data, int cnt)
{
	u16 header = type | BIT(5) | PD_REV30 << 6 | BIT(8) | msgid << 9 | cnt << 12;
	int i;

	if (deaf() || pd[PD_CNTL1] != 0x08)
		return false;
	put_unaligned_le16(header, &pd[0x42]);
	for (i = 0; i < cnt; i++)
		put_unaligned_le32(data[i], &pd[0x44 + 4 * i]);
	pd[0x41] = 0;
	msgid = (msgid + 1) & 7;
	raise(4, BIT(0));
	return true;
}
static void end_contract(void)
{
	contracted = pps = false;
	msgid = 0;
	answer = NONE;
	cancel_delayed_work(&answer_work);
	cancel_delayed_work(&ready_work);
	cancel_delayed_work(&caps_work);
	cancel_delayed_work(&late_work);
}
static void hard_reset(void)
{
	end_contract();
	at(&off_work, 36);
}
static void heard(void)
{
	u8 type = pd_header_type_le(tx_header);

	if (pd_header_cnt_le(tx_header) && type == PD_DATA_VENDOR_DEF) {
		questions++;
		answer = NOT_SUPP;
		at(&answer_work, 4);
	} else if (pd_header_cnt_le(tx_header) && type == PD_DATA_REQUEST) {
		int index = tx_payload >> RDO_OBJ_POS_SHIFT & RDO_OBJ_POS_MASK;

		cancel_delayed_work(&caps_work);
		if (answer == NOT_SUPP) {
			dropped++;
			return;
		}
		want_pps = index > 5;
		if (want_pps) {
			want_mv = (tx_payload >> RDO_PROG_VOLT_SHIFT & RDO_PROG_VOLT_MASK) * 20;
			want_ma = (tx_payload & RDO_PROG_CURR_MASK) * 50;
		} else {
			want_mv = (caps[index - 1] >> PDO_FIXED_VOLT_SHIFT & PDO_VOLT_MASK) * 50;
			want_ma = 3000;
			cancel_delayed_work(&late_work);
		}
		answer = ACCEPT;
		if (want_pps && want_ma > 3000) {
			too_much++;
			answer = REJECT;
		} else if (want_pps && refuse) {
			refused++;
			answer = REJECT;
		}
		if (want_pps && answer == ACCEPT)
			at(&late_work, 14000);
		at(&answer_work, 5);
	} else if (!pd_header_cnt_le(tx_header) && type == PD_CTRL_GET_SOURCE_CAP) {
		caps_left = 50;
		at(&caps_work, 5);
	} else if (!pd_header_cnt_le(tx_header) && type == PD_CTRL_SOFT_RESET) {
		msgid = 0;
		answer = SOFT_ACCEPT;
		at(&answer_work, 5);
	}
}
static void tx_fn(struct work_struct *w)
{
	mutex_lock(&em);
	if (deaf() || !plugged || dead) {
		raise(4, BIT(2));
	} else {
		raise(4, BIT(1));
		heard();
	}
	mutex_unlock(&em);
}
static void answer_fn(struct work_struct *w)
{
	enum answer a;

	mutex_lock(&em);
	a = answer;
	answer = NONE;
	if (a == NOT_SUPP) {
		say(PD_CTRL_NOT_SUPP, NULL, 0);
	} else if (a == REJECT) {
		say(PD_CTRL_REJECT, NULL, 0);
	} else if (a == ACCEPT) {
		say(PD_CTRL_ACCEPT, NULL, 0);
		at(&ready_work, want_pps ? 130 : 35);
	} else if (a == SOFT_ACCEPT) {
		say(PD_CTRL_ACCEPT, NULL, 0);
		at(&caps_work, 20);
	}
	mutex_unlock(&em);
}
static void ready_fn(struct work_struct *w)
{
	mutex_lock(&em);
	if (want_pps && !pps)
		pps_starts++;
	contracted = true;
	pps = want_pps;
	vbus_mv = mv = want_mv;
	ma = want_ma;
	say(PD_CTRL_PS_RDY, NULL, 0);
	mutex_unlock(&em);
}
static void caps_fn(struct work_struct *w)
{
	mutex_lock(&em);
	if (plugged && !dead && !contracted && caps_left-- > 0) {
		if (!say(PD_DATA_SOURCE_CAP, caps, ARRAY_SIZE(caps)))
			msgid = 0;
		at(&caps_work, 150);
	}
	mutex_unlock(&em);
}
/* PPS without a request for 14 s: the charger gives up with a hard reset. */
static void late_fn(struct work_struct *w)
{
	mutex_lock(&em);
	pr_info("the charger misses the PPS refresh\n");
	hard_resets++;
	pd[PD_STATE3] = 0x06;
	raise(4, BIT(5));
	hard_reset();
	mutex_unlock(&em);
}
static void off_fn(struct work_struct *w)
{
	mutex_lock(&em);
	vbus_mv = 0;
	pd[STATUS1] = 0;
	raise(2, BIT(5));
	at(&on_work, 840);
	mutex_unlock(&em);
}
static void on_fn(struct work_struct *w)
{
	mutex_lock(&em);
	vbus_mv = 5000;
	pd[STATUS1] = BIT(0);
	raise(1, BIT(0));
	caps_left = 50;
	at(&caps_work, 150);
	mutex_unlock(&em);
}
static void alive_fn(struct work_struct *w)
{
	mutex_lock(&em);
	dead = false;
	caps_left = 50;
	at(&caps_work, 1);
	mutex_unlock(&em);
}
static void plug(void)
{
	mutex_lock(&em);
	plugged = true;
	vbus_mv = 5000;
	pd[CC_STATUS] = 0x31;
	pd[STATUS1] = BIT(0);
	raise(1, BIT(0) | BIT(3));
	caps_left = 50;
	at(&caps_work, 300);
	mutex_unlock(&em);
}
static void unplug(void)
{
	mutex_lock(&em);
	plugged = false;
	end_contract();
	cancel_delayed_work(&off_work);
	cancel_delayed_work(&on_work);
	vbus_mv = 0;
	pd[CC_STATUS] = 0;
	pd[STATUS1] = 0;
	/* Not known of the real chip. In favour of a driver that forgets it. */
	pd[PD_STATE3] = 0;
	pd[INT(1)] |= BIT(4);
	raise(2, BIT(5));
	mutex_unlock(&em);
}
/* The charger's hard reset. It says nothing for silent_ms after that. */
static void charger_resets(int silent_ms)
{
	mutex_lock(&em);
	pd[PD_STATE3] = 0x06;
	raise(4, BIT(5));
	hard_reset();
	dead = silent_ms;
	if (dead)
		at(&alive_work, silent_ms);
	mutex_unlock(&em);
}

/* The two chips on one bus */
static bool pump_on(void) { return (dc[0x10] & GENMASK(3, 2)) == BIT(2); }
static u8 pd_read(u8 reg)
{
	u8 val = pd[reg];

	if (reg >= INT(1) && reg <= INT(5))
		pd[reg] = 0;
	return val;
}
static void pd_write(u8 reg, u8 val)
{
	switch (reg) {
	case PD_CNTL4:
		if (val & BIT(0))
			pd[PD_STATE3] = 0;
		if (val & BIT(2)) {
			pd[PD_STATE3] = 0x06;
			if (plugged && !dead)
				hard_reset();
		}
		break;
	case 0x7e:
		tx_header = cpu_to_le16(get_unaligned_le16(&pd[0x60]));
		tx_payload = get_unaligned_le32(&pd[0x62]);
		at(&tx_work, 2);
		break;
	case PD_STATE3: case CC_STATUS: case STATUS1:
		break;
	default:
		pd[reg] = val;
	}
}
static u8 pair(int raw, bool low) { return low ? (raw & 0x1f) << 3 : raw >> 5; }
static u8 dc_read(u8 reg)
{
	int amps = pump_on() ? clamp((vbus_mv - 2 * PACK_MV) * 5 / 2, 0, ma) : 0;

	switch (reg) {
	case 0x0a: return vbus_mv > 4000 ? BIT(5) : 0;
	case 0x0c: return dc[reg] & ~BIT(0);
	case 0x1e: case 0x1f: return pair(max(vbus_mv - 4096, 0), reg & 1);
	case 0x22: case 0x23: return pair(amps * 1000 / 625, reg & 1);
	case 0x26: return (450 - 225) / 5;
	case 0x27: return pair((PACK_MV - 2048) * 2, false);
	case 0x28: return pair((PACK_MV - 2048) * 2, true);
	case 0x2b: return 0x21;
	default: return dc[reg];
	}
}
static int xfer(struct i2c_adapter *adap, struct i2c_msg *m, int n)
{
	bool is_pd = m[0].addr == 0x33;
	u8 reg = m[0].buf[0];
	int i;

	usleep_range(100, 150);
	mutex_lock(&em);
	for (i = 1; i < m[0].len; i++) {
		if (is_pd)
			pd_write(reg + i - 1, m[0].buf[i]);
		else
			dc[(u8)(reg + i - 1)] = m[0].buf[i];
	}
	if (n == 2)
		for (i = 0; i < m[1].len; i++)
			m[1].buf[i] = is_pd ? pd_read(reg + i) : dc_read(reg + i);
	mutex_unlock(&em);
	return n;
}
static u32 func(struct i2c_adapter *adap) { return I2C_FUNC_I2C | I2C_FUNC_SMBUS_EMUL; }
static const struct i2c_algorithm algo = { .xfer = xfer, .functionality = func };
static struct i2c_adapter adap = { .owner = THIS_MODULE, .algo = &algo, .name = "fake" };

/* What sm5714_battery.c gives the two drivers */
int sm5714_battery_set_pd_contract(unsigned int mv, unsigned int ma);
int sm5714_battery_set_pd_contract(unsigned int mv, unsigned int ma) { return 0; }
int sm5714_battery_set_otg(bool active);
int sm5714_battery_set_otg(bool active) { return 0; }
bool sm5714_battery_is_otg_active(void);
bool sm5714_battery_is_otg_active(void) { return false; }
int sm5714_battery_set_direct_charge(bool active);
int sm5714_battery_set_direct_charge(bool active) { return 0; }
int sm5714_battery_get_raw_capacity(void);
int sm5714_battery_get_raw_capacity(void) { return 40; }

static const enum power_supply_property bat_props[] = {
	POWER_SUPPLY_PROP_VOLTAGE_NOW, POWER_SUPPLY_PROP_TEMP,
};
static int bat_get(struct power_supply *psy, enum power_supply_property p, union power_supply_propval *v)
{
	v->intval = p == POWER_SUPPLY_PROP_TEMP ? 250 : PACK_MV * 1000;
	return 0;
}
static const struct power_supply_desc bat = {
	.name = "sm5714-battery", .type = POWER_SUPPLY_TYPE_BATTERY,
	.properties = bat_props, .num_properties = ARRAY_SIZE(bat_props), .get_property = bat_get,
};

static const u32 src_pdos[] = { PDO_FIXED(5000, 900, PDO_FIXED_DUAL_ROLE | PDO_FIXED_DATA_SWAP | PDO_FIXED_USB_COMM) };
static const u32 snk_pdos[] = {
	PDO_FIXED(5000, 3000, PDO_FIXED_DUAL_ROLE | PDO_FIXED_DATA_SWAP | PDO_FIXED_USB_COMM),
	PDO_FIXED(9000, 1660, PDO_FIXED_USB_COMM),
};
static const struct property_entry connector_props[] = {
	PROPERTY_ENTRY_STRING("power-role", "dual"),
	PROPERTY_ENTRY_STRING("data-role", "dual"),
	PROPERTY_ENTRY_STRING("try-power-role", "sink"),
	PROPERTY_ENTRY_U32("op-sink-microwatt", 15000000),
	PROPERTY_ENTRY_U32_ARRAY("source-pdos", src_pdos),
	PROPERTY_ENTRY_U32_ARRAY("sink-pdos", snk_pdos),
	{ }
};
static const struct software_node usbpd_node = { .name = "usbpd" };
static const struct software_node connector_node = {
	.name = "connector", .parent = &usbpd_node, .properties = connector_props,
};
static const struct property_entry direct_props[] = {
	PROPERTY_ENTRY_REF("tcpm-power-supply", &usbpd_node),
	{ }
};
static const struct software_node direct_node = { .name = "direct", .properties = direct_props };
static const struct software_node *nodes[] = { &usbpd_node, &connector_node, &direct_node, NULL };

static int failed;
static void result(bool good, const char *what, int took)
{
	failed += !good;
	pr_info("RESULT %s %s: pump %s, contract %s %d mV %d mA after %d s; asked for identity %d, requests dropped %d, over the limit %d, refused %d, PPS starts %d, PPS refresh missed %d\n",
		good ? "ok    " : "FAILED", what, pump_on() ? "on" : "off",
		!contracted ? "none" : pps ? "PPS" : "fixed", contracted ? mv : vbus_mv, contracted ? ma : 0,
		took, questions, dropped, too_much, refused, pps_starts, hard_resets);
	questions = dropped = refused = too_much = pps_starts = hard_resets = 0;
}
static int contract_within(int seconds)
{
	int i;

	for (i = 0; i < seconds * 10 && !contracted; i++)
		msleep(100);
	return i / 10;
}

static int __init pps_test(void)
{
	struct i2c_board_info pdic = { I2C_BOARD_INFO("sm5714-usbpd", 0x33), .swnode = &usbpd_node };
	struct i2c_board_info direct = { I2C_BOARD_INFO("sm5440", 0x63), .swnode = &direct_node };
	int took;

	wq = alloc_ordered_workqueue("charger", WQ_HIGHPRI);
	irq = irq_alloc_desc(NUMA_NO_NODE);
	irq_set_chip_and_handler(irq, &dummy_irq_chip, handle_simple_irq);
	irq_clear_status_flags(irq, IRQ_NOREQUEST | IRQ_NOAUTOEN | IRQ_NOPROBE);
	pdic.irq = irq;
	if (irq < 0 || software_node_register_node_group(nodes) || i2c_add_adapter(&adap))
		panic("no bus");
	if (IS_ERR(power_supply_register(NULL, &bat, NULL)))
		panic("no battery");
	i2c_new_client_device(&adap, &pdic);
	msleep(2500);
	i2c_new_client_device(&adap, &direct);

	plug();
	msleep(60000);
	result(pump_on() && pps && !dropped && !too_much && questions <= 1, "1 charging", 60);

	charger_resets(0);
	took = contract_within(20);
	msleep(1000);
	result(contracted, "2 the charger's hard reset", took);

	charger_resets(4500);
	took = contract_within(30);
	msleep(1000);
	result(contracted, "3 and one after which it is silent for 4.5 s", took);

	unplug();
	msleep(1000);
	refuse = true;
	plug();
	msleep(200000);
	result(refused == 3 && contracted && !pump_on(), "4 a charger that refuses PPS, 200 s", 200);

	charger_resets(0);
	msleep(70000);
	result(refused == 0 && contracted, "5 and its hard reset is no new plug", 70);

	unplug();
	msleep(1000);
	refuse = false;
	plug();
	msleep(45000);
	result(pump_on() && pps, "6 the next plug", 45);

	pr_info("RESULT end, %d of 6 failed\n", failed);
	kernel_power_off();
	return 0;
}
late_initcall(pps_test);

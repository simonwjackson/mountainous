/* SPDX-License-Identifier: GPL-2.0 */
#ifndef SM5705_CHARGER_POLICY_H
#define SM5705_CHARGER_POLICY_H

/* When and how fast the Galaxy Tab S6 (SM-T860) charges: pure code, shared by
 * the kernel driver, the user-space stopgap and the host test. The caller
 * supplies bool.
 *
 * Every temperature, voltage and current is Samsung's, from commit 37cf30da of
 * kernel_samsung_sm8150_gts6lwifi: sm8150-sec-gts6lwifi-overlay-r06.dts, and
 * the behaviour from drivers/battery_v2/sec_battery.c. Where this differs, it
 * is stricter, and the comment says so. Temperatures are tenths of a degree.
 */

/* From any source. Stock takes 1800 and 2100 from a 5 V charger. */
#define SM5705_BASE_MA			2000
/* From a source that offers 3 A at 5 V (Simon, 2027-01-01). Overlay line 8051,
 * battery,max_input_current, and 8048, battery,max_charging_current: both 3000,
 * as rp_current_rp3 (8044). The SM5705 takes up to 3275 in and 3250 into the
 * battery (sm5705_charger.c:323 and 296). The register codes below stop at
 * these two as well.
 */
#define SM5705_MAX_INPUT_MA		3000
#define SM5705_MAX_CHARGE_MA		3000
/* Not stock, which goes up at once. */
#define SM5705_STEP_UP_MA		200
#define SM5705_STEP_UP_MS		10000
/* Stock's limit for an unknown source; ours also while a sensor is missing. */
#define SM5705_SAFE_MA			475
/* No limit, input or setting passes this: stock's full voltage for a battery
 * below 300 cycles (age_data, overlay line 8049). The register code below stops
 * at it too, whatever the caller asks for. An older battery gets less, and one
 * of unknown age 4240 (sm5705_age).
 */
#define SM5705_CEILING_MV		4350
/* Good readings in a row before the full voltage rises above 4.15 V. */
#define SM5705_GOOD_POLLS		3
/* The least that each register takes. */
#define SM5705_MIN_INPUT_MA		100
#define SM5705_MIN_CHARGE_MA		200

#define SM5705_HOT_STOP			500
#define SM5705_HOT_STOP_END		450
#define SM5705_COLD_STOP		0
#define SM5705_COLD_STOP_END		50
/* "Swelling": full voltage is not allowed above and below these. */
#define SM5705_WARM			410
#define SM5705_WARM_END			390
#define SM5705_COLD			50
#define SM5705_COLD_END			100
#define SM5705_COOL			150
#define SM5705_COOL_END			200
#define SM5705_WARM_MA			1800
#define SM5705_COOL_MA			1200
#define SM5705_SWELL_FLOAT_MV		4150
#define SM5705_SWELL_START_MV		4000

#define SM5705_CHARGER_HOT		800
#define SM5705_CHARGER_HOT_END		770
#define SM5705_CHARGER_HOT_INPUT_MA	1000
#define SM5705_CHARGER_HOT_CHARGE_MA	1500

/* Stock's mix_high_temp, mix_high_chg_temp and mix_high_temp_recovery: battery
 * and charger both warm. The input is then full_check_current_1st + 50. Stock
 * does this with the screen off only, and measures the first one at the back.
 */
#define SM5705_MIX_BATTERY		410
#define SM5705_MIX_CHARGER		595
#define SM5705_MIX_END			380
#define SM5705_MIX_INPUT_MA		730

#define SM5705_FULL_MA			350
#define SM5705_FULL_POLLS		3
/* Full counts only this far above the recharge voltage. Stock's own full
 * voltage is below it: a weak source then went off and on again all the time.
 */
#define SM5705_FULL_ABOVE_RECHARGE_MV	30
/* Stock's safety timer runs 15000 s at 3000 mA and slower at less current,
 * and 5400 s for a charge after full. That is a charge, so count it.
 */
#define SM5705_BUDGET_MAH		12500
#define SM5705_RECHARGE_BUDGET_MAH	4500

/* The chip reports AICL while the input sags to 4.5 V. Stock looks once, 3 s
 * after the cable, and lowers the input until that ends. This looks all the
 * time, and what it took away stays away until the next cable.
 */
#define SM5705_AICL_STEP_MA		100
#define SM5705_AICL_MIN_MA		300

#define SM5705_POLL_MS			10000
#define SM5705_FAST_POLL_MS		1000
/* Not stock: a battery cannot change this much between two polls. */
#define SM5705_JUMP			100
#define SM5705_JUMP_POLLS		3

struct sm5705_therm_point {
	int adc;	/* millidegrees from qcom-spmi-adc5 */
	int temp;	/* tenths of a degree from Samsung's table */
};

/* Stock reads these two channels as microvolts and has a table for each. Our
 * ADC driver turns the same voltage into a temperature for a common 100k
 * thermistor first. These are Samsung's points at what our driver says; the
 * two agree within 1.4 (battery) and 2.1 degrees (charger).
 */
static const struct sm5705_therm_point sm5705_battery_therm[] = {
	{ 88810, 900 }, { 84074, 850 }, { 78944, 800 }, { 74301, 750 },
	{ 69354, 700 }, { 64648, 650 }, { 60556, 600 }, { 55736, 550 },
	{ 50766, 500 }, { 45795, 450 }, { 40609, 400 }, { 35683, 350 },
	{ 30724, 300 }, { 26165, 250 }, { 21333, 200 }, { 15970, 150 },
	{ 10991, 100 }, { 5994, 50 }, { 990, 0 }, { -4005, -50 },
	{ -8892, -100 }, { -14137, -150 }, { -19257, -200 },
};

static const struct sm5705_therm_point sm5705_charger_therm[] = {
	{ 90112, 900 }, { 85322, 850 }, { 80202, 800 }, { 75305, 750 },
	{ 70084, 700 }, { 65043, 650 }, { 61236, 600 }, { 56511, 550 },
	{ 51320, 500 }, { 46556, 450 }, { 41388, 400 }, { 36229, 350 },
	{ 31389, 300 }, { 26500, 250 }, { 22091, 200 }, { 16677, 150 },
	{ 11482, 100 }, { 6412, 50 }, { 1405, 0 }, { -3388, -50 },
	{ -7953, -100 }, { -13234, -150 }, { -18585, -200 },
};

#define SM5705_THERM_MIN		-200
#define SM5705_THERM_MAX		900

static inline int sm5705_therm(const struct sm5705_therm_point *p, int n, int adc)
{
	int i;

	if (adc >= p[0].adc)
		return p[0].temp;
	for (i = 1; i < n; i++)
		if (adc >= p[i].adc)
			return p[i].temp + (p[i - 1].temp - p[i].temp) *
			       (adc - p[i].adc) / (p[i - 1].adc - p[i].adc);
	return p[n - 1].temp;
}

/* An open or shorted sensor reads as an end of the table. */
static inline bool sm5705_therm_plausible(int temp)
{
	return temp > SM5705_THERM_MIN && temp < SM5705_THERM_MAX;
}

struct sm5705_age {
	int cycles, float_mv, recharge_mv, full_mv;
};

static const struct sm5705_age sm5705_ages[] = {
	{ 0, 4350, 4280, 4250 },
	{ 300, 4330, 4260, 4230 },
	{ 400, 4310, 4240, 4210 },
	{ 700, 4290, 4220, 4190 },
	{ 1000, 4240, 4170, 4140 },
};

#define SM5705_AGES ((int)(sizeof(sm5705_ages) / sizeof(sm5705_ages[0])))

/* Stricter than stock: an unknown count (below 0) is an old battery. */
static inline const struct sm5705_age *sm5705_age(int cycles)
{
	int i = SM5705_AGES - 1;

	if (cycles < 0)
		return &sm5705_ages[i];
	while (i > 0 && cycles < sm5705_ages[i].cycles)
		i--;
	return &sm5705_ages[i];
}

struct sm5705_chg_input {
	unsigned long now_ms;	/* monotonic */
	bool supply;		/* STATUS1 VBUSPOK and CNTL mode CHG_ON */
	bool overvoltage;	/* STATUS1 VBUSOVP */
	bool aicl;		/* STATUS2 AICL */
	bool done;		/* STATUS2 DONE: the chip stopped by itself */
	bool battery_temp_ok;	/* the read worked */
	int battery_temp;
	bool charger_temp_ok;
	int charger_temp;
	bool gauge_ok;
	int vbat_mv;
	int ibat_ma;		/* positive into the battery */
	int cycles;		/* below 0: unknown */
	bool write_failed;	/* a limit of the last poll did not stick */
	bool offers_3a;		/* usb-source.h, and AICL is armed */
};

enum sm5705_chg_reason {
	SM5705_NO_SUPPLY,
	SM5705_CHARGING,
	SM5705_WARM_CHARGING,	/* to 4.15 V only */
	SM5705_COLD_CHARGING,	/* to 4.15 V only */
	SM5705_SENSOR,		/* safe limits */
	SM5705_RESTART,		/* off for one poll, as stock toggles the pin */
	SM5705_FULL,
	SM5705_STOP_WARM,
	SM5705_STOP_COLD,
	SM5705_STOP_SENSOR,
	SM5705_STOP_BUDGET,
	SM5705_STOP_OVERVOLTAGE,
};

struct sm5705_chg_output {
	enum sm5705_chg_reason reason;
	bool enable;
	int input_ma;
	int charge_ma;
	int float_mv;
	unsigned int next_ms;
};

struct sm5705_chg_policy {
	bool attached;
	unsigned long last_ms;
	int input_cap;
	int input_ma;		/* the last answer */
	int extra_ma;		/* above SM5705_BASE_MA */
	unsigned long extra_ms;
	bool mix;
	/* Temperature steps with their hysteresis. */
	bool has_steps, stop_hot, stop_cold, warm, cold, cool, charger_hot;
	bool swell_charging;
	bool has_temp;
	int last_temp;
	int distrust;
	bool full;
	int full_polls;
	bool enabled;		/* the last answer */
	int charge_ma;
	int good;
	bool raised;		/* the full voltage is above 4.15 V */
	bool stop_failed;
	long long budget_mams;	/* mA x ms since the cable or the last full */
};

static inline bool sm5705_latch(bool on, bool enter, bool leave)
{
	return on ? !leave : enter;
}

static inline void sm5705_detach(struct sm5705_chg_policy *p)
{
	struct sm5705_chg_policy clean = { 0 };

	*p = clean;
}

static inline bool sm5705_full_now(struct sm5705_chg_policy *p,
				   const struct sm5705_chg_input *in, int mv)
{
	if (p->enabled && in->vbat_mv >= mv && in->ibat_ma >= 0 &&
	    in->ibat_ma <= SM5705_FULL_MA)
		p->full_polls++;
	else
		p->full_polls = 0;
	if (p->full_polls < SM5705_FULL_POLLS)
		return false;
	p->full_polls = 0;
	return true;
}

static inline void sm5705_steps(struct sm5705_chg_policy *p, int t)
{
	/* Nobody knows what came before the first reading. Stricter than stock:
	 * between the two ends of a step, count as stopped.
	 */
	if (!p->has_steps) {
		p->has_steps = true;
		p->stop_hot = p->stop_cold = p->warm = p->cold = true;
	}
	p->stop_hot = sm5705_latch(p->stop_hot, t >= SM5705_HOT_STOP,
				   t <= SM5705_HOT_STOP_END);
	p->stop_cold = sm5705_latch(p->stop_cold, t <= SM5705_COLD_STOP,
				    t >= SM5705_COLD_STOP_END);
	p->warm = sm5705_latch(p->warm, t >= SM5705_WARM, t <= SM5705_WARM_END);
	p->cold = sm5705_latch(p->cold, t <= SM5705_COLD, t >= SM5705_COLD_END);
	p->cool = sm5705_latch(p->cool, t <= SM5705_COOL, t >= SM5705_COOL_END);
	if (!p->warm && !p->cold)
		p->swell_charging = false;
}

static inline bool sm5705_charger_known(const struct sm5705_chg_input *in)
{
	return in->charger_temp_ok && sm5705_therm_plausible(in->charger_temp);
}

/* Fills out->reason, and the limits that differ from the normal ones. */
static inline void sm5705_choose(struct sm5705_chg_policy *p,
				 const struct sm5705_chg_input *in,
				 struct sm5705_chg_output *out)
{
	const struct sm5705_age *age = sm5705_age(in->cycles);
	/* Stricter than stock, which takes an unreadable charger sensor for 0 C
	 * (sec_battery.c:4034) and so never limits anything.
	 */
	bool trusted = in->battery_temp_ok && in->gauge_ok && sm5705_charger_known(in);
	int full_mv = age->recharge_mv + SM5705_FULL_ABOVE_RECHARGE_MV;
	int t = in->battery_temp;

	if (in->overvoltage) {
		out->reason = SM5705_STOP_OVERVOLTAGE;
		return;
	}
	if (in->battery_temp_ok && !sm5705_therm_plausible(t)) {
		p->has_temp = false;
		p->distrust = SM5705_JUMP_POLLS;
		out->reason = SM5705_STOP_SENSOR;
		return;
	}
	if (in->battery_temp_ok) {
		if (p->has_temp && (t - p->last_temp > SM5705_JUMP ||
				    p->last_temp - t > SM5705_JUMP))
			p->distrust = SM5705_JUMP_POLLS;
		p->has_temp = true;
		p->last_temp = t;
		sm5705_steps(p, t);
	}
	/* A stop outlives its sensor: only a good reading ends it. */
	if (p->stop_hot || p->stop_cold) {
		out->reason = p->stop_hot ? SM5705_STOP_WARM : SM5705_STOP_COLD;
		return;
	}
	if (p->budget_mams >= (long long)SM5705_BUDGET_MAH * 3600 * 1000) {
		out->reason = SM5705_STOP_BUDGET;
		return;
	}
	if (!trusted || p->distrust) {
		if (trusted)
			p->distrust--;
		p->full_polls = 0;
		if (p->warm || p->cold) {
			out->reason = p->warm ? SM5705_STOP_WARM : SM5705_STOP_COLD;
			return;
		}
		out->reason = SM5705_SENSOR;
		out->input_ma = SM5705_SAFE_MA;
		out->charge_ma = SM5705_SAFE_MA;
		out->float_mv = SM5705_SWELL_FLOAT_MV;
		return;
	}
	if (p->warm || p->cold) {
		if (!p->swell_charging)
			p->swell_charging = in->vbat_mv < SM5705_SWELL_START_MV;
		else if (sm5705_full_now(p, in, SM5705_SWELL_FLOAT_MV - 50))
			p->swell_charging = false;
		if (!p->swell_charging) {
			p->full_polls = 0;
			out->reason = p->warm ? SM5705_STOP_WARM : SM5705_STOP_COLD;
			return;
		}
		out->reason = p->warm ? SM5705_WARM_CHARGING : SM5705_COLD_CHARGING;
		out->charge_ma = p->warm ? SM5705_WARM_MA : SM5705_COOL_MA;
		out->float_mv = SM5705_SWELL_FLOAT_MV;
		return;
	}
	out->float_mv = age->float_mv;
	if (full_mv < age->full_mv)
		full_mv = age->full_mv;
	/* At 4.15 V a small current does not mean full. */
	if (!p->full && p->raised && sm5705_full_now(p, in, full_mv)) {
		p->full = true;
		p->budget_mams = 0;
	} else if (p->full && in->vbat_mv <= age->recharge_mv) {
		p->full = false;
		p->budget_mams = (long long)(SM5705_BUDGET_MAH -
				SM5705_RECHARGE_BUDGET_MAH) * 3600 * 1000;
	}
	if (p->full) {
		out->reason = SM5705_FULL;
		return;
	}
	if (p->enabled && in->done && in->vbat_mv <= age->recharge_mv) {
		out->reason = SM5705_RESTART;
		return;
	}
	out->reason = SM5705_CHARGING;
	if (p->cool)
		out->charge_ma = SM5705_COOL_MA;
}

/* Above 4.15 V only after several good readings in the normal range, and not
 * while more current flows than allowed. One bad reading takes it back.
 */
static inline int sm5705_float(struct sm5705_chg_policy *p,
			       const struct sm5705_chg_input *in,
			       const struct sm5705_chg_output *out)
{
	bool good = in->battery_temp_ok && in->gauge_ok && sm5705_charger_known(in) &&
		    !in->write_failed &&
		    (out->reason == SM5705_CHARGING ||
		     out->reason == SM5705_RESTART || out->reason == SM5705_FULL);

	if (!good) {
		p->good = 0;
		p->raised = false;
	} else if (p->good < SM5705_GOOD_POLLS) {
		p->good++;
	}
	/* One register step of 50 mA for the gauge. */
	if (p->good >= SM5705_GOOD_POLLS &&
	    (!p->enabled || in->ibat_ma <= p->charge_ma + 50)) {
		/* One thing at a time: the current waits for the next round. */
		if (!p->raised)
			p->extra_ms = in->now_ms;
		p->raised = true;
	}
	if (!p->raised && out->float_mv > SM5705_SWELL_FLOAT_MV)
		return SM5705_SWELL_FLOAT_MV;
	return out->float_mv > SM5705_CEILING_MV ? SM5705_CEILING_MV : out->float_mv;
}

/* Above 2 A in steps, while everything is as it should be; else down at once. */
static inline void sm5705_extra(struct sm5705_chg_policy *p,
				const struct sm5705_chg_input *in,
				struct sm5705_chg_output *out)
{
	if (!in->offers_3a || in->write_failed || out->reason != SM5705_CHARGING ||
	    !p->raised || p->cool || p->charger_hot || p->mix) {
		p->extra_ma = 0;
		p->extra_ms = in->now_ms;
		return;
	}
	if (!in->aicl && in->ibat_ma <= p->charge_ma + 50 &&
	    p->extra_ma < SM5705_MAX_INPUT_MA - SM5705_BASE_MA &&
	    in->now_ms - p->extra_ms >= SM5705_STEP_UP_MS) {
		p->extra_ma += SM5705_STEP_UP_MA;
		p->extra_ms = in->now_ms;
	}
	out->input_ma += p->extra_ma;
	out->charge_ma += p->extra_ma;
}

/* The charger chip's own temperature, alone and with the battery's. */
static inline void sm5705_charger_heat(struct sm5705_chg_policy *p,
				       const struct sm5705_chg_input *in)
{
	bool ok = sm5705_charger_known(in);

	/* A missing charger sensor counts as a hot charger, until it is below the
	 * end of that step again. sm5705_choose() has the lower limits meanwhile.
	 */
	p->charger_hot = !ok ||
		sm5705_latch(p->charger_hot, in->charger_temp >= SM5705_CHARGER_HOT,
			     in->charger_temp <= SM5705_CHARGER_HOT_END);
	if (in->battery_temp_ok)
		p->mix = sm5705_latch(p->mix, in->battery_temp >= SM5705_MIX_BATTERY &&
				      ok && in->charger_temp >= SM5705_MIX_CHARGER,
				      in->battery_temp <= SM5705_MIX_END);
}

/* One poll. The caller applies the answer and reads it back. */
static inline struct sm5705_chg_output
sm5705_decide(struct sm5705_chg_policy *p, const struct sm5705_chg_input *in)
{
	struct sm5705_chg_output out = {
		.input_ma = SM5705_BASE_MA,
		.charge_ma = SM5705_BASE_MA,
		.float_mv = SM5705_SWELL_FLOAT_MV,
		.next_ms = SM5705_POLL_MS,
	};
	unsigned long passed;

	if (!in->supply && !in->overvoltage) {
		/* The next cable starts at the safe limits. */
		sm5705_detach(p);
		out.reason = SM5705_NO_SUPPLY;
		out.enable = true;
		out.input_ma = SM5705_SAFE_MA;
		out.charge_ma = SM5705_SAFE_MA;
		return out;
	}
	if (!p->attached) {
		p->attached = true;
		p->last_ms = in->now_ms;
		p->input_cap = SM5705_MAX_INPUT_MA;
		p->input_ma = SM5705_BASE_MA;
	}
	passed = in->now_ms - p->last_ms;
	p->last_ms = in->now_ms;
	if (in->gauge_ok && in->ibat_ma > 0)
		p->budget_mams += (long long)in->ibat_ma * passed;

	sm5705_choose(p, in, &out);
	out.float_mv = sm5705_float(p, in, &out);
	out.enable = out.reason < SM5705_RESTART;

	sm5705_charger_heat(p, in);
	sm5705_extra(p, in, &out);
	if (p->charger_hot) {
		if (out.input_ma > SM5705_CHARGER_HOT_INPUT_MA)
			out.input_ma = SM5705_CHARGER_HOT_INPUT_MA;
		if (out.charge_ma > SM5705_CHARGER_HOT_CHARGE_MA)
			out.charge_ma = SM5705_CHARGER_HOT_CHARGE_MA;
	}

	if (p->mix && out.input_ma > SM5705_MIX_INPUT_MA)
		out.input_ma = SM5705_MIX_INPUT_MA;

	if (in->aicl) {
		if (p->input_cap > p->input_ma)
			p->input_cap = p->input_ma;
		p->input_cap -= SM5705_AICL_STEP_MA;
		if (p->input_cap < SM5705_AICL_MIN_MA)
			p->input_cap = SM5705_AICL_MIN_MA;
		out.next_ms = SM5705_FAST_POLL_MS;
	}
	if (out.input_ma > p->input_cap)
		out.input_ma = p->input_cap;

	if (!out.enable) {
		/* Second line: if the pin does not stop it, little flows. */
		out.charge_ma = SM5705_MIN_CHARGE_MA;
		if (!p->enabled && in->gauge_ok &&
		    in->ibat_ma > SM5705_MIN_CHARGE_MA / 2)
			p->stop_failed = true;
		if (p->stop_failed)
			out.input_ma = SM5705_MIN_INPUT_MA;
		if (out.reason == SM5705_RESTART)
			out.next_ms = SM5705_FAST_POLL_MS;
	} else {
		p->stop_failed = false;
	}
	p->enabled = out.enable;
	p->charge_ma = out.charge_ma;
	p->input_ma = out.input_ma;
	return out;
}

static inline const char *sm5705_reason(enum sm5705_chg_reason reason)
{
	static const char * const names[] = {
		[SM5705_NO_SUPPLY] = "no supply",
		[SM5705_CHARGING] = "charging",
		[SM5705_WARM_CHARGING] = "charging, battery warm",
		[SM5705_COLD_CHARGING] = "charging, battery cold",
		[SM5705_SENSOR] = "safe limits, a sensor is missing",
		[SM5705_RESTART] = "restart",
		[SM5705_FULL] = "full",
		[SM5705_STOP_WARM] = "stopped, battery warm",
		[SM5705_STOP_COLD] = "stopped, battery cold",
		[SM5705_STOP_SENSOR] = "stopped, temperature not plausible",
		[SM5705_STOP_BUDGET] = "stopped, took too much charge",
		[SM5705_STOP_OVERVOLTAGE] = "stopped, input voltage too high",
	};

	return names[reason];
}

/* Registers, as in Samsung's sm5705_charger.c. */
static inline unsigned char sm5705_input_code(int ma)
{
	if (ma > SM5705_MAX_INPUT_MA)
		ma = SM5705_MAX_INPUT_MA;
	return (ma - 100) / 25;
}

static inline unsigned char sm5705_charge_code(int ma)
{
	if (ma > SM5705_MAX_CHARGE_MA)
		ma = SM5705_MAX_CHARGE_MA;
	return (ma - 100) / 50;
}

static inline unsigned char sm5705_float_code(int mv)
{
	if (mv > SM5705_CEILING_MV)
		mv = SM5705_CEILING_MV;
	return (mv - 4010) / 10 + 2;
}

static inline unsigned char sm5705_topoff_code(int ma)
{
	return (ma - 100) / 25;
}
#endif

/* Host test of the charger policy that the kernel driver and the stopgap use. */
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "battery-cycles.h"
#include "sm5705-charger-policy.h"
#include "usb-source.h"

#define CHECK(c) do { if (!(c)) { \
	fprintf(stderr, "%s:%d: %s: %s\n", __func__, __LINE__, #c, \
		sm5705_reason(o.reason)); exit(1); } } while (0)

static struct sm5705_chg_policy p;
static struct sm5705_chg_input in;
static struct sm5705_chg_output o;

static void start(void)
{
	memset(&p, 0, sizeof(p));
	memset(&in, 0, sizeof(in));
	memset(&o, 0, sizeof(o));
	in.supply = true;
	in.battery_temp_ok = in.charger_temp_ok = in.gauge_ok = true;
	in.battery_temp = 250;
	in.charger_temp = 350;
	in.vbat_mv = 3900;
	in.ibat_ma = 1500;
	in.cycles = 0;
}

static void tick(void)
{
	in.now_ms += SM5705_POLL_MS;
	o = sm5705_decide(&p, &in);
}

static void ticks(int n)
{
	while (n--)
		tick();
}

/* Moves slowly enough that no step counts as a jump. */
static void temp_to(int t)
{
	while (in.battery_temp != t) {
		int d = t - in.battery_temp;

		in.battery_temp += d > 50 ? 50 : d < -50 ? -50 : d;
		tick();
	}
}

static bool normal(void)
{
	return o.enable && o.reason == SM5705_CHARGING && o.input_ma == 2000 &&
	       o.charge_ma == 2000;
}

static void limits(void)
{
	start();
	tick();
	CHECK(normal());
	/* Unplugged: the next cable starts at the safe limits. */
	in.supply = false;
	tick();
	CHECK(o.enable && o.input_ma == 475 && o.charge_ma == 475);
	CHECK(sm5705_input_code(2000) == 76 && sm5705_charge_code(2000) == 38);
	CHECK(sm5705_input_code(475) == 15 && sm5705_charge_code(475) == 7);
	CHECK(sm5705_float_code(4240) == 25 && sm5705_float_code(4150) == 16);
	CHECK(sm5705_float_code(4350) == 36 && sm5705_float_code(99999) == 36);
	CHECK(sm5705_topoff_code(350) == 10);
	CHECK(sm5705_input_code(3000) == 116 && sm5705_input_code(99999) == 116);
	CHECK(sm5705_charge_code(3000) == 58 && sm5705_charge_code(99999) == 58);
}

static void warm(void)
{
	start();
	in.vbat_mv = 4100;
	temp_to(409);
	CHECK(normal());
	temp_to(410);
	CHECK(!o.enable && o.reason == SM5705_STOP_WARM && o.charge_ma == 200);
	in.ibat_ma = 0;
	temp_to(391);
	CHECK(!o.enable);
	temp_to(390);
	CHECK(normal());
	/* Low battery: slower, and only to 4.15 V. */
	in.vbat_mv = 3900;
	in.ibat_ma = 1500;
	temp_to(430);
	CHECK(o.enable && o.reason == SM5705_WARM_CHARGING);
	CHECK(o.charge_ma == 1800 && o.float_mv == 4150);
	in.vbat_mv = 4150;
	tick();
	CHECK(o.enable);
	in.ibat_ma = 350;
	ticks(2);
	CHECK(o.enable);
	tick();
	CHECK(!o.enable && o.reason == SM5705_STOP_WARM);
	in.ibat_ma = 0;
	in.vbat_mv = 4000;
	tick();
	CHECK(!o.enable);
	in.vbat_mv = 3999;
	tick();
	CHECK(o.enable && o.float_mv == 4150);
	/* Nothing charges at 50, not even an empty battery, until 45. */
	in.vbat_mv = 3500;
	temp_to(499);
	CHECK(o.enable);
	temp_to(500);
	CHECK(!o.enable);
	temp_to(451);
	CHECK(!o.enable);
	temp_to(450);
	CHECK(o.enable && o.charge_ma == 1800);
}

static void cold(void)
{
	start();
	in.vbat_mv = 4100;
	temp_to(151);
	CHECK(normal());
	temp_to(150);
	CHECK(o.enable && o.charge_ma == 1200 && o.input_ma == 2000);
	CHECK(o.float_mv == 4350);
	temp_to(199);
	CHECK(o.charge_ma == 1200);
	temp_to(200);
	CHECK(normal());
	temp_to(50);
	CHECK(!o.enable && o.reason == SM5705_STOP_COLD);
	in.ibat_ma = 0;
	temp_to(99);
	CHECK(!o.enable);
	temp_to(100);
	CHECK(o.enable && o.charge_ma == 1200);
	in.vbat_mv = 3700;
	temp_to(30);
	CHECK(o.enable && o.charge_ma == 1200 && o.float_mv == 4150);
	temp_to(0);
	CHECK(!o.enable);
	temp_to(49);
	CHECK(!o.enable);
	temp_to(50);
	CHECK(o.enable && o.float_mv == 4150);
}

static void sensors(void)
{
	start();
	tick();
	in.battery_temp_ok = false;
	tick();
	CHECK(o.enable && o.reason == SM5705_SENSOR);
	CHECK(o.input_ma == 475 && o.charge_ma == 475 && o.float_mv == 4150);
	in.battery_temp_ok = true;
	tick();
	CHECK(normal());
	in.gauge_ok = false;
	tick();
	CHECK(o.input_ma == 475 && o.charge_ma == 475);
	in.gauge_ok = true;
	/* Open and shorted sensor: the ends of the table. */
	in.battery_temp = sm5705_therm(sm5705_battery_therm, 23, -40000);
	CHECK(in.battery_temp == -200);
	tick();
	CHECK(!o.enable && o.reason == SM5705_STOP_SENSOR);
	in.battery_temp = sm5705_therm(sm5705_battery_therm, 23, 125000);
	CHECK(in.battery_temp == 900);
	tick();
	CHECK(!o.enable && o.reason == SM5705_STOP_SENSOR);
	/* Back: three polls at the safe limits first. */
	in.battery_temp = 250;
	in.ibat_ma = 0;
	tick();
	CHECK(o.enable && o.charge_ma == 475);
	ticks(2);
	CHECK(o.charge_ma == 475);
	tick();
	CHECK(normal());
	/* A jump is no temperature. */
	in.battery_temp = 380;
	tick();
	CHECK(o.reason == SM5705_SENSOR);
}

/* The full voltage: low first, up after good readings, down at once. */
static void voltage(void)
{
	start();
	tick();
	CHECK(normal() && o.float_mv == 4150);
	tick();
	CHECK(o.float_mv == 4150);
	tick();
	CHECK(o.float_mv == 4350);
	/* Warm and back. */
	temp_to(410);
	CHECK(o.float_mv == 4150);
	temp_to(395);
	CHECK(o.float_mv == 4150);
	temp_to(390);
	CHECK(normal() && o.float_mv == 4150);
	ticks(2);
	CHECK(o.float_mv == 4350);
	/* A lost reading and back. */
	in.battery_temp_ok = false;
	tick();
	CHECK(o.float_mv == 4150);
	in.battery_temp_ok = true;
	ticks(2);
	CHECK(o.float_mv == 4150);
	tick();
	CHECK(o.float_mv == 4350);
	/* A write that did not stick counts as a bad reading. */
	in.write_failed = true;
	tick();
	CHECK(o.float_mv == 4150);
	in.write_failed = false;
	ticks(3);
	CHECK(o.float_mv == 4350);
	/* Cable out and in. */
	in.supply = false;
	tick();
	CHECK(o.float_mv == 4150 && o.charge_ma == 475);
	in.supply = true;
	ticks(2);
	CHECK(o.float_mv == 4150);
	tick();
	CHECK(o.float_mv == 4350);
	/* Not while more flows than allowed. */
	start();
	in.ibat_ma = 2100;
	ticks(5);
	CHECK(o.float_mv == 4150);
	in.ibat_ma = 2050;
	tick();
	CHECK(o.float_mv == 4350);
}

/* After a start nobody knows whether a stop was on. */
static void first_reading(void)
{
	static const struct { int temp, mv; bool on; } cases[] = {
		{ 390, 4100, true }, { 391, 4100, false }, { 409, 4100, false },
		{ 400, 3900, true }, { 450, 3900, true }, { 451, 3900, false },
		{ 100, 4100, true }, { 99, 4100, false }, { 60, 3900, true },
		{ 50, 3900, true }, { 49, 3900, false },
	};
	unsigned int i;

	for (i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		start();
		in.battery_temp = cases[i].temp;
		in.vbat_mv = cases[i].mv;
		in.ibat_ma = 0;
		ticks(4);
		CHECK(o.enable == cases[i].on);
		if (cases[i].temp != 390 && cases[i].temp != 100)
			CHECK(o.float_mv == 4150);
	}
}

/* A lost sensor does not end a stop. */
static void lost_while_stopped(void)
{
	start();
	in.vbat_mv = 4200;
	temp_to(420);
	CHECK(!o.enable);
	in.battery_temp_ok = false;
	tick();
	CHECK(!o.enable);
	start();
	temp_to(510);
	in.battery_temp_ok = false;
	tick();
	CHECK(!o.enable);
}

static void charger_sensor(void)
{
	int i;

	start();
	in.charger_temp = 799;
	tick();
	CHECK(normal());
	in.charger_temp = 800;
	tick();
	CHECK(o.enable && o.input_ma == 1000 && o.charge_ma == 1500);
	in.charger_temp = 771;
	tick();
	CHECK(o.input_ma == 1000);
	in.charger_temp = 770;
	tick();
	CHECK(normal());
	/* Missing, open or shorted: the safe limits, and back in steps. */
	for (i = 0; i < 3; i++) {
		start();
		in.offers_3a = true;
		ticks(20);
		CHECK(o.input_ma == 3000 && o.float_mv == 4350);
		in.charger_temp_ok = i != 0;
		in.charger_temp = i == 0 ? 350 :
			sm5705_therm(sm5705_charger_therm, 23, i == 1 ? -40000 : 125000);
		tick();
		CHECK(o.enable && o.reason == SM5705_SENSOR);
		CHECK(o.input_ma == 475 && o.charge_ma == 475 && o.float_mv == 4150);
		ticks(100);
		CHECK(o.input_ma == 475 && o.charge_ma == 475 && o.float_mv == 4150);
		in.charger_temp_ok = true;
		in.charger_temp = 350;
		tick();
		CHECK(normal() && o.float_mv == 4150);
		ticks(2);
		CHECK(o.float_mv == 4350);
	}
	/* Missing from the start, and it ends no stop. */
	start();
	in.charger_temp_ok = false;
	ticks(20);
	CHECK(o.input_ma == 475 && o.charge_ma == 475 && o.float_mv == 4150);
	in.vbat_mv = 4100;
	temp_to(410);
	CHECK(!o.enable && o.reason == SM5705_STOP_WARM);
}

static void full(void)
{
	start();
	/* A battery above 4.15 V is not full because little flows at first. */
	in.vbat_mv = 4260;
	in.ibat_ma = 0;
	ticks(3);
	CHECK(o.enable && o.float_mv == 4350);
	in.vbat_mv = 4349;
	in.ibat_ma = 360;
	ticks(4);
	CHECK(normal());
	in.ibat_ma = 350;
	ticks(2);
	CHECK(o.enable);
	/* The tablet draws more than the cable gives: not full. */
	in.ibat_ma = -200;
	tick();
	in.ibat_ma = 300;
	ticks(2);
	CHECK(o.enable);
	tick();
	CHECK(!o.enable && o.reason == SM5705_FULL);
	in.ibat_ma = 0;
	in.vbat_mv = 4281;
	tick();
	CHECK(!o.enable);
	in.vbat_mv = 4280;
	tick();
	CHECK(normal());
	/* Low current below the full voltage is a weak source, not full. */
	start();
	in.vbat_mv = 4249;
	in.ibat_ma = 100;
	ticks(4);
	CHECK(o.enable);
	/* A weak source on an old battery never turns off and on. */
	start();
	in.cycles = -1;
	in.ibat_ma = 100;
	for (in.vbat_mv = 4130; in.vbat_mv < 4200; in.vbat_mv += 5) {
		ticks(4);
		CHECK(o.enable);
	}
	in.vbat_mv = 4200;
	ticks(3);
	CHECK(o.reason == SM5705_FULL);
	in.vbat_mv = 4171;
	in.ibat_ma = 0;
	ticks(4);
	CHECK(o.reason == SM5705_FULL);
	in.vbat_mv = 4170;
	tick();
	CHECK(normal());
	start();
	tick();
	/* The chip stopped by itself and the battery sank: off and on again. */
	in.vbat_mv = 4200;
	in.ibat_ma = 0;
	in.done = true;
	tick();
	CHECK(!o.enable && o.reason == SM5705_RESTART && o.next_ms == 1000);
	in.done = false;
	tick();
	CHECK(normal());
}

static void ages(void)
{
	int i;

	start();
	CHECK(sm5705_age(0)->float_mv == 4350 && sm5705_age(299)->float_mv == 4350);
	CHECK(sm5705_age(300)->float_mv == 4330 && sm5705_age(400)->float_mv == 4310);
	CHECK(sm5705_age(700)->float_mv == 4290 && sm5705_age(1000)->float_mv == 4240);
	CHECK(sm5705_age(-1)->float_mv == 4240);
	/* This tablet: 24 by stock, 98 for the gap, and what was charged since. */
	CHECK(battery_cycles(0) == 122 && battery_cycles(7039) == 122);
	CHECK(battery_cycles(7040) == 123 && battery_cycles(-1) == -1);
	CHECK(battery_cycles(177 * 7040L + 7039) == 299 && battery_cycles(178 * 7040L) == 300);
	/* Each step as the chip gets it, and it follows the count while it runs. */
	for (i = 0; i < 6; i++) {
		static const int steps[][2] = { { 122, 4350 }, { 299, 4350 }, { 300, 4330 },
						{ 400, 4310 }, { 700, 4290 }, { -1, 4240 } };

		in.cycles = steps[i][0];
		ticks(3);
		CHECK(o.float_mv == steps[i][1]);
	}
}

static void budget(void)
{
	int n = 0;

	start();
	in.ibat_ma = 2000;
	for (tick(); o.enable; tick())
		n++;
	CHECK(o.reason == SM5705_STOP_BUDGET);
	/* 12500 mAh at 2 A in polls of 10 s. */
	CHECK(n == 2250);
	in.ibat_ma = 0;
	tick();
	CHECK(!o.enable);
	in.supply = false;
	tick();
	in.supply = true;
	tick();
	CHECK(normal());
	/* After full, 4500 mAh. */
	in.vbat_mv = 4349;
	in.ibat_ma = 300;
	ticks(6);
	CHECK(o.reason == SM5705_FULL);
	in.ibat_ma = 0;
	in.vbat_mv = 4200;
	tick();
	CHECK(normal());
	in.ibat_ma = 2000;
	for (n = 0, tick(); o.enable; tick())
		n++;
	CHECK(o.reason == SM5705_STOP_BUDGET && n == 809);
}

static void source(void)
{
	int i;

	start();
	in.aicl = true;
	tick();
	CHECK(o.input_ma == 1900 && o.next_ms == 1000);
	for (i = 0; i < 60; i++) {
		in.now_ms += o.next_ms;
		o = sm5705_decide(&p, &in);
	}
	CHECK(o.input_ma == 300);
	start();
	tick();
	/* Later than stock looks: down too, and it stays down. */
	ticks(10);
	in.aicl = true;
	tick();
	CHECK(o.input_ma == 1900 && o.charge_ma == 2000);
	in.aicl = false;
	ticks(50);
	CHECK(o.input_ma == 1900);
	in.overvoltage = true;
	in.supply = false;
	tick();
	CHECK(!o.enable && o.reason == SM5705_STOP_OVERVOLTAGE);
}

/* To 3 A, with the source, the battery and the charger all good. */
static void fast(void)
{
	start();
	in.offers_3a = true;
	in.ibat_ma = 2000;
	ticks(20);
	CHECK(o.enable && o.input_ma == 3000 && o.charge_ma == 3000 && o.float_mv == 4350);
}

static bool base(void)
{
	return o.input_ma <= 2000 && o.charge_ma <= 2000;
}

static void three_amps(void)
{
	int i, last;

	/* Never without the offer. */
	start();
	ticks(50);
	CHECK(normal());
	/* 2 A first, then up by 200 mA for each 10 s. */
	start();
	in.offers_3a = true;
	in.ibat_ma = 1500;
	ticks(3);
	CHECK(normal() && o.float_mv == 4350);
	for (last = 2000; last < 3000; last += 200) {
		tick();
		CHECK(o.input_ma == last + 200 && o.charge_ma == last + 200);
		/* A round that comes early does not raise it. */
		in.now_ms += 1000;
		o = sm5705_decide(&p, &in);
		CHECK(o.input_ma == last + 200);
		in.now_ms -= 1000;
		p.last_ms = in.now_ms;
	}
	ticks(5);
	CHECK(o.input_ma == 3000 && o.charge_ma == 3000);
	/* The offer goes: 2 A in the same round. Back: slowly again. */
	in.offers_3a = false;
	tick();
	CHECK(normal());
	in.offers_3a = true;
	tick();
	CHECK(o.input_ma == 2200);
	ticks(3);
	CHECK(o.input_ma == 2800);
	/* Not while more flows than allowed. */
	in.ibat_ma = 2900;
	ticks(3);
	CHECK(o.input_ma == 2800);

	/* Each of these ends it in the same round. */
	for (i = 0; i < 8; i++) {
		fast();
		switch (i) {
		case 0: in.battery_temp_ok = false; break;
		case 1: in.gauge_ok = false; break;
		case 2: in.write_failed = true; break;
		case 3: in.charger_temp_ok = false; break;
		case 4: in.charger_temp = 800; break;
		case 5: in.overvoltage = true; break;
		case 6: in.supply = false; break;
		case 7: in.battery_temp = 900; break;
		}
		tick();
		CHECK(base());
	}
	/* Samsung's steps by battery temperature. */
	fast();
	temp_to(409);
	CHECK(o.input_ma == 3000 && o.charge_ma == 3000);
	temp_to(410);
	CHECK(o.input_ma == 2000 && o.charge_ma == 1800 && o.float_mv == 4150);
	fast();
	temp_to(151);
	CHECK(o.charge_ma == 3000);
	temp_to(150);
	CHECK(o.input_ma == 2000 && o.charge_ma == 1200);
	/* After a hot charger it starts from 2 A. */
	fast();
	in.charger_temp = 800;
	tick();
	CHECK(o.input_ma == 1000 && o.charge_ma == 1500);
	in.charger_temp = 771;
	ticks(5);
	CHECK(o.input_ma == 1000 && o.charge_ma == 1500);
	in.charger_temp = 770;
	tick();
	/* The gauge still shows more than the 1500 mA of before. */
	CHECK(o.input_ma == 2000 && o.charge_ma == 2000);
	tick();
	CHECK(o.input_ma == 2200);
	/* The input sags: down from where it was, and never up again. */
	fast();
	in.aicl = true;
	for (i = 1; i <= 3; i++) {
		tick();
		CHECK(o.input_ma == 3000 - 100 * i && o.next_ms == 1000);
	}
	in.aicl = false;
	ticks(100);
	CHECK(o.input_ma == 2700);
	in.offers_3a = false;
	tick();
	in.offers_3a = true;
	ticks(20);
	CHECK(o.input_ma == 2700);
	in.supply = false;
	tick();
	in.supply = true;
	ticks(20);
	CHECK(o.input_ma == 3000);
}

/* Battery and charger both warm: little input until the battery is at 38. */
static void mix(void)
{
	start();
	in.charger_temp = 594;
	temp_to(415);
	CHECK(o.input_ma == 2000 && o.charge_ma == 1800);
	in.charger_temp = 595;
	tick();
	CHECK(o.input_ma == 730);
	in.charger_temp = 400;
	temp_to(385);
	CHECK(o.reason == SM5705_CHARGING && o.input_ma == 730);
	temp_to(380);
	CHECK(o.input_ma == 2000);
}

static void offers(void)
{
	/* 5 V 3 A, as source capabilities with 5 objects; then a request for 1. */
	static const struct usb_source pd = {
		.ok = true, .state = { 21, 0, 0, 0x99 }, .devt = { 0x40 },
		.caps = { 0x61, 0x51, 0, 0, 0x2c, 0x91, 0x01, 0x08 },
		.request = { 0x42, 0x10, 0, 0, 0x2c, 0xb1, 0x04, 0x10 },
	};
	struct usb_source s = pd;
	const char *why;
	int i;

	start();
	CHECK(usb_source_pdo_ma(pd.caps) == 3000 && usb_source_position(pd.request) == 1);
	CHECK(usb_source_offers_3a(&s, &why));
	s.ok = false;
	CHECK(!usb_source_offers_3a(&s, &why));
	/* 5 V 2 A: the pull-up still says 10k. */
	s = pd;
	s.caps[4] = 0xc8;
	s.caps[5] = 0x90;
	CHECK(usb_source_pdo_ma(s.caps) == 2000 && !usb_source_offers_3a(&s, &why));
	/* 9 V in the first place, no list, a contract for the second object. */
	s = pd;
	s.caps[5] = 0xd1;
	s.caps[6] = 0x02;
	CHECK(!usb_source_offers_3a(&s, &why));
	s = pd;
	memset(s.caps, 0, sizeof(s.caps));
	CHECK(!usb_source_offers_3a(&s, &why));
	s = pd;
	s.request[7] = 0x20;
	CHECK(!usb_source_offers_3a(&s, &why));
	/* No Power Delivery: the pull-up alone, and only 10k. */
	for (i = 0; i < 256; i++) {
		s = pd;
		memset(s.caps, 0, sizeof(s.caps));
		s.state[0] = 17;
		s.state[3] = i;
		CHECK(usb_source_offers_3a(&s, &why) == ((i & 0x7b) == 0x19));
	}
	/* Every other state, and every other kind of port. */
	for (i = 0; i < 256; i++) {
		s = pd;
		s.state[0] = i;
		CHECK(usb_source_offers_3a(&s, &why) == (i == 17 || i == 21));
		s = pd;
		s.devt[0] = i;
		CHECK(usb_source_offers_3a(&s, &why) == (i == 0x40));
		s = pd;
		s.devt[2] = i;
		CHECK(usb_source_offers_3a(&s, &why) == (i == 0));
	}
}

static void stop_that_fails(void)
{
	start();
	in.vbat_mv = 4100;
	temp_to(410);
	CHECK(!o.enable && o.input_ma == 2000);
	in.ibat_ma = 1500;
	tick();
	CHECK(!o.enable && o.input_ma == 100 && o.charge_ma == 200);
	in.ibat_ma = 0;
	tick();
	CHECK(o.input_ma == 100);
}

static void tables(void)
{
	int i, n = sizeof(sm5705_battery_therm) / sizeof(sm5705_battery_therm[0]);

	start();
	CHECK(n == 23);
	CHECK(sizeof(sm5705_charger_therm) == sizeof(sm5705_battery_therm));
	for (i = 0; i < n; i++) {
		int t = sm5705_battery_therm[i].temp;
		int a = sm5705_battery_therm[i].adc, c = sm5705_charger_therm[i].adc;

		CHECK(t == 900 - 50 * i && sm5705_charger_therm[i].temp == t);
		CHECK(sm5705_therm(sm5705_battery_therm, n, a) == t);
		CHECK(abs(a - t * 100) <= 1400 && abs(c - t * 100) <= 2100);
	}
	/* Half way between 45 and 40. */
	CHECK(sm5705_therm(sm5705_battery_therm, n, 43202) == 425);
	for (i = -40000; i < 125000; i += 7)
		CHECK(sm5705_therm(sm5705_battery_therm, n, i) <=
		      sm5705_therm(sm5705_battery_therm, n, i + 7));
}

static int roll(int n)
{
	static unsigned int seed = 1;

	seed = seed * 1103515245u + 12345u;
	return (int)(seed >> 16) % n;
}

/* Whatever comes in: never above the limits, never on when it must be off. */
static void any_input(void)
{
	static const int temps[] = { -200, -10, 0, 30, 50, 120, 250, 405, 410, 460, 500, 900 };
	long i, good = 0;
	int most = 0;

	start();
	for (i = 0; i < 3000000; i++) {
		in.now_ms += o.next_ms ? o.next_ms : 1;
		in.supply = roll(50) != 0;
		in.overvoltage = roll(200) == 0;
		in.aicl = roll(500) == 0;
		in.done = roll(9) == 0;
		in.battery_temp_ok = roll(30) != 0;
		if (roll(4) == 0)
			in.battery_temp = temps[roll(12)];
		in.charger_temp_ok = roll(30) != 0;
		in.charger_temp = roll(1100) - 200;
		in.gauge_ok = roll(30) != 0;
		in.vbat_mv = 3000 + roll(1400);
		in.ibat_ma = roll(4000) - 1500;
		in.cycles = roll(1200) - 1;
		in.write_failed = roll(40) == 0;
		in.offers_3a = roll(40) != 0;
		o = sm5705_decide(&p, &in);
		CHECK(o.input_ma >= 100 && o.input_ma <= 3000);
		CHECK(o.charge_ma >= 200 && o.charge_ma <= 3000);
		most = o.input_ma > most ? o.input_ma : most;
		if (!in.offers_3a || in.write_failed || !in.charger_temp_ok ||
		    in.charger_temp >= 800 || !in.battery_temp_ok || !in.gauge_ok ||
		    in.battery_temp >= 410 || in.battery_temp <= 150 || !in.supply)
			CHECK(base());
		CHECK(o.float_mv == 4150 || o.float_mv == sm5705_age(in.cycles)->float_mv);
		CHECK(in.cycles >= 0 || o.float_mv <= 4240);
		good = in.supply && !in.overvoltage && in.battery_temp_ok && in.gauge_ok &&
		       in.charger_temp_ok && in.charger_temp > -200 &&
		       !in.write_failed && in.battery_temp > 50 && in.battery_temp < 410 ?
		       good + 1 : 0;
		CHECK(o.float_mv == 4150 || good >= 3);
		CHECK(o.next_ms == 1000 || o.next_ms == 10000);
		if (!in.supply && !in.overvoltage) {
			CHECK(o.charge_ma == 475);
			continue;
		}
		if (in.overvoltage)
			CHECK(!o.enable);
		if (in.battery_temp_ok && (in.battery_temp >= 500 || in.battery_temp <= 0))
			CHECK(!o.enable);
		if (in.battery_temp_ok && o.enable &&
		    (in.battery_temp >= 410 || in.battery_temp <= 50))
			CHECK(o.charge_ma <= 1800 && o.float_mv == 4150);
		if (!(in.battery_temp_ok && in.gauge_ok && in.charger_temp_ok &&
		      in.charger_temp > -200 && in.charger_temp < 900) && o.enable)
			CHECK(o.charge_ma == 475 && o.input_ma <= 475 && o.float_mv == 4150);
		if (!o.enable)
			CHECK(o.charge_ma == 200);
	}
	/* Or the rules above were never tried. */
	CHECK(most > 2400);
}

int main(void)
{
	limits();
	warm();
	cold();
	sensors();
	voltage();
	first_reading();
	lost_while_stopped();
	charger_sensor();
	full();
	ages();
	budget();
	source();
	three_amps();
	mix();
	offers();
	stop_that_fails();
	tables();
	any_input();
	puts("charger policy: ok");
	return 0;
}

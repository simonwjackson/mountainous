/* The pen charging and the power of wacom_w9021.c against a simulated
 * digitizer: what it sends, when, and when it is off. The driver's own source, with the kernel stubbed. */
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stddef.h>

typedef uint8_t u8;
typedef int8_t s8;
typedef int irqreturn_t;
#define IRQ_HANDLED 1
#define BIT(n) (1u << (n))
#define MSEC_PER_SEC 1000
#define module_param(a, b, c)
#define MODULE_PARM_DESC(a, b)
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x, v) ((x) = (v))
#define container_of(p, t, m) ((t *)((char *)(p) - offsetof(t, m)))
#define guard(x) (void)
#define swap(a, b) do { int t_ = a; a = b; b = t_; } while (0)
#define dev_info(d, ...) ((void)(d))
#define dev_warn(d, ...) ((void)(d))
#define dev_warn_ratelimited(d, ...) ((void)(d))
#define dev_err_ratelimited(d, ...) ((void)(d))
#define msecs_to_jiffies(m) (m)
#define usleep_range(a, b)
#define dev_err(d, ...) ((void)(d))
#define time_before(a, b) ((long)((a) - (b)) < 0)
#define jiffies ((unsigned long)now)
enum { ABS_X, ABS_Y, ABS_PRESSURE, ABS_DISTANCE, ABS_TILT_X, ABS_TILT_Y, BTN_TOUCH,
       BTN_STYLUS, BTN_TOOL_PEN, BTN_TOOL_RUBBER, SW_PEN_INSERTED };
struct device { int x; };
struct i2c_client { struct device dev; int irq; };
struct input_dev { int sw; };
struct regulator;
struct drm_panel_follower { int x; };
struct drm_panel_follower_funcs { int (*panel_prepared)(struct drm_panel_follower *); int (*panel_unpreparing)(struct drm_panel_follower *); };
struct gpio_desc { int value; };
struct mutex { int x; };
struct work_struct { bool queued, disabled; };
struct delayed_work { struct work_struct work; long at; bool disabled; };
struct touchscreen_properties { bool invert_x, invert_y, swap_x_y; };
static int system_percpu_wq;

static long now;
static int irq_off, pdct_off;
static bool vdd;
static int powered_up;
enum { CLIENT_IRQ = 1, PDCT_IRQ };
/* the digitizer: commands with their time, and when its coil stops */
static struct { u8 cmd; long at; } sent[64];
static int count;
static long coil_until;
static bool dead, no_pen_found;
static u8 packet[17];

static int i2c_master_send(struct i2c_client *c, const u8 *b, int n)
{
	assert(vdd);
	if (dead)
		return -ENXIO;
	if (*b == 0xee) {
		assert(irq_off == 1);
		memset(packet, 0, sizeof(packet));
		packet[0] = 14; packet[1] = 6;
		packet[2] = coil_until > now ? 4 : 0;
		return n;
	}
	sent[count].cmd = *b;
	sent[count++].at = now;
	if (*b == 0xeb && !no_pen_found)
		coil_until = now + 60000;
	if (*b == 0xed)
		coil_until = now;
	return n;
}
static int i2c_master_recv(struct i2c_client *c, u8 *b, int n) { memcpy(b, packet, n > 17 ? 17 : n); return n; }
static int *depth(int i) { assert(i == CLIENT_IRQ || i == PDCT_IRQ); return i == CLIENT_IRQ ? &irq_off : &pdct_off; }
static void disable_irq(int i) { assert(i == CLIENT_IRQ); ++*depth(i); }
static void disable_irq_nosync(int i) { ++*depth(i); }
static void enable_irq(int i) { --*depth(i); assert(*depth(i) >= 0); }
static void msleep(int ms) { now += ms; }
static int gpiod_get_value_cansleep(struct gpio_desc *g) { return g->value; }
static void input_report_switch(struct input_dev *i, int c, int v) { i->sw = v; }
static void input_report_abs(struct input_dev *i, int c, int v) { }
static void input_report_key(struct input_dev *i, int c, int v) { }
static void input_sync(struct input_dev *i) { }
static void touchscreen_report_pos(struct input_dev *i, void *p, int x, int y, bool m) { }
static int get_unaligned_be16(const u8 *p) { return p[0] << 8 | p[1]; }
static void regulator_disable(void *r) { assert(vdd); vdd = false; coil_until = now; }
static int regulator_enable(void *r) { assert(!vdd); vdd = true; powered_up++; return 0; }
static void schedule_work(struct work_struct *w) { if (!w->disabled) w->queued = true; }
static void disable_work_sync(struct work_struct *w) { w->queued = false; w->disabled = true; }
static void enable_work(struct work_struct *w) { w->disabled = false; }
static void enable_delayed_work(struct delayed_work *w) { w->disabled = false; }
static void mod_delayed_work(int q, struct delayed_work *w, long d) { if (!w->disabled) w->at = now + d; }
static void schedule_delayed_work(struct delayed_work *w, long d) { if (!w->disabled && w->at < 0) w->at = now + d; }
static void disable_delayed_work_sync(struct delayed_work *w) { w->at = -1; w->disabled = true; }

#include "driver.c"

static struct i2c_client client = { .irq = CLIENT_IRQ };
static struct input_dev input;
static struct gpio_desc pin;
static struct w9021 w;

static void fresh(int in)
{
	memset(&w, 0, sizeof(w));
	w.client = &client; w.input = &input; w.pdct = &pin; w.pen_work.at = -1;
	pin.value = in; now = 0; count = 0; coil_until = 0;
	dead = no_pen_found = false; charge = true; input.sw = 0;
	/* as at the end of probe: on, the pin's interrupt off */
	w.pdct_irq = PDCT_IRQ; w.screen_on = true; w.powered = vdd = true;
	irq_off = 0; pdct_off = 1; powered_up = 0; w.look_at = W9021_PEN_FIRST_MS;
	schedule_delayed_work(&w.pen_work, W9021_PEN_FIRST_MS);
}

static void run(long until)
{
	if (w.screen_work.queued) {
		w.screen_work.queued = false;
		w9021_screen_work(&w.screen_work);
	}
	while (w.pen_work.at >= 0 && w.pen_work.at <= until) {
		now = w.pen_work.at;
		w.pen_work.at = -1;
		w9021_pen_work(&w.pen_work.work);
		assert(irq_off == !vdd && pdct_off == !w.pdct_valid && w.powered == vdd);
	}
	now = until;
}

static void pen(int in) { pin.value = in; if (!pdct_off) w9021_pdct_irq(0, &w); }
static void screen(bool on)
{
	(on ? w9021_panel_funcs.panel_prepared : w9021_panel_funcs.panel_unpreparing)(&w.panel);
	run(now);
}

static int starts(void) { int n = 0; for (int i = 0; i < count; i++) n += sent[i].cmd == 0xeb; return n; }

int main(void)
{
	/* No pen: not one command. */
	fresh(0); run(3600000); assert(!count && !input.sw);
	/* An unreadable pin is no pen. */
	fresh(-EIO); run(3600000); assert(!count && !input.sw);

	/* In its holder from the start: ten minutes, then a stop, then nothing. */
	fresh(1); run(4 * 3600000L);
	assert(input.sw && starts() == 10 && count == 11);
	assert(sent[0].at == 5000 && sent[9].at - sent[0].at == 9 * 60000);
	assert(sent[10].cmd == 0xed && sent[10].at - sent[0].at == 600000);

	/* Taken out while it charges: the coil is off at once. */
	fresh(1); run(100000); assert(coil_until > now);
	pen(0); run(now); assert(coil_until <= now && !input.sw && sent[count - 1].cmd == 0xed);
	int n = count; run(3600000); assert(count == n);
	/* Put back: one second to settle, and a new ten minutes. */
	pen(1); run(now + 999); assert(count == n && input.sw);
	run(now + 3600000); assert(count == n + 11);
	/* A short touch of the holder starts nothing. */
	fresh(0); run(10000); pen(1); run(now + 500); pen(0); run(now + 100000); assert(!count);
	/* An edge without a change does nothing. */
	fresh(1); run(100000); n = count; pen(1); run(now); assert(count == n);

	/* The chip does not confirm the charge: stop after one second, no retry. */
	fresh(1); no_pen_found = true; run(3600000);
	assert(count == 2 && sent[1].cmd == 0xed && sent[1].at - sent[0].at == 1000);
	/* The bus is dead: no endless tries. */
	fresh(1); dead = true; run(3600000); assert(!count && w.pen_work.at < 0);

	/* Nobody runs any more (a crash): the coil stops within the minute. */
	fresh(1); run(70000); assert(coil_until - now <= 60000);

	/* Switched off by the user. */
	fresh(1); charge = false; run(3600000); assert(!count && input.sw);
	fresh(1); run(100000); charge = false; run(3600000);
	assert(sent[count - 1].cmd == 0xed && starts() == 2);

	/* The chip switches charging off: stop; enable it at the next insertion. */
	fresh(1); run(100000);
	memset(packet, 0, sizeof(packet)); packet[0] = 13; packet[4] = 0x10; packet[5] = 0x11;
	w9021_irq(0, &w); run(now); assert(sent[count - 1].cmd == 0xed);
	n = count; run(3600000); assert(count == n);
	pen(0); run(now); pen(1); run(now + 3600000);
	assert(sent[n].cmd == 0xe9 && sent[n + 1].cmd == 0xeb);
	assert(sent[n + 1].at - sent[n].at == 1000 && sent[count - 1].cmd == 0xed);

	/* Suspend and removal: the coil goes off, and nothing runs after that. */
	fresh(1); run(100000); w9021_stop(&w); assert(!vdd);
	assert(coil_until <= now && sent[count - 1].cmd == 0xed);
	n = count; run(3600000); assert(count == n);

	/* The screen goes off without a charge: no power at once, and for hours. */
	fresh(0); run(10000); assert(vdd);
	screen(false); assert(!vdd); run(now + 8 * 3600000L); assert(!vdd && !powered_up && !count);
	screen(true); assert(vdd && powered_up == 1); run(now + 10000); assert(!pdct_off && !irq_off);
	/* The panel is off when the driver starts. */
	fresh(1); w.screen_on = false; schedule_work(&w.screen_work);
	run(3600000); assert(!vdd && !count);

	/* A charge that runs may end, all ten minutes of it. Then no power. */
	fresh(1); run(100000); screen(false); assert(vdd && coil_until > now);
	run(604999); assert(vdd); run(606000);
	assert(!vdd && starts() == 10 && sent[count - 1].cmd == 0xed);
	/* The pen stayed there: each new light charges nothing, though the chip
	 * needs a moment to find the pen and its pin is low meanwhile. */
	n = count;
	for (int i = 0; i < 5; i++) {
		pin.value = 0; screen(true); run(now + 2000); pen(1); run(now + 60000);
		assert(count == n && input.sw); screen(false); assert(!vdd);
	}
	/* Taken out in the dark during a charge: coil and power go off. */
	fresh(1); run(100000); screen(false); pen(0); run(now);
	assert(!vdd && sent[count - 1].cmd == 0xed && !input.sw);
	/* Put there in the dark: charged when the screen is on again. */
	fresh(0); run(10000); screen(false); pen(1); run(now + 100000); assert(!count);
	screen(true); run(now + 3600000); assert(starts() == 10);
	/* Dark and light again during a charge: it goes on, no new power-up. */
	fresh(1); run(100000); screen(false); screen(true); run(3600000);
	assert(starts() == 10 && !powered_up && vdd);
	/* Dark within the second before the charge: it starts with the screen. */
	fresh(0); run(10000); pen(1); run(now + 500); screen(false); run(now + 100000);
	assert(!vdd && !count); screen(true); run(now + 3600000); assert(starts() == 10);
	/* Nothing early: a work that was waiting for the lock at power-on. */
	fresh(0); run(10000); screen(false); w.screen_on = true; schedule_work(&w.screen_work);
	run(now); mod_delayed_work(0, &w.pen_work, 0); run(now); assert(pdct_off == 1);
	run(now + 6000); assert(!pdct_off);
	/* Suspend with the screen off, and back. */
	fresh(0); run(10000); screen(false); w9021_stop(&w); w9021_enable_works(&w);
	schedule_work(&w.screen_work); run(now + 10000); assert(!vdd);
	screen(true); run(now + 10000); assert(vdd && !pdct_off && !irq_off);
	/* Suspend with the screen on, the panel untouched. */
	w9021_stop(&w); assert(!vdd); w9021_enable_works(&w);
	schedule_work(&w.screen_work); run(now + 10000); assert(vdd && !pdct_off && !irq_off);

	puts("pen charging and power: all cases pass");
	return 0;
}

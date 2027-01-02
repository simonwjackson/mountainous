/* Charges the Tab S6 by battery temperature until the kernel does it.
 *
 * The same policy as the kernel driver (sm5705-charger-policy.h), with what
 * user space can reach: the SM5705 over i2c-dev, the thermistors of pm8150l
 * over IIO (thermistors.dts adds them) and the charge enable pin. It replaces
 * Korri's tabs6-charge.sh, which raised the limits and looked at nothing.
 *
 *   tabs6-charged          runs
 *   tabs6-charged --safe   475 mA, 4.15 V and out, for when nobody watches
 *
 * It leaves top-off, auto-stop and AICL as it finds them. On 2027-01-01 the chip
 * had Samsung's values there: 350 mA, on, 4.5 V. The chip keeps its registers
 * when the cable moves, so every limit is set up as well as down.
 *
 * More than 2 A only from a source that offers 3 A at 5 V (usb-source.h). That
 * comes from the s2mm005, by reads alone; its kernel driver goes on beside it.
 */
#include <errno.h>
#include <fcntl.h>
#include <glob.h>
#include <libgen.h>
#include <limits.h>
#include <linux/gpio.h>
#include <linux/i2c-dev.h>
#include <linux/i2c.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#include "battery-cycles.h"
#include "sm5705-charger-policy.h"
#include "usb-source.h"

#define COUNT(a) ((int)(sizeof(a) / sizeof((a)[0])))
#define HOLD "/run/tabs6-charge-2a"	/* while it exists, never above 2 A */
#define COUNT_FILE "/var/lib/tabs6-charge/charged-mah"
/* There was a count once. Beside the directory, so that it outlives it. */
#define COUNTED_FILE "/var/lib/tabs6-charge-counted"
#define ENABLE_PIN 143	/* low charges: stock's battery,chg_gpio_en */

static const char *sys = "/sys";

static bool read_int(const char *pattern, int *value)
{
	char path[PATH_MAX], *end, text[64] = "";
	bool ok = false;
	glob_t found;
	FILE *f;
	long v;

	snprintf(path, sizeof(path), "%s/%s", sys, pattern);
	if (glob(path, 0, NULL, &found))
		return false;
	f = found.gl_pathc == 1 ? fopen(found.gl_pathv[0], "r") : NULL;
	globfree(&found);
	if (!f)
		return false;
	if (fgets(text, sizeof(text), f)) {
		errno = 0;
		v = strtol(text, &end, 10);
		ok = !errno && end != text && (*end == '\n' || !*end) &&
		     v >= INT_MIN && v <= INT_MAX;
		*value = (int)v;
	}
	fclose(f);
	return ok;
}

#ifdef FAKE_CHIP
/* The test's chip: one file for each register, and one for the pin. */
static int chip_file(const char *name, int value)
{
	char path[PATH_MAX];
	FILE *f;
	int v = -1;

	snprintf(path, sizeof(path), "%s/chip/%s", sys, name);
	f = fopen(path, value < 0 ? "r" : "w");
	if (!f)
		return -1;
	if (value < 0) {
		if (fscanf(f, "%i", &v) != 1)
			v = -1;
	} else {
		v = fprintf(f, "%d\n", value) < 0 ? -1 : 0;
	}
	return fclose(f) ? -1 : v;
}

static int reg_read(int reg)
{
	char name[8];

	snprintf(name, sizeof(name), "%02x", reg);
	return chip_file(name, -1);
}

/* Keeps the order of the writes. A register with a "stuck" file keeps its value. */
static int reg_write(int reg, int value)
{
	char name[16], path[PATH_MAX];
	FILE *f;

	snprintf(path, sizeof(path), "%s/chip/writes", sys);
	f = fopen(path, "a");
	if (!f || fprintf(f, "%02x %d\n", reg, value) < 0 || fclose(f))
		return -1;
	snprintf(name, sizeof(name), "stuck-%02x", reg);
	if (chip_file(name, -1) >= 0)
		return 0;
	snprintf(name, sizeof(name), "%02x", reg);
	return chip_file(name, value);
}

/* The other two chips: a file with the bytes in hex for each register. */
static bool source_read(bool muic, int reg, unsigned char *buf, int n)
{
	char path[PATH_MAX];
	bool ok = true;
	int i;
	FILE *f;

	snprintf(path, sizeof(path), "%s/chip/%s-%04x", sys, muic ? "muic" : "s2mm005", reg);
	f = fopen(path, "r");
	if (!f)
		return false;
	for (i = 0; i < n && ok; i++)
		ok = fscanf(f, "%2hhx", &buf[i]) == 1;
	fclose(f);
	return ok;
}

static int set_enable(bool on)
{
	return chip_file("pin", !on);
}

static int open_chip(void)
{
	return 0;
}
#else
static int bus = -1, source_bus = -1, pin = -1;

static int smbus(int direction, int reg, union i2c_smbus_data *data)
{
	struct i2c_smbus_ioctl_data args = {
		.read_write = direction,
		.command = reg,
		.size = I2C_SMBUS_BYTE_DATA,
		.data = data,
	};

	return ioctl(bus, I2C_SMBUS, &args);
}

static int reg_read(int reg)
{
	union i2c_smbus_data data;

	return smbus(I2C_SMBUS_READ, reg, &data) < 0 ? -1 : data.byte;
}

static int reg_write(int reg, int value)
{
	union i2c_smbus_data data = { .byte = value };

	return smbus(I2C_SMBUS_WRITE, reg, &data);
}

/* The line stays ours while we run. The first request makes it an output. */
static int set_enable(bool on)
{
	struct gpio_v2_line_values values = { .bits = !on, .mask = 1 };
	struct gpio_v2_line_request request = {
		.offsets = { ENABLE_PIN },
		.consumer = "tabs6-charged",
		.num_lines = 1,
		.config = {
			.flags = GPIO_V2_LINE_FLAG_OUTPUT,
			.num_attrs = 1,
			.attrs = { {
				.attr = {
					.id = GPIO_V2_LINE_ATTR_ID_OUTPUT_VALUES,
					.values = !on,
				},
				.mask = 1,
			} },
		},
	};
	struct gpiochip_info info;
	glob_t chips;
	size_t i;
	int fd;

	if (pin >= 0)
		return ioctl(pin, GPIO_V2_LINE_SET_VALUES_IOCTL, &values);
	if (glob("/dev/gpiochip*", 0, NULL, &chips))
		return -1;
	for (i = 0; i < chips.gl_pathc && pin < 0; i++) {
		fd = open(chips.gl_pathv[i], O_RDWR | O_CLOEXEC);
		if (fd < 0)
			continue;
		if (!ioctl(fd, GPIO_GET_CHIPINFO_IOCTL, &info) &&
		    !strcmp(info.label, "3100000.pinctrl") &&
		    !ioctl(fd, GPIO_V2_GET_LINE_IOCTL, &request))
			pin = request.fd;
		close(fd);
	}
	globfree(&chips);
	return pin < 0 ? -1 : 0;
}

/* The adapter by its controller in the device tree, never by number. */
static int open_bus(const char *controller)
{
	char node[PATH_MAX], path[PATH_MAX];
	glob_t buses;
	int fd = -1;
	size_t i;

	if (glob("/sys/bus/i2c/devices/i2c-*", 0, NULL, &buses))
		return -1;
	for (i = 0; i < buses.gl_pathc && fd < 0; i++) {
		snprintf(path, sizeof(path), "%s/of_node", buses.gl_pathv[i]);
		if (!realpath(path, node) || strcmp(basename(node), controller))
			continue;
		snprintf(path, sizeof(path), "/dev/%s", basename(buses.gl_pathv[i]));
		fd = open(path, O_RDWR | O_CLOEXEC);
	}
	globfree(&buses);
	return fd;
}

static int open_chip(void)
{
	bus = open_bus("i2c@890000");
	/* Without force: a kernel driver at this address owns it. */
	if (bus >= 0 && ioctl(bus, I2C_SLAVE, 0x49)) {
		perror("SM5705 at 0x49");
		close(bus);
		bus = -1;
	}
	return bus < 0 ? -1 : 0;
}

/* One combined read, as the s2mm005 driver does it: the only bytes that go out
 * are the register's address. Without a bus there is no 3 A, nothing worse.
 */
static bool source_read(bool muic, int reg, unsigned char *buf, int n)
{
	unsigned char wide[] = { reg >> 8, reg }, narrow[] = { reg };
	struct i2c_msg msgs[] = {
		{ .addr = muic ? 0x25 : 0x33, .len = muic ? 1 : 2, .buf = muic ? narrow : wide },
		{ .addr = muic ? 0x25 : 0x33, .flags = I2C_M_RD, .len = n, .buf = buf },
	};
	struct i2c_rdwr_ioctl_data data = { .msgs = msgs, .nmsgs = 2 };

	if (!muic && source_bus < 0)
		source_bus = open_bus("i2c@c94000");
	return ioctl(muic ? bus : source_bus, I2C_RDWR, &data) == 2;
}
#endif

#ifdef STEPPED_CLOCK
/* The test's clock: each wait ends with a line from it. */
static unsigned long now_ms;

static void wait_ms(unsigned int ms)
{
	printf("next %u\n", ms);
	fflush(stdout);
	if (getchar() == EOF)
		exit(0);
	now_ms += ms;
}

static unsigned long clock_ms(void)
{
	return now_ms;
}
#else
static void wait_ms(unsigned int ms)
{
	struct timespec t = { ms / 1000, (ms % 1000) * 1000000L };

	nanosleep(&t, NULL);
}

static unsigned long clock_ms(void)
{
	struct timespec t;

	clock_gettime(CLOCK_BOOTTIME, &t);
	return t.tv_sec * 1000UL + t.tv_nsec / 1000000;
}
#endif

/* Tells systemd that one whole round is done (sd_notify, WATCHDOG=1). */
static void round_done(void)
{
	static const char message[] = "WATCHDOG=1";
	struct sockaddr_un to = { .sun_family = AF_UNIX };
	const char *path = getenv("NOTIFY_SOCKET");
	size_t length = path ? strlen(path) : 0;
	int fd;

	if (!length || length >= sizeof(to.sun_path))
		return;
	memcpy(to.sun_path, path, length);
	if (path[0] == '@')
		to.sun_path[0] = '\0';
	fd = socket(AF_UNIX, SOCK_DGRAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
	if (fd < 0)
		return;
	if (sendto(fd, message, sizeof(message) - 1, MSG_NOSIGNAL, (struct sockaddr *)&to,
		   offsetof(struct sockaddr_un, sun_path) + length) < 0)
		perror("watchdog");
	close(fd);
}

static int set_bits(int reg, int mask, int value)
{
	int old = reg_read(reg), now;

	if (old < 0)
		return -1;
	if ((old & mask) == value)
		return 0;
	if (reg_write(reg, (old & ~mask) | value))
		return -1;
	now = reg_read(reg);
	if (now < 0 || (now & mask) != value) {
		fprintf(stderr, "register 0x%02x is 0x%02x, wanted 0x%02x/0x%02x\n",
			reg, now, value, mask);
		return -1;
	}
	return 0;
}

/* What goes down is written before what goes up, and each is read back. */
static int set_limits(int input_ma, int charge_ma, int float_mv)
{
	const struct { int reg, mask, code; } limits[] = {
		{ 0x12, 0x3f, sm5705_float_code(float_mv) },
		{ 0x10, 0x3f, sm5705_charge_code(charge_ma) },
		{ 0x0d, 0x7f, sm5705_input_code(input_ma) },
	};
	int up, i, now;

	for (up = 0; up < 2; up++) {
		for (i = 0; i < COUNT(limits); i++) {
			now = reg_read(limits[i].reg);
			if (now < 0)
				return -1;
			if (((now & limits[i].mask) < limits[i].code) == up &&
			    set_bits(limits[i].reg, limits[i].mask, limits[i].code))
				return -1;
		}
	}
	return 0;
}

static bool therm(const char *file, const struct sm5705_therm_point *table, int n, int *temp)
{
	int adc;

	if (!read_int(file, &adc))
		return false;
	*temp = sm5705_therm(table, n, adc);
	return true;
}

/* A file of ours; the test and a false /sys get their own. */
static const char *own(char *path, const char *name)
{
	snprintf(path, PATH_MAX, "%s%s", strcmp(sys, "/sys") ? sys : "", name);
	return path;
}

/* Whole mAh that went into the battery since 2027-01-01; below 0 is unknown. */
static long charged_mah;
static long long part_mams;	/* below one mAh, in mA x ms */
static long saved_mah;

static void count_mark(void)
{
	char path[PATH_MAX];
	FILE *f;

	if (!access(own(path, COUNTED_FILE), F_OK))
		return;
	f = fopen(path, "w");
	if (!f || fclose(f))
		perror(COUNTED_FILE);
}

/* No file is a count of 0 only before the first one was ever written: when the
 * mark is surely not there either.
 */
static void count_load(void)
{
	char path[PATH_MAX], mark[PATH_MAX], text[32] = "", *end;
	FILE *f = fopen(own(path, COUNT_FILE), "r");

	if (f) {
		charged_mah = fgets(text, sizeof(text), f) ? strtol(text, &end, 10) : -1;
		if (charged_mah < 0 || end == text || *end != '\n' || charged_mah > 1000000000)
			charged_mah = -1;
		fclose(f);
		count_mark();
	} else if (errno != ENOENT || !access(own(mark, COUNTED_FILE), F_OK) ||
		   errno != ENOENT) {
		charged_mah = -1;
	}
	saved_mah = charged_mah;
	if (charged_mah < 0)
		fprintf(stderr, "no count in %s: charging as an old battery\n", path);
	printf("battery: %d cycles, full at %d mV\n", battery_cycles(charged_mah),
	       sm5705_age(battery_cycles(charged_mah))->float_mv);
}

/* Replaces the file. Without fsync: a slow disk must not hold up the charger. */
static void count_save(void)
{
	char path[PATH_MAX], fresh[PATH_MAX];
	bool ok;
	FILE *f;

	saved_mah = charged_mah;
	f = fopen(own(fresh, COUNT_FILE ".new"), "w");
	ok = f && fprintf(f, "%ld\n", charged_mah) > 0;
	if (f && fclose(f))
		ok = false;
	if (!ok || rename(fresh, own(path, COUNT_FILE)))
		perror(COUNT_FILE);
	else
		count_mark();	/* after the count: never a mark alone */
}

static void count(const struct sm5705_chg_input *in)
{
	static unsigned long last_ms;
	unsigned long passed = in->now_ms - last_ms;

	last_ms = in->now_ms;
	if (charged_mah < 0)
		return;
	/* The first round, and one after a long stop, have no time to count. */
	if (in->supply && in->gauge_ok && in->ibat_ma > 0 && passed <= 60000)
		part_mams += (long long)in->ibat_ma * passed;
	charged_mah += part_mams / 3600000;
	part_mams %= 3600000;
	if (charged_mah - saved_mah >= BATTERY_SAVE_MAH ||
	    (!in->supply && charged_mah > saved_mah))
		count_save();
}

static bool offers_3a(const char **why)
{
	struct usb_source s = { 0 };
	int cntl7 = reg_read(0x15);
	char hold[PATH_MAX];

	*why = "held at 2 A by " HOLD;
	if (!access(own(hold, HOLD), F_OK))
		return false;
	s.ok = source_read(true, SM5705_MUIC_DEVT1, s.devt, sizeof(s.devt)) &&
	       source_read(false, S2MM005_FUNC_STATE, s.state, sizeof(s.state));
	if (s.ok && s.state[0] == S2MM005_SNK_READY)
		s.ok = source_read(false, S2MM005_RX_SRC_CAPA, s.caps, sizeof(s.caps)) &&
		       source_read(false, S2MM005_TX_REQUEST, s.request, sizeof(s.request));
	if (!usb_source_offers_3a(&s, why))
		return false;
	/* On, at 4.5 V. Without it a sagging input goes unseen. */
	*why = "3 A, but AICL is off";
	if (cntl7 < 0 || (cntl7 & 0xe0) != 0x20)
		return false;
	usb_source_offers_3a(&s, why);
	return true;
}

/* Between two rounds above 2 A: is everything still as the last one found it? */
static bool steady(void)
{
	int status1 = reg_read(0x08), status2 = reg_read(0x09), cntl = reg_read(0x0c);
	const char *why;

	return status1 >= 0 && status2 >= 0 && cntl >= 0 && (status1 & 0x05) == 0x01 &&
	       !(status2 & 0x01) && (cntl & 7) == 5 && offers_3a(&why);
}

static void wait_round(const struct sm5705_chg_output *out)
{
	unsigned int ms;

	if (out->input_ma <= SM5705_BASE_MA) {
		wait_ms(out->next_ms);
		return;
	}
	for (ms = 0; ms < out->next_ms; ms += SM5705_FAST_POLL_MS) {
		wait_ms(SM5705_FAST_POLL_MS);
		if (!steady())
			return;
	}
}

/* False when the chip does not answer. */
static bool sample(struct sm5705_chg_input *in, bool *charge_mode)
{
	int status1 = reg_read(0x08), status2 = reg_read(0x09), cntl = reg_read(0x0c);
	const char *why = "no cable";
	static const char *said;
	int uv, ua;

	memset(in, 0, sizeof(*in));
	if (status1 < 0 || status2 < 0 || cntl < 0)
		return false;
	*charge_mode = (cntl & 7) == 5;
	in->now_ms = clock_ms();
	in->cycles = battery_cycles(charged_mah);
	in->supply = (status1 & 0x01) && *charge_mode;
	in->overvoltage = status1 & 0x04;
	in->aicl = status2 & 0x01;
	in->done = status2 & 0x40;
	in->battery_temp_ok = therm("bus/iio/devices/iio:device*/in_temp*battery_therm_input",
				    sm5705_battery_therm, COUNT(sm5705_battery_therm),
				    &in->battery_temp);
	in->charger_temp_ok = therm("bus/iio/devices/iio:device*/in_temp*charger_therm_input",
				    sm5705_charger_therm, COUNT(sm5705_charger_therm),
				    &in->charger_temp);
	in->gauge_ok = read_int("class/power_supply/sm5705-fuelgauge/voltage_now", &uv) &&
		       read_int("class/power_supply/sm5705-fuelgauge/current_now", &ua);
	if (in->gauge_ok) {
		in->vbat_mv = uv / 1000;
		in->ibat_ma = ua / 1000;
	}
	in->offers_3a = in->supply && offers_3a(&why);
	if (!said || strcmp(said, why))
		printf("source: %s\n", why);
	said = why;
	return true;
}

static void report(const struct sm5705_chg_input *in, const struct sm5705_chg_output *out)
{
	printf("%s: input %d mA, battery %d mA, %d mV; battery %.1f C%s, charger %.1f C%s, %d mV, %d mA\n",
	       sm5705_reason(out->reason), out->input_ma, out->charge_ma, out->float_mv,
	       in->battery_temp / 10.0, in->battery_temp_ok ? "" : " (no reading)",
	       in->charger_temp / 10.0, in->charger_temp_ok ? "" : " (no reading)",
	       in->vbat_mv, in->ibat_ma);
	fflush(stdout);
}

int main(int argc, char **argv)
{
	struct sm5705_chg_policy policy = { 0 };
	struct sm5705_chg_output out = { 0 };
	bool have_out = false, failed = false;
	int last_temp = 0;

	if (getenv("TABS6_SYSFS"))
		sys = getenv("TABS6_SYSFS");
	if (open_chip()) {
		fprintf(stderr, "no SM5705 charger\n");
		return 1;
	}
	if (argc == 2 && !strcmp(argv[1], "--safe")) {
		int mode = reg_read(0x0c);

		/* The chip powers a USB device. Stock keeps the boost's voltage
		 * and current in other registers, but nothing says that these
		 * limits leave it alone.
		 */
		if (mode >= 0 && (mode & 7) == 7)
			return 0;
		if (!set_limits(SM5705_SAFE_MA, SM5705_SAFE_MA, SM5705_SWELL_FLOAT_MV))
			return 0;
		fprintf(stderr, "no safe limits, charging off\n");
		set_enable(false);
		return 1;
	}
	if (argc != 1) {
		fprintf(stderr, "usage: tabs6-charged [--safe]\n");
		return 2;
	}
	count_load();
	for (;;) {
		struct sm5705_chg_input in;
		struct sm5705_chg_output next;
		bool charge_mode;

		if (!sample(&in, &charge_mode)) {
			if (!failed)
				fprintf(stderr, "the SM5705 does not answer, charging off\n");
			/* Stopped is a whole round too. If not even the pin
			 * answers, let systemd start over. */
			failed = true;
			if (!set_enable(false))
				round_done();
			wait_ms(SM5705_FAST_POLL_MS);
			continue;
		}
		count(&in);
		in.write_failed = failed;
		next = sm5705_decide(&policy, &in);
		if (!have_out || next.reason != out.reason || next.float_mv != out.float_mv ||
		    next.input_ma != out.input_ma ||
		    abs(in.battery_temp - last_temp) >= 20) {
			report(&in, &next);
			last_temp = in.battery_temp;
		}
		/* While the chip sources VBUS it is not ours. */
		if (charge_mode) {
			bool pin_failed = !next.enable && set_enable(false);

			failed = set_limits(next.input_ma, next.charge_ma, next.float_mv);
			if (failed)
				set_enable(false);
			else if (next.enable)
				failed = set_enable(true);
			if (pin_failed || failed)
				fprintf(stderr, "not everything was set\n");
			/* Only what was read, decided, set and read back counts. */
			if (!pin_failed && !failed)
				round_done();
		} else {
			round_done();
		}
		out = next;
		have_out = true;
		wait_round(&next);
	}
}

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

#include "sm5705-charger-policy.h"

#define COUNT(a) ((int)(sizeof(a) / sizeof((a)[0])))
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

static int set_enable(bool on)
{
	return chip_file("pin", !on);
}

static int open_chip(void)
{
	return 0;
}
#else
static int bus = -1, pin = -1;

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
static int open_chip(void)
{
	char node[PATH_MAX], path[PATH_MAX];
	glob_t buses;
	size_t i;

	if (glob("/sys/bus/i2c/devices/i2c-*", 0, NULL, &buses))
		return -1;
	for (i = 0; i < buses.gl_pathc && bus < 0; i++) {
		snprintf(path, sizeof(path), "%s/of_node", buses.gl_pathv[i]);
		if (!realpath(path, node) || strcmp(basename(node), "i2c@890000"))
			continue;
		snprintf(path, sizeof(path), "/dev/%s", basename(buses.gl_pathv[i]));
		bus = open(path, O_RDWR | O_CLOEXEC);
		/* Without force: a kernel driver at this address owns it. */
		if (bus >= 0 && ioctl(bus, I2C_SLAVE, 0x49)) {
			perror("SM5705 at 0x49");
			close(bus);
			bus = -1;
		}
	}
	globfree(&buses);
	return bus < 0 ? -1 : 0;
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

/* False when the chip does not answer. */
static bool sample(struct sm5705_chg_input *in, bool *charge_mode)
{
	int status1 = reg_read(0x08), status2 = reg_read(0x09), cntl = reg_read(0x0c);
	int uv, ua;

	memset(in, 0, sizeof(*in));
	if (status1 < 0 || status2 < 0 || cntl < 0)
		return false;
	*charge_mode = (cntl & 7) == 5;
	in->now_ms = clock_ms();
	in->cycles = -1;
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
		in.write_failed = failed;
		next = sm5705_decide(&policy, &in);
		if (!have_out || next.reason != out.reason || next.float_mv != out.float_mv ||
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
		wait_ms(next.next_ms);
	}
}

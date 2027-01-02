// Leaves a trace of each start on flash, also of one that hangs or dies.
//
// A file of SLOTS slots, one per start, written in place with O_DIRECT and
// O_DSYNC: a line is on flash when the write returns, and no write waits for
// the file system's journal. Block 0 of a slot is the header, the rest is the
// kernel log and our own lines ("#").
//
//   start-trace run            the service
//   start-trace list FILE      one line per start, newest first
//   start-trace show FILE [N]  the trace of start N, or of the newest
#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/reboot.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <time.h>
#include <unistd.h>

#define BLOCK 4096
#define SLOT (512 * 1024)
#define SLOTS 16
#define ROOM (SLOT - BLOCK)
#define OURS (64 * 1024) /* kept free of kernel lines, for ours */
#define MAX_FORCED 2
#define KEEP_FREE (64L * 1024 * 1024) /* no new file on a disk with less */

struct head {
	long seq, rtc, forced, len;
	double rtc_up, first, last;
	char boot[40], state[16];
};

static struct head me, before;
static char *text, *block;
static long flushed;
static int ring = -1, pipes[2];
static volatile sig_atomic_t stop;

static const char *env(const char *name, const char *other)
{
	const char *v = getenv(name);
	return v && *v ? v : other;
}

static double up(void)
{
	struct timespec t;
	clock_gettime(CLOCK_BOOTTIME, &t);
	return t.tv_sec + t.tv_nsec / 1e9;
}

static void add(const char *s, long n, long limit)
{
	if (me.len + n > limit)
		return;
	memcpy(text + me.len, s, n);
	me.len += n;
}

__attribute__((format(printf, 1, 2))) static void note(const char *fmt, ...)
{
	char line[1024];
	int n = snprintf(line, sizeof line, "[%12.6f] # ", up());
	va_list ap;
	va_start(ap, fmt);
	n += vsnprintf(line + n, sizeof line - n - 1, fmt, ap);
	va_end(ap);
	if (n > (int)sizeof line - 2)
		n = sizeof line - 2;
	line[n++] = '\n';
	add(line, n, ROOM);
}

static int parse(const char *b, struct head *h)
{
	memset(h, 0, sizeof *h);
	return sscanf(b, "start-trace 1 seq=%ld boot=%39s state=%15s rtc=%ld rtc_up=%lf "
		      "first=%lf last=%lf forced=%ld len=%ld", &h->seq, h->boot, h->state,
		      &h->rtc, &h->rtc_up, &h->first, &h->last, &h->forced, &h->len) == 9 &&
	       h->len >= 0 && h->len <= ROOM && h->seq > 0;
}

/* The text first, then the header that says how much of it counts. */
static void flush(void)
{
	off_t at = (me.seq % SLOTS) * (off_t)SLOT;
	if (me.len > flushed) {
		long from = flushed / BLOCK * BLOCK, to = (me.len + BLOCK - 1) / BLOCK * BLOCK;
		if (pwrite(ring, text + from, to - from, at + BLOCK + from) != to - from) {
			perror("trace");
			return;
		}
		flushed = me.len;
	}
	me.last = up();
	memset(block, 0, BLOCK);
	snprintf(block, BLOCK, "start-trace 1 seq=%ld boot=%s state=%s rtc=%ld rtc_up=%.3f "
		 "first=%.3f last=%.3f forced=%ld len=%ld\n", me.seq, me.boot, me.state, me.rtc,
		 me.rtc_up, me.first, me.last, me.forced, me.len);
	if (pwrite(ring, block, BLOCK, at) != BLOCK)
		perror("header");
}

/* A new file, or none: a part of one would keep the last free space. */
static int fill(int fd, const char *path)
{
	struct statvfs fs;
	memset(text, 0, BLOCK);
	if (ftruncate(fd, 0) || fstatvfs(fd, &fs))
		return -1;
	if ((double)fs.f_bavail * fs.f_frsize < KEEP_FREE) {
		errno = ENOSPC;
		unlink(path);
		return -1;
	}
	for (long n = 0; n < SLOTS * (SLOT / BLOCK); n++)
		if (write(fd, text, BLOCK) != BLOCK) {
			unlink(path);
			return -1;
		}
	return fsync(fd);
}

static int open_ring(const char *path)
{
	struct stat st;
	int fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
	if (fd < 0)
		return -1;
	/* Written once, not only reserved: later writes change no metadata. */
	if (fstat(fd, &st) || (st.st_size != SLOTS * SLOT && fill(fd, path)))
		return -1;
	close(fd);
	return open(path, O_RDWR | O_DIRECT | O_DSYNC | O_CLOEXEC);
}

/* What can block runs in a child; its lines come back through the pipe. */
static int child(void)
{
	if (fork())
		return 0;
	signal(SIGTERM, SIG_DFL);
	signal(SIGCHLD, SIG_DFL);
	dup2(pipes[1], 1);
	setvbuf(stdout, NULL, _IOLBF, 1024);
	return 1;
}

static int read_file(const char *path, char *buf, int size)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	int n = fd < 0 ? -1 : read(fd, buf, size - 1);
	if (fd >= 0)
		close(fd);
	buf[n > 0 ? n : 0] = 0;
	return n;
}

/* regmap's debugfs file has one line of 9 bytes per register: "08c0: 40". */
static int registers(const char *path, unsigned from, unsigned count, char *out)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	char line[10] = "";
	if (fd < 0)
		return 0;
	for (unsigned i = 0; i < count; i++) {
		unsigned reg, val;
		if (pread(fd, line, 9, (from + i) * 9L) != 9 ||
		    sscanf(line, "%x: %x", &reg, &val) != 2 || reg != from + i || val > 255) {
			close(fd);
			strcpy(out, "-");
			return 0;
		}
		sprintf(out + 2 * i, "%02x", val);
	}
	close(fd);
	return 1;
}

static void hardware(void)
{
	const char *rtc = env("TRACE_RTC", "/sys/class/rtc/rtc0/since_epoch");
	const char *pmic = env("TRACE_PMIC", "/sys/kernel/debug/regmap/0-00/registers");
	char b[64] = "", reasons[40] = "-", hold[8] = "-";
	if (!child())
		return;
	for (int i = 0; i < 100 && read_file(rtc, b, sizeof b) <= 0; i++)
		usleep(100000);
	printf("RTC %ld %.3f\n", atol(b), up());
	/* debugfs is mounted a little later than we start. */
	for (int i = 0; i < 100; i++, usleep(100000))
		if (registers(pmic, 0x8c0, 16, reasons) && registers(pmic, 0x85a, 2, hold))
			break;
	printf("PON %s %s\n", reasons, hold);
	exit(0);
}

static void stuck_tasks(void)
{
	DIR *d = opendir("/proc");
	struct dirent *e;
	char path[300], stat[512], stack[2048];
	while (d && (e = readdir(d))) {
		if (!isdigit((unsigned char)e->d_name[0]))
			continue;
		snprintf(path, sizeof path, "/proc/%s/stat", e->d_name);
		char *end = read_file(path, stat, sizeof stat) > 0 ? strrchr(stat, ')') : NULL;
		if (!end || end[2] != 'D')
			continue;
		end[1] = 0;
		snprintf(path, sizeof path, "/proc/%s/stack", e->d_name);
		read_file(path, stack, sizeof stack);
		for (char *c = stack; *c; c++)
			if (*c == '\n')
				*c = ' ';
		printf("stuck: %s %.700s\n", stat, stack);
	}
}

/* Who waits, and the journal to flash, while the start is not done. */
static void look(void)
{
	const char *hook = getenv("TRACE_HOOK");
	if (!child())
		return;
	stuck_tasks();
	fflush(stdout);
	if (hook && *hook)
		execl(hook, hook, NULL);
	_exit(0);
}

static void sysrq(char key)
{
	int fd = open("/proc/sysrq-trigger", O_WRONLY | O_CLOEXEC);
	if (fd < 0 || write(fd, &key, 1) != 1)
		note("sysrq %c: %s", key, strerror(errno));
	if (fd >= 0)
		close(fd);
}

static void read_kernel(int fd)
{
	char r[8192], line[8300];
	for (;;) {
		ssize_t n = read(fd, r, sizeof r - 1);
		if (n < 0 && errno == EPIPE) /* overwritten before we read it */
			continue;
		if (n <= 0)
			return;
		r[n] = 0;
		int prio;
		unsigned long long us;
		char *msg = strchr(r, ';');
		if (!msg || sscanf(r, "%d,%*u,%llu", &prio, &us) != 2)
			continue;
		msg++;
		msg[strcspn(msg, "\n")] = 0;
		n = snprintf(line, sizeof line, "[%5llu.%06llu] <%d> %s\n", us / 1000000,
			     us % 1000000, prio & 7, msg);
		if (n < (ssize_t)sizeof line)
			add(line, n, ROOM - OURS);
	}
}

/* One line per start: how often, and what the PMIC says about the last end. */
static void history(const char *pon)
{
	int fd = open(env("TRACE_HISTORY", "/var/lib/tabs6-start-trace/starts.tsv"),
		      O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
	char line[512], gap[32] = "-", a[40] = "-", b[8] = "-";
	struct stat st;
	if (fd < 0)
		return;
	if (!fstat(fd, &st) && !st.st_size)
		dprintf(fd, "start\tboot\trtc_s\tuptime_s\tpon_8c0_8cf\tps_hold_85a_85b\t"
			    "before_state\tbefore_last_s\tnot_traced_s\n");
	sscanf(pon, "%39s %7s", a, b);
	/* RTC time since the last trace ended: the rest of that session, off, in
	 * the firmware, or a start that left no trace. */
	if (before.rtc && me.rtc)
		snprintf(gap, sizeof gap, "%.0f", me.rtc - me.rtc_up + me.first -
			 (before.rtc + before.last - before.rtc_up));
	int n = snprintf(line, sizeof line, "%ld\t%s\t%ld\t%.1f\t%s\t%s\t%s\t%.1f\t%s\n", me.seq,
			 me.boot, me.rtc, me.rtc_up, a, b, before.seq ? before.state : "-",
			 before.last, gap);
	if (write(fd, line, n) == n)
		fdatasync(fd);
	close(fd);
}

static void read_children(void)
{
	static char buf[4096];
	static int have;
	ssize_t n;
	while ((n = read(pipes[0], buf + have, sizeof buf - 1 - have)) > 0) {
		have += n;
		buf[have] = 0;
		char *line = buf, *end;
		while ((end = strchr(line, '\n'))) {
			*end = 0;
			if (sscanf(line, "RTC %ld %lf", &me.rtc, &me.rtc_up) != 2 &&
			    !strncmp(line, "PON ", 4))
				history(line + 4);
			note("%s", line);
			line = end + 1;
		}
		have = strlen(line);
		memmove(buf, line, have + 1);
		if (have == sizeof buf - 1)
			have = 0;
	}
}

/* Somebody can use the tablet, or repairs it at a console: never restart that. */
static const char *alive(void)
{
	static char name[64];
	const char *names = env("TRACE_ALIVE", "deniald sulogin systemd-sulogin");
	char path[300], find[70], list[256];
	struct dirent *e;
	DIR *d = opendir("/proc");
	const char *found = NULL;
	snprintf(list, sizeof list, " %s ", names);
	while (d && !found && (e = readdir(d))) {
		if (!isdigit((unsigned char)e->d_name[0]))
			continue;
		snprintf(path, sizeof path, "/proc/%s/comm", e->d_name);
		if (read_file(path, name, sizeof name) <= 0)
			continue;
		name[strcspn(name, "\n")] = 0;
		snprintf(find, sizeof find, " %s ", name);
		if (strstr(list, find))
			found = name;
	}
	if (d)
		closedir(d);
	return found;
}

/* The next start counts from what is on flash. What is not there has no end. */
static int counted(void)
{
	struct head h;
	if (pread(ring, block, BLOCK, (me.seq % SLOTS) * (off_t)SLOT) != BLOCK)
		return 0;
	block[BLOCK - 1] = 0;
	return parse(block, &h) && h.seq == me.seq && h.forced == me.forced &&
	       !strcmp(h.state, "forced");
}

static void restart(void)
{
	/* reboot() lets the PMIC driver choose "reset", but a stuck driver can
	 * hold it up for ever: then sysrq, which asks no driver. */
	if (!fork()) {
		signal(SIGTERM, SIG_IGN);
		sleep(20);
		sysrq('b');
		_exit(0);
	}
	reboot(RB_AUTOBOOT);
}

/* Not ready in time: say who is stuck, then restart, but not for ever. */
static void give_up(int kmsg, double limit, const char *done)
{
	long again = !strcmp(before.state, "forced") ? before.forced : 0;
	const char *who = NULL;
	note("not ready for login after %.0f s", limit);
	look();
	sysrq('w');
	sysrq('l');
	sysrq('s');
	sleep(3);
	read_kernel(kmsg);
	read_children();
	/* Those seconds may have been enough. */
	if (stop || !access(done, F_OK) || (who = alive())) {
		note("no restart: %s", stop ? "asked to stop" :
		     !access(done, F_OK) ? "ready after all" : who);
		strcpy(me.state, "left");
		flush();
		return;
	}
	if (again >= MAX_FORCED) {
		note("%ld forced restarts did not help: left as it is", again);
		strcpy(me.state, "left");
		flush();
		return;
	}
	me.forced = again + 1;
	strcpy(me.state, "forced");
	note("forced restart %ld of %d", me.forced, MAX_FORCED);
	flush();
	if (!counted()) {
		note("no restart: this one could not be counted");
		fprintf(stderr, "no restart: the count is not on flash\n");
		strcpy(me.state, "left");
		flush();
		return;
	}
	restart();
}

static void on_term(int sig)
{
	(void)sig;
	stop = 1;
}

static int prepare(void)
{
	const char *path = env("TRACE_FILE", "/var/lib/tabs6-start-trace/ring");
	if (posix_memalign((void **)&text, BLOCK, ROOM) ||
	    posix_memalign((void **)&block, BLOCK, BLOCK))
		return -1;
	if ((ring = open_ring(path)) < 0) {
		perror(path);
		return -1;
	}
	for (int i = 0; i < SLOTS; i++) {
		struct head h;
		if (pread(ring, block, BLOCK, i * (off_t)SLOT) != BLOCK)
			continue;
		block[BLOCK - 1] = 0;
		if (parse(block, &h) && h.seq > before.seq)
			before = h;
	}
	memset(text, 0, ROOM);
	mlockall(MCL_CURRENT | MCL_FUTURE); /* no page comes from flash later */
	if (pipe2(pipes, O_CLOEXEC) || fcntl(pipes[0], F_SETFL, O_NONBLOCK))
		return -1;
	signal(SIGCHLD, SIG_IGN);
	signal(SIGTERM, on_term);

	me.seq = before.seq + 1;
	me.first = up();
	strcpy(me.state, "starting");
	read_file("/proc/sys/kernel/random/boot_id", me.boot, sizeof me.boot);
	me.boot[strcspn(me.boot, "\n")] = 0;
	if (!me.boot[0])
		strcpy(me.boot, "-");
	if (before.seq)
		note("start %ld before this one: %s, last written at %.1f s", before.seq,
		     before.state, before.last);
	return 0;
}

static void wait_for_stop(void)
{
	sigset_t term, old;
	sigemptyset(&term);
	sigaddset(&term, SIGTERM);
	sigprocmask(SIG_BLOCK, &term, &old);
	while (!stop)
		sigsuspend(&old);
}

static int run(void)
{
	static const int looks[] = { 10, 20, 40, 60, 90 };
	const char *done = env("TRACE_DONE", "/run/tabs6-start-trace.done");
	double limit = atof(env("TRACE_LIMIT", "120")), ready = 0;
	unsigned looked = 0;

	if (prepare())
		return 1;
	int kmsg = open("/dev/kmsg", O_RDONLY | O_NONBLOCK | O_CLOEXEC);
	hardware();
	for (int first = 1; !stop; first = 0) {
		struct pollfd p[] = { { kmsg, POLLIN, 0 }, { pipes[0], POLLIN, 0 } };
		double age = up() - me.first;
		/* Each second at first, then every 5 s; sooner when a line comes. */
		poll(p, 2, first ? 0 : age < 30 ? 1000 : 5000);
		read_kernel(kmsg);
		read_children();
		if (!ready && !access(done, F_OK)) {
			ready = up();
			note("ready for login");
		}
		flush();
		if (ready) {
			if (up() - ready > 15)
				break;
		} else if (stop) {
			break;
		} else if (age > limit) {
			give_up(kmsg, limit, done);
			break;
		} else if (looked < sizeof looks / sizeof *looks && age > looks[looked]) {
			looked++;
			look();
		}
		usleep(200000); /* join a burst of lines into one write */
	}
	if (ready && !stop) {
		strcpy(me.state, "good");
		flush();
	}
	wait_for_stop();
	if (strcmp(me.state, "forced") && strcmp(me.state, "left")) {
		strcpy(me.state, ready ? "stopped" : "cut");
		note("asked to stop");
		flush();
	}
	return 0;
}

static int show(const char *path, int list, long want)
{
	static char b[SLOT + 1];
	static struct head h[SLOTS];
	long top = 0;
	FILE *f = fopen(path, "r");
	if (!f) {
		perror(path);
		return 1;
	}
	for (int i = 0; i < SLOTS && fread(b, 1, SLOT, f) == SLOT; i++)
		if (parse(b, &h[i]) && h[i].seq > top)
			top = h[i].seq;
	for (long seq = top; seq > 0 && seq > top - SLOTS; seq--) {
		struct head *s = &h[seq % SLOTS];
		if (s->seq != seq || (!list && seq != (want ? want : top)))
			continue;
		printf("start %ld %s: trace from %.1f to %.1f s, rtc %ld, forced %ld, boot %s\n",
		       s->seq, s->state, s->first, s->last, s->rtc, s->forced, s->boot);
		if (list)
			continue;
		if (fseek(f, (seq % SLOTS) * (long)SLOT + BLOCK, SEEK_SET) ||
		    fread(b, 1, ROOM, f) != ROOM)
			return 1;
		fwrite(b, 1, s->len, stdout);
		return 0;
	}
	return !list || !top;
}

int main(int argc, char **argv)
{
	if (argc == 2 && !strcmp(argv[1], "run"))
		return run();
	if (argc == 3 && !strcmp(argv[1], "list"))
		return show(argv[2], 1, 0);
	if ((argc == 3 || argc == 4) && !strcmp(argv[1], "show"))
		return show(argv[2], 0, argc == 4 ? atol(argv[3]) : 0);
	fprintf(stderr, "use: start-trace run | list FILE | show FILE [START]\n");
	return 2;
}

package main

import (
	"net"
	"os"
	"time"

	"golang.org/x/sys/unix"
)

// boot is the time since the machine started. It goes on while the machine
// sleeps, which Go's own monotonic clock does not.
func boot() time.Duration {
	var t unix.Timespec
	if err := unix.ClockGettime(unix.CLOCK_BOOTTIME, &t); err != nil {
		panic(err)
	}
	return time.Duration(t.Nano())
}

// tell speaks to systemd, whose watchdog kills this process and Vaultwarden
// with it when nothing comes.
func tell(message string) {
	path := os.Getenv("NOTIFY_SOCKET")
	if path == "" {
		return
	}
	if conn, err := net.Dial("unixgram", path); err == nil {
		_, _ = conn.Write([]byte(message))
		conn.Close()
	}
}

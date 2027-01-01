# For a start that dies before its log begins (2026-12-19 and 2026-12-31): keep
# the console log in RAM across the reset, and log why the PMIC last turned
# off. Not tested on the tablet.
{ pkgs, ... }:
{
  # reserve_mem takes free memory, so it cannot overlap the kernel; that the
  # next start finds the same address is best effort. ramoops registers before
  # efi_pstore and replaces it: pstore has one backend.
  #
  # The RAM log gets what the console gets: errors only, at the console log
  # level of 4. This board logs some hundred errors in each start, so the last
  # one shows about where it died. loglevel=7 would keep every line, but draws
  # them all on the slow framebuffer and delays each start.
  boot.kernelParams = [
    "reserve_mem=2M:4096:oops"
    "ramoops.mem_name=oops"
    "ramoops.console_size=0x100000"
    "ramoops.record_size=0x20000"
    "ramoops.pmsg_size=0x20000"
  ];

  # Reads only. systemd-pstore has moved a surviving log to
  # /var/lib/systemd/pstore before this runs.
  systemd.services.tabs6-reset-reason = {
    description = "Log the PMIC reset reason of this start";
    wantedBy = [ "multi-user.target" ];
    after = [ "sys-kernel-debug.mount" "systemd-pstore.service" ];
    path = [ pkgs.coreutils pkgs.findutils ];
    serviceConfig.Type = "oneshot";
    script = ''
      echo "PMIC PON 0x8c0-0x8cf: $(dd if=/sys/kernel/debug/regmap/0-00/registers bs=9 skip=$((0x8c0)) count=16 2>/dev/null | tr '\n' ' ')"
      echo "watchdog bootstatus: $(cat /sys/class/watchdog/watchdog0/bootstatus)"
      echo "pstore backend: $(cat /sys/module/pstore/parameters/backend)"
      echo "logs of earlier starts: $(find /sys/fs/pstore /var/lib/systemd/pstore -type f 2>/dev/null | tr '\n' ' ')"
    '';
  };
}

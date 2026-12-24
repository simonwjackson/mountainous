# The trial guard. A new system that starts and then dies or hangs must not need
# hands: while /var/lib/tabs9u/trial exists, the flag of the bootloader asks for
# the recovery, so the next reset lands in TWRP, where adb answers over the
# cable. After 5 healthy minutes the flag and the file go away. Nothing makes the
# file by itself: `touch /var/lib/tabs9u/trial` before the restart into a system
# that nobody has started yet. A kernel that dies before systemd is not covered.
{ pkgs, lib, ... }:
let
  flag = pkgs.writeShellScript "tabs9u-param-boot" ''
    export PATH=${lib.makeBinPath (with pkgs; [ coreutils util-linux ])}
    ${builtins.readFile ./param-boot.sh}
  '';
  trial = "/var/lib/tabs9u/trial";
in {
  systemd.services.tabs9u-trial = {
    description = "Ask for the recovery until this trial start has proven itself";
    wantedBy = [ "sysinit.target" ];
    after = [ "systemd-remount-fs.service" "systemd-udev-trigger.service" ];
    unitConfig = {
      DefaultDependencies = false;
      ConditionPathExists = trial;
    };
    serviceConfig = { Type = "oneshot"; TimeoutStartSec = 30; };
    # udev makes /dev/disk/by-partlabel, some moments after the trigger.
    script = ''
      for _ in $(seq 100); do [ ! -e /dev/disk/by-partlabel/param ] || break; sleep 0.1; done
      ${flag} recovery
    '';
  };
  systemd.timers.tabs9u-trial-passed = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnBootSec = "5min";
  };
  systemd.services.tabs9u-trial-passed = {
    description = "End the trial start";
    unitConfig.ConditionPathExists = trial;
    # A full disk or a slow sshd can get better, so ask again.
    startLimitIntervalSec = 0;
    serviceConfig = { Type = "oneshot"; TimeoutStartSec = 60; Restart = "on-failure"; RestartSec = "5min"; };
    restartIfChanged = false;
    script = ''
      # Reachable, and the root can be written. Else the flag stays.
      systemctl is-active --quiet sshd.service
      # One command a line: `set -e` does not see a failure before an &&.
      echo ok | dd of=${trial}.write conv=fsync status=none
      rm ${trial}.write
      ${flag} normal
      rm -f ${trial}
      echo "the trial start passed"
    '';
  };
}

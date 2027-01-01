# A new system on the Tab S6 accepts itself. tabs6-esp gives each new default
# entry three counted starts. This unit checks the counter and LAST KNOWN GOOD
# on the ESP, waits until the tablet can be used and reached, then drops the
# counter. What stays absent for `timeout` seconds sends the tablet back to
# LAST KNOWN GOOD. What cannot be verified changes nothing on the ESP.
{ config, lib, pkgs, ... }:
let
  cfg = config.tabs6.bootGood;
  rokko-try = pkgs.writeShellApplication {
    name = "rokko-try";
    runtimeInputs = [ pkgs.coreutils pkgs.gnugrep pkgs.gnused pkgs.util-linux ];
    text = builtins.readFile ./rokko-try.sh;
  };
in
{
  environment.systemPackages = [ rokko-try ];

  # The Qualcomm watchdog cannot represent systemd’s 10-minute reboot default.
  systemd.settings.Manager.RebootWatchdogSec = "30s";

  # The ways in (the fleet's sshd, NetworkManager), Korri, and what keeps the
  # flash and the battery safe. boot-assessment.sh looks at the hardware.
  tabs6.bootGood.units = lib.mkForce [
    "sshd.service"
    "NetworkManager.service"
    "korrid.service"
    "tabs6-ufs-write-through.service"
    "tabs6-charge.service"
  ];

  # A missing cache device must reach the script, not prevent systemd from
  # starting it. Keep Korri's Type=exec and ESP writer on PATH.
  systemd.services.tabs6-boot-good = {
    description = lib.mkForce "Accept this Tab S6 system, or return to LAST KNOWN GOOD";
    requires = lib.mkForce [ ];
    after = lib.mkForce [ "local-fs.target" ];
    path = [ rokko-try pkgs.util-linux pkgs.diffutils pkgs.gnugrep pkgs.gnused pkgs.procps ];
    restartIfChanged = false;
    script = lib.mkForce (''
      timeout=${toString cfg.timeout}
      units=( ${lib.escapeShellArgs cfg.units} )
    '' + builtins.readFile ./boot-assessment.sh);
  };
}

# The dock at the USB-C port (docs/tabs9u.md, "The dock"): the tablet takes power from it,
# and its fast lanes are shared out between the monitor and USB 3. dock/dock.sh does both, in
# this order.
#
#   udev                   a partner at the port, or a monitor that comes or goes
#   tabs9u-dock.service    one pass, and nothing when all is as it should be
#   tabs9u-dock monitor    the command of the same name gives the monitor all lanes, `usb` two
{ config, lib, pkgs, ... }:
let
  cfg = config.mountainous.tabs9u.dock;
  tool = pkgs.writeShellApplication {
    name = "tabs9u-dock";
    bashOptions = [ ]; # It tests each step itself.
    runtimeInputs = with pkgs; [ bash coreutils gawk gnugrep gnused config.systemd.package ];
    text = builtins.readFile ./dock/dock.sh;
  };
  start = "${config.systemd.package}/bin/systemctl start --no-block tabs9u-dock.service";
in
{
  options.mountainous.tabs9u.dock.enable = lib.mkOption {
    type = lib.types.bool;
    # The port and DisplayPort were tried with Perpetua only.
    default = config.mountainous.tabs9u.kernel == "perpetua";
    description = "Charge from a dock, and share its fast lanes between the monitor and USB 3.";
  };
  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ tool ];
    services.udev.extraRules = ''
      ACTION=="add", SUBSYSTEM=="typec", ENV{DEVTYPE}=="typec_partner", RUN+="${start}"
      ACTION=="change", SUBSYSTEM=="drm", ENV{HOTPLUG}=="1", RUN+="${start}"
    '';
    systemd.services.tabs9u-dock = {
      description = "Power and fast lanes of the dock";
      # The panel's unit puts every driver through a suspend cycle.
      after = [ "tabs9u-panel.service" ];
      # A sleep waits until the port is as it should be.
      before = [ "tabs9u-sleep.service" "systemd-suspend.service" ];
      # Its own changes start it again, while it still runs. This ends a loop that nobody foresaw.
      unitConfig = { StartLimitIntervalSec = 120; StartLimitBurst = 12; };
      restartIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${tool}/bin/tabs9u-dock run";
        ExecStopPost = "-${tool}/bin/tabs9u-dock release";
        TimeoutStartSec = 300;
      };
    };
  };
}

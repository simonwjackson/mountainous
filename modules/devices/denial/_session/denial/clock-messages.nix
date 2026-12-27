# Clock and Phone on asama (docs/asama.md, "Clock and Phone"): the two
# apps from flake input asama-clock-messages-apps, with Settings' GPUI and
# Acceptance as their fallback look, and Clock's services.
{
  config,
  pkgs,
  inputs,
  ...
}:
let
  acceptance = import ./acceptance.nix inputs.acceptance;
  apps = inputs.asama-clock-messages-apps;
  cross = import ./cross.nix { inherit pkgs inputs; };
  build = buildWith cross.call;
  buildWith =
    call: file:
    acceptance.apps apps (
      call file {
        denialAppsSource = apps;
        gpuiSource = (import ./gpui.nix inputs).apps.source;
        phonewaveSource = inputs.nx809j-phonewave;
      }
    );
  clock = pkgs.callPackage ./clock-checked.nix { clock = buildWith cross.callWithPlans ./clock.nix; };
  sleep = config.hardware.nx809j.sleep;
in
{
  assertions = [
    {
      # nx809j-sleep turns the kernel's alarm timers off as wakeup sources
      # and sets the RTC for Android's alarm clocks alone (android_net,
      # suspend). Clock would say "armed", and ring late or not at all.
      assertion = !(sleep.enable && sleep.suspend);
      message = ''
        asama: hardware.nx809j.sleep.suspend is on, and nx809j-sleep does not
        wake the phone for Clock's alarms. Let it read denial-clock-wake's next
        alarm (/var/lib/denial-clock-wake/wakes.json) first, and prove it with
        an alarm in sleep; then remove this assertion.
      '';
    }
  ];

  environment.systemPackages = [
    clock
    (build ./phone.nix)
  ];
  services.dbus.packages = [ clock ];
  systemd.packages = [ clock ];
  # NixOS skips a packaged unit's [Install]; these are their WantedBy.
  systemd.services.denial-clock-wake.wantedBy = [ "multi-user.target" ];
  systemd.user.services.denial-clockd = {
    wantedBy = [ "graphical-session.target" ];
    # denial-sounds rings the alarm at the alarm volume, whatever the media
    # volume is. pw-play stands in for it, and is silent when that is 0. wpctl
    # is for the Clock that it starts over the lock screen, which asks for the
    # volume.
    path = [
      config.mountainous.denialDevice.sounds
      pkgs.pipewire
      pkgs.wireplumber
    ];
  };
}

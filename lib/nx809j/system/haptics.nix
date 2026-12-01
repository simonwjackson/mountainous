# Vibration for Denial: Phonewave's hapticd, which Denial calls over the
# system bus (org.hapticd.Haptics1 PlayPattern). The motor is the Awinic
# AW86938 LRA (aw86927 driver, i2c 1-005a) with evdev force feedback; a
# FF_RUMBLE test buzzed on every volume press and slider move (2026-12-01).
#
# As the port installs it (fedora/rpm/phonewave-nx809j.spec): the service,
# Phonewave's devices/nx809j/rootfs/etc/hapticd/config.json and its udev rule
# 70-hapticd-aw86927-haptics.rules, which tags the motor as "builtin".
{ inputs, pkgs, ... }:
let
  phonewave = inputs.nx809j-phonewave;
  hapticd = pkgs.callPackage ./sensors/hapticd.nix { inherit phonewave; };
  device = "${phonewave}/devices/nx809j/rootfs";
  motor = "dev-hapticd\\x2dbuiltin.device";
  rules = pkgs.runCommand "nx809j-hapticd-rules" { } ''
    install -Dm644 ${device}/usr/lib/udev/rules.d/70-hapticd-aw86927-haptics.rules \
      $out/lib/udev/rules.d/70-hapticd-aw86927-haptics.rules
  '';
in
{
  environment.systemPackages = [ hapticd ];
  services.dbus.packages = [ hapticd ];
  systemd.packages = [ hapticd ];
  services.udev.packages = [ rules ];
  # hapticd finds tagged motors once, at start (`hapticctl rescan` later).
  # The motor's input device appears about 0.5 s after multi-user units
  # start, so hapticd came up with "0 actuator(s) available" (2026-12-01).
  # Start it from the motor's device instead, and make a D-Bus activation
  # wait for that device.
  services.udev.extraRules = ''
    ACTION!="remove", SUBSYSTEM=="input", KERNEL=="event*", ATTRS{name}=="aw86927-haptics", TAG+="systemd", ENV{SYSTEMD_ALIAS}="/dev/hapticd-builtin", ENV{SYSTEMD_WANTS}+="hapticd.service"
  '';
  systemd.services.hapticd = {
    requires = [ motor ];
    after = [ motor ];
  };
  environment.etc."hapticd/config.json".source = "${device}/etc/hapticd/config.json";
}

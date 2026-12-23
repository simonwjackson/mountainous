# The battery of a Denial device (asama, the Tab S6): UPower.
#
# Settings > Battery reads the battery only through UPower
# (org.freedesktop.UPower.EnumerateDevices on the system bus; nutus
# apps/settings/src/battery.rs). Without it the page says "UPower, which
# reads the battery, does not run on this phone". Until 2026-12-13 asama got
# UPower from the desktop layer (modules/desktop/shell/bars.nix, Quickshell's battery);
# removing that layer removed UPower with it. Denial needs it on its own.
# UPower is D-Bus activated, so Settings starts it when it first asks.
# checks.denial-battery guards it on every Denial device.
{ ... }:
{
  services.upower.enable = true;
}

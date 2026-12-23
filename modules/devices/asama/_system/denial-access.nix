# Denial's phone-specific sysfs access. These attributes are not device nodes,
# so give the session's video group access to individual files, not the device.
{ pkgs, ... }:
let
  rules = pkgs.runCommand "nx809j-denial-access-rules" { } ''
    mkdir -p $out/lib/udev/rules.d
    for rule in ${../../denial/_session/denial/access}/*.rules; do
      sed 's|/usr/bin/ch|${pkgs.coreutils}/bin/ch|g' "$rule" > "$out/lib/udev/rules.d/$(basename "$rule")"
    done
  '';
in
{
  services.udev.packages = [ rules ];
  # Also handle a built-in/already loaded panel, for which there may be no
  # live module add event. The rule covers a later module load.
  systemd.tmpfiles.rules = [
    "z /sys/module/panel_raydium_rm692h5/parameters/ambient 0664 root video -"
  ];
  # Denial refuses a profile that is not a root-owned regular file, so a
  # copy, not the default store symlink.
  #
  # The profile is the port's (device/rootfs/etc/denial/ambient-display.json,
  # 9429ccd) cut to the fields Denial 0.6.12 reads: output, switch,
  # brightness (compositor/src/bin/deniald/ambient_display.rs, `Profile`,
  # deny_unknown_fields). With the port's full file 0.6.12 rejected the whole
  # profile ("unknown field `always_on`"), so the always-on display never ran.
  # Dropped:
  #   - always_on (false) and pulse_ms (3000): the port's "pulse" mode, a
  #     notification lights the locked screen for 3 s. No released Denial has
  #     it. In 0.6.12 the shell settings choose the picture instead:
  #     lockScreen.alwaysOnDisplay (clock, on by default) and
  #     lockScreen.fingerprintWhileDark.
  #   - settle_ms (1000): 0.6.12 still parses it but no longer waits for it.
  # Denial reads the file again when its modification time changes, at the
  # next blank; a session restart is not needed.
  environment.etc."denial/ambient-display.json" = {
    source = ../../denial/_session/denial/access/ambient-display.json;
    mode = "0644";
  };
}

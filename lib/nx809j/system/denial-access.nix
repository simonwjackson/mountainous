# Denial's phone-specific sysfs access. These attributes are not device nodes,
# so give the session's video group access to individual files, not the device.
{ pkgs, ... }:
let
  rules = pkgs.runCommand "nx809j-denial-access-rules" { } ''
    mkdir -p $out/lib/udev/rules.d
    for rule in ${./denial/access}/*.rules; do
      sed 's|/usr/bin/ch|${pkgs.coreutils}/bin/ch|g' "$rule" > "$out/lib/udev/rules.d/$(basename "$rule")"
    done
    cat > $out/lib/udev/rules.d/70-nx809j-wifi-power-save.rules <<'RULE'
    # The ath12k PCI driver exposes this attribute on the PCI device (patch 0185).
    ACTION=="add|bind", SUBSYSTEM=="pci", TEST=="power_save_allowed", RUN+="${pkgs.coreutils}/bin/chgrp video /sys%p/power_save_allowed", RUN+="${pkgs.coreutils}/bin/chmod g+w /sys%p/power_save_allowed"
    RULE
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
  environment.etc."denial/ambient-display.json" = {
    source = ./denial/access/ambient-display.json;
    mode = "0644";
  };
}

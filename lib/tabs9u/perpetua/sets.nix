# Boot sets of linux-perpetua as finished folders, for TWRP and for a running
# system: `bash FOLDER/restore.sh` writes one. The normal set is the one of the
# Perpetua system. The others start the same system and answer the most likely
# failures of a first boot (docs/tabs9u-perpetua.md). Only vendor_boot differs.
{ pkgs, perpetua }:
let
  make = perpetua.system.build.tabs9uMakeImages;
  sets = {
    perpetua = perpetua.system.build.tabs9uImages;
    # The kernel keeps ABL's tree, the one of the port.
    perpetua-abl-tree = make "";
    # Names each driver as it starts, for /proc/last_kmsg in TWRP.
    perpetua-loud = make " tabs9u.handoff loglevel=8 ignore_loglevel initcall_debug";
    # No suspend cycle at boot: the panel stays dark, the rest must work.
    perpetua-no-cycle = make " tabs9u.handoff systemd.mask=tabs9u-panel.service";
  };
in
pkgs.runCommand "tabs9u-perpetua-sets" { } (pkgs.lib.concatStrings (pkgs.lib.mapAttrsToList (name: images: ''
  mkdir -p $out/${name}
  cp ${images}/*.img ${../boot-set.sh} ${../restore.sh} $out/${name}/
  (cd $out/${name}; for f in *-boot-set.sh *-restore.sh; do mv "$f" "''${f#*-}"; done
    sha256sum * > SHA256SUMS)
  cmp ${images}/boot.img ${sets.perpetua}/boot.img
'') sets) + ''
  say() { echo "$*" >&2; }
  . ${../boot-set.sh}
  for set in $out/*; do check_set "$set"; done
'')

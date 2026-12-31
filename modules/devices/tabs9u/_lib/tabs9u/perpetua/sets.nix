# Boot sets of linux-perpetua as finished folders, with its modules, in the
# layout of the flashing kit (~/gts9u: push-boot-set.sh NAME). `bash
# boot-sets/NAME/restore.sh` writes one from TWRP or from a running system.
#
# The set `perpetua` is the one of the Perpetua system. The others start the same
# system and answer the most likely failures of a first boot
# (docs/tabs9u-perpetua.md). Only vendor_boot differs, except in perpetua-pr-tree and
# the alternate daily tree, which have the same vendor_boot and another tree in boot.
{ pkgs, perpetua }:
let
  make = perpetua.system.build.tabs9uMakeImages;
  inherit (perpetua.boot.kernelPackages) kernel;
  release = kernel.modDirVersion;
  alternate = if perpetua.mountainous.tabs9u.videoDecoder.enable then "daisen" else "iris";
  sets = {
    perpetua = perpetua.system.build.tabs9uImages;
    # The kernel keeps ABL's tree, the one of the port.
    perpetua-abl-tree = make { words = ""; };
    # Names each driver as it starts, for /proc/last_kmsg in TWRP.
    perpetua-loud = make { words = " tabs9u.handoff loglevel=8 ignore_loglevel initcall_debug"; };
    # No suspend cycle at boot: the panel can stay dark, the rest must work.
    perpetua-no-cycle = make { words = " tabs9u.handoff systemd.mask=tabs9u-panel.service"; };
    # The tree of the pull request alone, for its test. No dock, no keyboard cover.
    perpetua-pr-tree = make { words = " tabs9u.handoff"; tree = "pr"; };
    # Keep the other daily tree: without Iris if the system already has it.
    "perpetua-${alternate}" = make { words = " tabs9u.handoff"; tree = alternate; };
  };
in
pkgs.runCommand "tabs9u-perpetua-sets" { } (''
  mkdir -p $out/boot-sets $out/modules
  cp -r ${kernel}/lib/modules/${release} $out/modules/
  (cd $out/modules/${release}; find . -type f -printf '%P\0' | LC_ALL=C sort -z | xargs -0 sha256sum) \
    > $out/modules/${release}.sha256
'' + pkgs.lib.concatStrings (pkgs.lib.mapAttrsToList (name: images: ''
  set=$out/boot-sets/${name}
  mkdir $set
  # Two packs of the same ramdisk differ in its file times, so take one.
  cp ${sets.perpetua}/{init_boot,dtbo}.img ${images}/{boot,vendor_boot}.img $set/
  cp ${../boot-set.sh} $set/boot-set.sh
  cp ${../restore.sh} $set/restore.sh
  (cd $set; sha256sum boot.img init_boot.img vendor_boot.img dtbo.img boot-set.sh restore.sh > SHA256SUMS)
  echo ${release} > $set.release
  # Each set changes one thing.
  same=${if builtins.elem name [ "perpetua-pr-tree" "perpetua-${alternate}" ] then "vendor_boot" else "boot"}.img
  cmp $set/$same ${sets.perpetua}/$same
'') sets) + ''
  for tree in pr-tree ${alternate}; do
    if cmp $out/boot-sets/perpetua{,-$tree}/boot.img; then echo "perpetua-$tree has the usual tree"; exit 1; fi
  done
  say() { echo "$*" >&2; }
  . ${../boot-set.sh}
  for set in $out/boot-sets/*/; do check_set "$set"; done
'')

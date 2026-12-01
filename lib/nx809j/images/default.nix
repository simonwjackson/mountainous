# Flashable images for the NX809J's two new LUN 0 partitions, built on the
# x86_64 host from the console system (`nx809j.consoleConfiguration` in flake.nix,
# system/, from the `userland` worker).
#
#   esp     esp.img: FAT32, 4096-byte logical sectors (UFS LUN 0's sector
#           size), 1 GiB (the esp partition, ../gpt), volume label "esp".
#           Canoe's boot root, the dispatcher, MU.fd, systemd-boot, the
#           kernel, DTB, initrd and the loader entry (../esp/nx809j-esp-stage.sh)
#   rootfs  rootfs.img: ext4, label "linux", sized to its contents; it is
#           grown to the linux partition by the system (resize2fs)
#   efisp   efisp.img: Canoe BDS-esp padded to the efisp partition (3 MiB)
#
# The system must mount both by partition label (GPT names from ../gpt):
#   fileSystems."/".device     = "/dev/disk/by-partlabel/linux";
#   fileSystems."/boot".device = "/dev/disk/by-partlabel/esp";
# and boot with this repository's kernel (../kernel). Evaluation refuses a
# system that does not; with no system at all (null) every image is a
# derivation that fails with the reason, so the rest of the boot chain still
# evaluates and builds.
{
  nixpkgs,
  pkgs,
  esp,
  canoe,
  kernel,
  dtbName,
  consoleConfiguration,
}:
let
  inherit (pkgs) lib;
  espBytes = 1024 * 1024 * 1024;

  seam =
    name: reason:
    pkgs.runCommand name { } ''
      echo ${lib.escapeShellArg reason} >&2
      exit 1
    '';
  missing = "the NX809J system (lib/nx809j/system, host asama) is not given; the images are built from it.";

  checked =
    let
      config = consoleConfiguration.config;
      fs = config.fileSystems;
      device = mount: if fs ? ${mount} then fs.${mount}.device or null else null;
      problems =
        lib.optional (
          device "/" != "/dev/disk/by-partlabel/linux"
        ) "fileSystems.\"/\".device must be /dev/disk/by-partlabel/linux (is ${toString (device "/")})"
        ++ lib.optional (
          fs ? "/boot" && device "/boot" != "/dev/disk/by-partlabel/esp"
        ) "fileSystems.\"/boot\".device must be /dev/disk/by-partlabel/esp"
        ++ lib.optional (
          config.boot.kernelPackages.kernel.outPath != kernel.outPath
        ) "boot.kernelPackages must be linuxPackagesFor of the nx809j kernel (lib/nx809j/kernel)";
    in
    if problems == [ ] then
      consoleConfiguration
    else
      throw ("nx809j-system: " + lib.concatStringsSep "; " problems);

  build =
    system:
    let
      config = system.config;
      inherit (config.system.build) toplevel;
      host = config.networking.hostName;
      systemdBoot = "${config.systemd.package}/lib/systemd/boot/efi/systemd-bootaa64.efi";
      stage = esp.stage systemdBoot dtbName host;
      ext4 = pkgs.callPackage "${nixpkgs}/nixos/lib/make-ext4-fs.nix" {
        storePaths = [ toplevel ];
        volumeLabel = "linux";
        populateImageCommands = ''
          mkdir -p ./files/etc ./files/nix/var/nix/gcroots
          ln -s ${toplevel}/etc ./files/etc/static
          ln -s /etc/static/os-release ./files/etc/os-release
          ln -s ${toplevel} ./files/nix/var/nix/gcroots/current-system
        '';
      };
    in
    {
      esp =
        pkgs.runCommand "nx809j-esp-image"
          {
            nativeBuildInputs = [
              pkgs.dosfstools
              pkgs.mtools
              stage
            ];
            # It carries the phone's own (patched) ABL and its UEFI drivers.
            preferLocalBuild = true;
            allowSubstitutes = false;
          }
          ''
            mkdir -p $out tree
            nx809j-esp-stage ${toplevel} tree
            img=$out/esp.img
            truncate -s ${toString espBytes} $img
            # 4096-byte logical sectors: UFS LUN 0's sector size, so the
            # FAT mounts directly from the partition (no 512-byte loop as on
            # tabs6). FAT32 needs >= 65525 clusters: 262144 here.
            mkfs.vfat -F 32 -S 4096 -s 1 -n esp --invariant $img
            export MTOOLS_SKIP_CHECK=1
            mcopy -s -i $img tree/* ::/
            mdir -/ -i $img ::/ > $out/listing.txt
            cat $out/listing.txt
            # Read back what the boot chain opens.
            for f in canoe.cfg boot_a.efi EFI/BOOT/BOOTAA64.EFI nx809j/mu/MU.fd \
                     EFI/systemd/systemd-bootaa64.efi loader/entries/${host}.conf ${host}/Image; do
              mcopy -i $img "::/$f" got
              cmp got "tree/$f"
            done
            fsck.vfat -n $img
            cp tree/loader/entries/${host}.conf tree/canoe.cfg $out/
            echo ${toplevel} > $out/toplevel
            (cd $out && sha256sum esp.img > SHA256SUMS)
          '';

      rootfs =
        pkgs.runCommand "nx809j-rootfs-image"
          {
            nativeBuildInputs = [ pkgs.e2fsprogs ];
          }
          ''
            mkdir -p $out
            cp ${ext4} $out/rootfs.img
            chmod u+w $out/rootfs.img
            [ "$(e2label $out/rootfs.img)" = linux ]
            e2fsck -fn $out/rootfs.img
            echo ${toplevel} > $out/toplevel
            (cd $out && sha256sum rootfs.img > SHA256SUMS)
          '';
    };

  images =
    if consoleConfiguration == null then
      {
        esp = seam "nx809j-esp-image" missing;
        rootfs = seam "nx809j-rootfs-image" missing;
      }
    else
      build checked;
in
images
// {
  inherit (canoe) efisp;
}

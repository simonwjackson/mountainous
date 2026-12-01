# Boot: the kernel, the mounts and the ESP hook, as the boot worker's
# images require (../README.md, ../images/default.nix):
#
#   - the kernel is ../kernel (Reixo0/linux nx809j 8ad4fba), through
#     `nx809jBoot` (../boot.nix, the flake's nx809jBoot);
#   - `/` is the GPT partition `linux` (ext4) and `/boot` the partition `esp`
#     (FAT32), both made by ../gpt;
#   - the root image is built to fit its contents and grows to the partition
#     on first boot;
#   - boot.loader.external installs a generation on the ESP (esp-install.sh).
#     NixOS's systemd-boot installer never runs: it would replace
#     EFI/BOOT/BOOTAA64.EFI, which on this ESP is the Mu-Silicium dispatcher.
#
# On a tree without ../boot.nix the system evaluates and builds with a
# nixpkgs placeholder kernel, which has no Kaanapali support and never boots
# the phone; nx809j.placeholderKernel says which one a build carries.
{
  config,
  lib,
  pkgs,
  nx809jBoot ? null,
  ...
}:
let
  dtbName = if nx809jBoot == null then "qcom/kaanapali-nubia-nx809j" else nx809jBoot.dtbName;

  espInstall = pkgs.writeShellApplication {
    name = "nx809j-esp-install";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.util-linux
      pkgs.gnugrep
    ];
    text = ''
      export NX809J_DTB=${dtbName}.dtb
      export NX809J_HOST=${config.networking.hostName}
      ${builtins.readFile ./esp-install.sh}
    '';
  };
in
{
  options.nx809j.placeholderKernel = lib.mkOption {
    type = lib.types.bool;
    readOnly = true;
    default = nx809jBoot == null;
    description = "True while the system carries the nixpkgs placeholder kernel instead of ../kernel.";
  };

  config = {
    boot.kernelPackages =
      if config.nx809j.placeholderKernel then
        pkgs.linuxPackages_latest
      else
        pkgs.linuxPackagesFor nx809jBoot.kernel;

    # The port's systemd-boot entry for its Fedora image
    # (fedora/rpm/nx809j.conf), without its bring-up initramfs arguments
    # (rdinit=/nx809j-init, nx809j.root=part): ../kernel has no built-in
    # initramfs and NixOS's initrd mounts the root. loglevel=4 comes from
    # boot.consoleLogLevel.
    boot.kernelParams = [
      "console=tty0"
      "fbcon=font:TER16x32"
      "mem_sleep_default=s2idle"
      "panic=10"
      "fw_devlink.sync_state=timeout"
      "pcie_port_pm=force"
      # TODO(asama, revisit): every screen wake is a full panel restart
      # (~0.25 s) instead of the driver's fast "retained" wake (~15 ms).
      # With retain on (the default), a power-button wake reports success
      # ("wake retained=1 ... result=0", DPMS on, Denial drawing) but the panel
      # stays dark, at 144 Hz and at 60 Hz alike (2026-12-01, Denial 0.6.12,
      # kernel Reixo0/linux 8ad4fba). No newer fix in Reixo0/linux or
      # nx809j-mainline then. Drop this when a port update fixes the retained
      # wake, or report it there with the logs from that day.
      "panel_raydium_rm692h5.retain=0"
    ];
    boot.consoleLogLevel = 4;

    # UFS, ext4 and vfat are built into ../kernel (the port's nx809j.config,
    # arm64 defconfig); the initrd needs none of nixpkgs' default storage
    # modules, which this kernel does not build.
    boot.initrd.includeDefaultModules = false;
    # UFS, SCSI disk, ext4 and vfat are built in; the fleet base names NVMe,
    # AHCI and USB HID modules a phone does not have.
    boot.initrd.availableKernelModules = lib.mkForce [ ];
    # The phone has no TPM the kernel drives; the systemd initrd's TPM2 units
    # would ask for tpm-crb and tpm-tis, which ../kernel does not build.
    boot.initrd.systemd.tpm2.enable = false;

    fileSystems."/" = {
      device = "/dev/disk/by-partlabel/linux";
      fsType = "ext4";
      options = [ "noatime" ];
      # The image (../images, make-ext4-fs) fits its contents; grow it to
      # the linux partition on first boot. A no-op afterwards.
      autoResize = true;
    };
    fileSystems."/boot" = {
      device = "/dev/disk/by-partlabel/esp";
      fsType = "vfat";
      # A missing or damaged ESP must not stop the console or its lifeline.
      options = [
        "nofail"
        "umask=0077"
      ];
    };

    boot.loader.grub.enable = false;
    boot.loader.systemd-boot.enable = false;
    boot.loader.external = {
      enable = true;
      installHook = lib.getExe espInstall;
    };
    # bootctl cannot manage this ESP (systemd-boot is started by the
    # dispatcher, and NixOS does not install it): no random seed, no
    # boot counting.
    systemd.suppressedSystemUnits = [ "systemd-boot-random-seed.service" ];

    # Register the image's store paths and set the system profile once, as
    # NixOS's sd-image does (make-ext4-fs writes /nix-path-registration).
    boot.postBootCommands = ''
      if [ -f /nix-path-registration ]; then
        ${config.nix.package.out}/bin/nix-store --load-db < /nix-path-registration
        ${config.nix.package.out}/bin/nix-env -p /nix/var/nix/profiles/system --set /run/current-system
        rm -f /nix-path-registration
      fi
    '';

    environment.systemPackages = [
      espInstall
    ]
    ++ lib.optional (nx809jBoot != null) (nx809jBoot.esp.bootDefault pkgs);
  };
}

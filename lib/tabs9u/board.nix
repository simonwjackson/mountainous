{ pkgs, inputs, config, lib, ... }:
let
  # Kbuild with LLVM=1 cross-compiles for arm64, so aka builds the kernel. The
  # aarch64 builders are about 8 times slower (4 shared cores, 2026-12-22).
  kernel = import ./kernel.nix {
    inherit inputs;
    pkgs = import pkgs.path { system = "x86_64-linux"; };
  };
  images = import ./images.nix { inherit pkgs inputs kernel; };
  device = "${inputs.gts9u}/packaging/ubuntu-gts9u-device/usr";
  tools = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./boot-set.sh ./restore.sh ];
  };
  hook = pkgs.writeShellScript "tabs9u-install-boot" ''
    export PATH=${lib.makeBinPath (with pkgs; [ coreutils diffutils gawk gnugrep util-linux ])}
    images=${images}
    tools=${tools}
    . ${./switch-hook.sh}
  '';
  ucm = pkgs.runCommand "tabs9u-ucm" {} ''
    cp -r ${pkgs.alsa-ucm-conf}/share/alsa/ucm2 "$out"
    chmod -R u+w "$out"
    cp -r ${device}/share/alsa/ucm2/. "$out/"
  '';
in {
  imports = [ ../tabs6/configuration.nix ];
  boot.kernelPackages = lib.mkForce (pkgs.linuxPackagesFor kernel);
  system.build.tabs9uImages = images;
  # The hook uses this to find the generation that belongs to a boot set.
  system.systemBuilderCommands = "ln -s ${images} $out/tabs9u-images";
  boot.kernelParams = [ "lsm=landlock,lockdown,yama,loadpin,safesetid,apparmor,bpf" ];
  # The kernel is cross-built on x86_64, and NixOS takes the file name from the
  # build platform (bzImage). Every kernel for this tablet is an arm64 Image.
  system.boot.loader.kernelFile = lib.mkForce "Image";
  boot.initrd.enable = false; # The v4 bundle carries its own small /init.
  boot.loader.grub.enable = false;
  boot.loader.external = { enable = true; installHook = "${hook}"; };
  fileSystems."/" = {
    device = "/dev/disk/by-label/TABS9U_ROOT";
    fsType = "ext4";
    autoResize = true;
  };
  systemd.services.tabs9u-register = {
    wantedBy = [ "sysinit.target" ];
    before = [ "sysinit.target" "nix-daemon.service" ];
    after = [ "local-fs.target" ];
    unitConfig = { ConditionPathExists = "/nix-path-registration"; DefaultDependencies = false; };
    serviceConfig.Type = "oneshot";
    script = ''
      ${config.nix.package}/bin/nix-store --load-db < /nix-path-registration
      rm /nix-path-registration
    '';
  };
  systemd.services.tabs9u-panel = {
    requiredBy = [ "getty@tty1.service" ];
    before = [ "getty@tty1.service" ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    path = [ pkgs.util-linux ];
    script = ''
      grep -qw platform /sys/power/pm_test
      exec ${pkgs.bash}/bin/bash ${device}/libexec/ubuntu-gts9u-panel-coldboot-recover
    '';
  };
  systemd.services."serial-getty@ttyGS0".unitConfig.ConditionPathExists = "/run/tabs9u-enable-serial";
  services.korriProduct.usbGadget = {
    name = "tabs9u";
    product = "SM-X910 NixOS";
    address = "10.42.91.1";
    hostMac = "02:91:00:00:00:01";
    deviceMac = "02:91:00:00:00:02";
  };
  networking.firewall.interfaces.usb0.allowedTCPPorts = [ 22 ];
  services.openssh.enable = true;
  networking.networkmanager.enable = true;
  hardware.bluetooth.enable = true;
  systemd.services.tabs9u-bluetooth-address = {
    wantedBy = [ "multi-user.target" ];
    after = [ "bluetooth.service" ];
    wants = [ "bluetooth.service" ];
    unitConfig.ConditionPathExists = "/dev/disk/by-partlabel/efs";
    path = [ pkgs.bluez pkgs.util-linux pkgs.gnused ];
    serviceConfig = { Type = "oneshot"; TimeoutStartSec = 120; PrivateMounts = true; };
    script = "exec ${pkgs.bash}/bin/bash ${device}/libexec/ubuntu-gts9u-bluetooth-address";
  };
  hardware.graphics.enable = true;
  boot.kernelModules = [ "ath12k" ];
  services.pipewire = { enable = true; alsa.enable = true; pulse.enable = true; };
  systemd.user.services.wireplumber.environment.ALSA_CONFIG_UCM2 = "${ucm}";
}

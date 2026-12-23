{ pkgs, inputs, config, lib, ... }:
let
  kernel = import ./kernel.nix { inherit pkgs inputs; };
  images = import ./images.nix { inherit pkgs inputs kernel; };
  device = "${inputs.gts9u}/packaging/ubuntu-gts9u-device/usr";
  hook = pkgs.writeShellScript "tabs9u-install-boot" ''
    set -eu
    export PATH=${lib.makeBinPath (with pkgs; [ coreutils diffutils gnugrep util-linux ])}
    umask 077
    tr '\0' '\n' < /proc/device-tree/compatible | grep -Fxq samsung,gts9uwifi
    grep -Eq '^androidboot.em.model = "SM-X910"$' /proc/bootconfig ||
      grep -Eq '(^| )androidboot.em.model=SM-X910( |$)' /proc/cmdline
    byname=/dev/disk/by-partlabel
    images=${images}
    mkdir -p /var/lib/tabs9u
    exec 9>/var/lib/tabs9u/lock
    flock -n 9
    save=/var/lib/tabs9u/$(date +%s)
    . ${./boot-set.sh}
    backup
    flash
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
  boot.kernelParams = [ "lsm=landlock,lockdown,yama,loadpin,safesetid,apparmor,bpf" ];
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

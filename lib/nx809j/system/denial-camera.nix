{
  inputs,
  lib,
  pkgs,
  ...
}:
let
  phonewave = inputs.nx809j-phonewave;
  rootfs = "${phonewave}/devices/nx809j/rootfs";
  braun = pkgs.callPackage ./camera/braun.nix { inherit phonewave; };
  camera = pkgs.callPackage ./camera/denial-camera.nix {
    inherit phonewave;
    denialApps = inputs.nx809j-denial-apps;
    gpuiTouch = inputs.nx809j-gpui-touch;
  };
in
{
  nixpkgs.config.allowUnfreePredicate = pkg: lib.getName pkg == "denial-camera";
  environment.systemPackages = [
    braun
    camera
  ];
  environment.etc =
    lib.genAttrs
      (map (name: "braun/${name}.toml") [
        "ov50e40"
        "ov50d40"
        "ov02f10"
        "loopback"
      ])
      (name: {
        source = "${rootfs}/etc/${name}";
      });

  boot.kernelModules = [ "v4l2loopback" ];
  boot.extraModprobeConfig = builtins.readFile "${rootfs}/usr/lib/modprobe.d/braun-loopback.conf";

  # Match upstream braun.sysusers. The daemon is started by the system bus.
  users.groups.braun = { };
  users.users.braun = {
    isSystemUser = true;
    group = "braun";
    extraGroups = [ "video" ];
  };
  services.dbus.packages = [ braun ];
  systemd.packages = [ braun ];
  systemd.user.services.braun-loopback.wantedBy = [ "default.target" ];

  services.pipewire.wireplumber.configPackages = [
    (pkgs.runCommand "nx809j-denial-camera-wireplumber" { } ''
      install -Dm644 ${./denial/50-nx809j-camera.conf} \
        "$out/share/wireplumber/wireplumber.conf.d/50-nx809j-camera.conf"
    '')
  ];
}

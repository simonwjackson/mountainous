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
      ])
      (name: {
        source = "${rootfs}/etc/${name}";
      })
    // {
      "braun/loopback.toml".source = ./camera/loopback.toml;
    };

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
  # One writer per webcam: only simon's session runs it, not root's or
  # another user's manager (each copy fought over the devices).
  systemd.user.services.braun-loopback = {
    wantedBy = [ "default.target" ];
    unitConfig.ConditionUser = "simon";
  };
  # v4l2loopback (exclusive_caps) offers capture only once braun-loopback has
  # set the format; a v4l2 device PipeWire creates before that has no
  # capture node, and a later change event does not add one.
  systemd.user.services.wireplumber = {
    after = [ "braun-loopback.service" ];
    wants = [ "braun-loopback.service" ];
  };

  services.pipewire.wireplumber.configPackages = [
    (pkgs.runCommand "nx809j-denial-camera-wireplumber" { } ''
      install -Dm644 ${./denial/50-nx809j-camera.conf} \
        "$out/share/wireplumber/wireplumber.conf.d/50-nx809j-camera.conf"
    '')
  ];
}

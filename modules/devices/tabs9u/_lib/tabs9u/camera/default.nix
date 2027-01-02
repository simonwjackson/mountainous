# The four cameras of the Galaxy Tab S9 Ultra for applications
# (docs/tabs9u-perpetua.md, "Cameras"). Phonewave's braun owns the camera hardware,
# as on asama: Denial's Camera app talks to it, and braun-loopback gives its
# cameras to every other app as webcams.
{ config, lib, pkgs, inputs, ... }:
let
  cfg = config.mountainous.tabs9u.cameras;
  inherit (cfg) braun;
  # /dev/video40 and up, in the order of loopback.toml.
  names = [ "Front camera" "Back camera" "Front ultrawide camera" "Back ultrawide camera" ];
  each = value: lib.concatMapStringsSep "," (_: toString value) names;
  # Text without machine code comes from the x86_64 builder, and braun is
  # cross-built there: the aarch64 builders are slow and full.
  buildPkgs = import pkgs.path { system = "x86_64-linux"; };
  test = buildPkgs.writeTextFile {
    name = "tabs9u-camera-test";
    destination = "/bin/tabs9u-camera-test";
    executable = true;
    text = ''
      #!${pkgs.runtimeShell}
      export PATH=${lib.makeBinPath (with pkgs; [ bash coreutils gst_all_1.gstreamer pipewire util-linux braun ])}:$PATH
      export GST_REGISTRY=/dev/null GST_PLUGIN_SYSTEM_PATH_1_0=${
        lib.makeSearchPath "lib/gstreamer-1.0" (with pkgs; [
          gst_all_1.gstreamer.out gst_all_1.gst-plugins-base gst_all_1.gst-plugins-good pipewire
        ])
      }
      exec ${pkgs.python3}/bin/python3 ${./test.py} --page ${./test.html} "$@"
    '';
  };
in
{
  options.mountainous.tabs9u.cameras = {
    enable = lib.mkOption {
      type = lib.types.bool;
      # The drivers are in both kernels, but this was made for Perpetua only.
      default = config.mountainous.tabs9u.kernel == "perpetua";
      description = "The cameras through Phonewave's braun and v4l2loopback webcams.";
    };
    braun = lib.mkOption {
      type = lib.types.package;
      default = import ./braun.nix { inherit pkgs buildPkgs inputs; };
      defaultText = "Phonewave's braun with the sensors of this tablet";
      description = "The camera service.";
    };
    app = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      # As asama's, and it ends when Denial ends its connection.
      default = import ../../../../denial/_session/denial/gpui-connection-end.nix (
        pkgs.callPackage ../../../../asama/_system/camera/denial-camera.nix {
          phonewave = inputs.nx809j-phonewave-camera;
          denialApps = inputs.nx809j-denial-apps-upstream;
          gpuiTouch = inputs.nx809j-gpui-touch;
        }
      );
      defaultText = "Denial's Camera app";
      description = "The camera app that talks to braun. null for none.";
    };
    webcamFormat = lib.mkOption {
      type = lib.types.enum [ "yuyv" "mjpeg" ];
      default = "yuyv";
      description = "What the webcams carry. mjpeg costs a JPEG for each picture, here and in the app.";
    };
    loopbackModule = lib.mkOption {
      type = lib.types.package;
      default = import ./v4l2loopback.nix {
        inherit lib;
        inherit (config.boot.kernelPackages) kernel;
        pkgs = buildPkgs;
      };
      defaultText = "v4l2loopback, built with the recipe of the tablet's kernel";
      description = "v4l2loopback for the kernel of this system.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ braun test ] ++ lib.optional (cfg.app != null) cfg.app;
    environment.etc = {
      "braun/loopback.toml".text = builtins.replaceStrings [ "[[camera]]\n" ] [
        "[[camera]]\nformat = \"${cfg.webcamFormat}\"\n"
      ] (builtins.readFile ./loopback.toml);
    } // lib.mapAttrs' (name: _: lib.nameValuePair "braun/${name}" { source = ./calibration + "/${name}"; })
      (builtins.readDir ./calibration);

    # Upstream's braun.sysusers. The system bus starts the daemon at the first call.
    users.groups.braun = { };
    users.users.braun = { isSystemUser = true; group = "braun"; extraGroups = [ "video" ]; };
    services.dbus.packages = [ braun ];
    systemd.packages = [ braun ];

    boot.extraModulePackages = [ cfg.loopbackModule ];
    boot.kernelModules = [ "v4l2loopback" ];
    # exclusive_caps: an app sees a camera, not an output. Chromium needs that.
    # max_buffers: not more than 4. The module gives every reader this number, and
    # PipeWire 1.6.8 asks for 4 and crashes when it gets more (spa_v4l2_use_buffers
    # writes past its list), which stops the sound too. The port has 4 as well.
    boot.extraModprobeConfig = ''
      options v4l2loopback devices=${toString (lib.length names)} video_nr=40,41,42,43 exclusive_caps=${each 1} max_buffers=4 card_label="${lib.concatStringsSep "," names}"
    '';
    # One writer per webcam. It opens a camera only while an app reads.
    systemd.user.services.braun-loopback = {
      wantedBy = [ "default.target" ];
      # Korri's own user has a session too. A second writer only fails, every 5 s, in the log.
      unitConfig.ConditionUser = "simon";
      # A webcam offers pictures only after braun-loopback has set the format, and
      # PipeWire looks once. So this unit is ready when all have one, or after 5 s.
      serviceConfig.ExecStartPost = "-${buildPkgs.writeScript "tabs9u-webcams-ready" ''
        #!${pkgs.runtimeShell}
        for _ in {1..50}; do
          ready=0
          for state in /sys/class/video4linux/video4[0-3]/state; do
            [ "$(< "$state")" != capture ] || ready=$((ready + 1))
          done
          [ "$ready" -lt ${toString (lib.length names)} ] || exit 0
          ${pkgs.coreutils}/bin/sleep 0.1
        done
      ''}";
    };
    systemd.user.services.wireplumber = {
      after = [ "braun-loopback.service" ];
      wants = [ "braun-loopback.service" ];
    };

    # The camera hardware has some 60 device nodes that give an app nothing: raw
    # sensor data at best. Only braun may open them. The number is between
    # systemd's 70-uaccess and 73-seat-late, which gives the nodes to the user.
    services.udev.packages = [
      (buildPkgs.writeTextDir "lib/udev/rules.d/72-tabs9u-cameras.rules" ''
        ACTION=="remove", GOTO="tabs9u_cameras_end"
        SUBSYSTEM=="video4linux", KERNEL=="v4l-subdev*", GROUP="braun", MODE="0660", TAG-="uaccess"
        SUBSYSTEM=="video4linux", KERNEL=="video*", ATTR{name}=="msm_vfe*", GROUP="braun", MODE="0660", TAG-="uaccess"
        SUBSYSTEM=="media", DRIVERS=="qcom-camss", GROUP="braun", MODE="0660", TAG-="uaccess"
        LABEL="tabs9u_cameras_end"
      '')
    ];
    # WirePlumber's libcamera monitor stays off: it would keep the focus motor open
    # and take the hardware from braun. The file also hides the raw nodes.
    services.pipewire.wireplumber.configPackages = [
      (buildPkgs.runCommand "tabs9u-camera-wireplumber" { } ''
        install -Dm644 ${inputs.nixos-nx809j}/device/50-nx809j-camera.conf \
          "$out/share/wireplumber/wireplumber.conf.d/50-tabs9u-camera.conf"
      '')
    ];
  };
}

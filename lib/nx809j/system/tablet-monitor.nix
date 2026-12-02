# The Galaxy Tab S11 Ultra as a wired monitor for asama, with Moreland
# (./tablet-monitor/package.nix): Denial output -> Adreno RGB->NV12 ->
# Iris HEVC hardware encoder -> ADB over USB -> the tablet's hardware HEVC
# decoder. The tablet's touch and S Pen come back as uinput devices.
#
# Plug the tablet (USB debugging on, the Moreland app installed) into the
# dock or the phone. udev starts moreland.service when a USB device of
# `vendorId` with an ADB interface appears; the unit stops on unplug. The
# first time, the tablet asks to allow simon's ADB key (~simon/.android).
#
# The unit runs as simon (his Wayland socket, the render node, /dev/video1)
# and is the only process given uinput (group uinput: hardware.uinput, which
# the kanata layer enables; simon is not a member) and the
# tablet's USB node (group moreland): denial-controls.nix keeps uinput away
# from the session user. Needs kernel patches 0015/0016 (Iris keyframe flag
# and frame rate). See ./tablet-monitor/README.md and docs/asama.md.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  cfg = config.mountainous.nx809j.tabletMonitor;
  # "2960x1848@120" -> [ 2960 1848 120 ] (./denial-virtual-output.nix).
  virtual =
    if cfg.virtualOutput == null then
      null
    else
      map lib.toInt (builtins.filter builtins.isString (builtins.split "[x@]" cfg.virtualOutput));
  moreland = pkgs.callPackage ./tablet-monitor/package.nix { src = inputs.moreland; };
  # A tablet on the phone's own USB-C port wins the host role (the phone then
  # shows up as a USB gadget on the tablet). This takes the host role back.
  # Manual on purpose: the port reports no partner identity, so an automatic
  # swap could not tell the tablet from zao's lifeline cable.
  usbHost = pkgs.writeShellApplication {
    name = "nx809j-usb-host";
    text = ''
      role=/sys/class/typec/port0/data_role
      if [ "$(id -u)" != 0 ]; then exec sudo "$0" "$@"; fi
      echo host > "$role"
      cat "$role"
    '';
  };
  args = lib.escapeShellArgs (
    (
      if virtual == null then
        [ "--attach-output" ]
      else
        [
          "--scale"
          (toString cfg.scale)
        ]
    )
    ++ [
      "--output-name"
      cfg.output
      "--codec"
      "hevc"
      "--width"
      (toString cfg.width)
      "--height"
      (toString cfg.height)
      "--fps"
      (toString cfg.fps)
      "--bitrate"
      (toString cfg.bitrateKbps)
    ]
  );
in
{
  options.mountainous.nx809j.tabletMonitor = {
    enable = lib.mkEnableOption "the tablet as a wired monitor (Moreland, Iris HEVC)";
    output = lib.mkOption {
      type = lib.types.str;
      default = if virtual == null then "DSI-1" else "HEADLESS-1";
      defaultText = lib.literalExpression ''if virtualOutput == null then "DSI-1" else "HEADLESS-1"'';
      description = "Denial output to stream. DSI-1 mirrors the panel; HEADLESS-1 is the extended desktop.";
    };
    width = lib.mkOption {
      type = lib.types.ints.positive;
      default = if virtual == null then 1216 else builtins.elemAt virtual 0;
      defaultText = lib.literalExpression "the width of virtualOutput, else 1216 (DSI-1)";
      description = "Width of `output` in pixels; Moreland checks it against the capture.";
    };
    height = lib.mkOption {
      type = lib.types.ints.positive;
      default = if virtual == null then 2688 else builtins.elemAt virtual 1;
      defaultText = lib.literalExpression "the height of virtualOutput, else 2688 (DSI-1)";
      description = "Height of `output` in pixels.";
    };
    fps = lib.mkOption {
      type = lib.types.ints.positive;
      default =
        if virtual == null || builtins.length virtual == 2 then 120 else builtins.elemAt virtual 2;
      description = "Capture, encode and leased output refresh rate in Hz.";
    };
    scale = lib.mkOption {
      type = lib.types.addCheck lib.types.number (scale: scale >= 0.25 && scale <= 8);
      default = 1.5;
      description = "Default scale of the leased Denial output. A saved per-output scale takes precedence.";
    };
    bitrateKbps = lib.mkOption {
      type = lib.types.ints.positive;
      default = 245000;
      description = ''
        HEVC CBR target; 245 Mbit/s is the Iris driver's maximum. 150 Mbit/s already
        kept fast text sharp (2026-11-26); at 245 with QP floor 1, scrolling text
        on HEADLESS-1 encoded in 3.65 ms median and round-tripped in 16.7 ms.
      '';
    };
    minQp = lib.mkOption {
      type = lib.types.ints.between 1 51;
      default = 1;
      description = ''
        Lowest HEVC QP the Iris encoder may use (MORELAND_IRIS_MIN_QP;
        Moreland's own default is 36). Measured on a still desktop,
        2026-12-02: 36 gave 31.0 dB PSNR at 0.73 Mbit/s and visible blocks,
        24 gave 38.1 dB, 12 gave 38.7 dB at 2.1 Mbit/s, 1 gave 39.0 dB at
        6.4 Mbit/s; the 4:2:0 conversion alone allows 43.0 dB. 1 = "max it
        out" (Simon, 2026-12-02); no added lag measured.
      '';
    };
    vendorId = lib.mkOption {
      type = lib.types.str;
      default = "04e8";
      description = "USB vendor of the tablet (Samsung). Other ADB devices do not start Moreland.";
    };
  };

  config = lib.mkIf cfg.enable {
    # Moreland binds its uinput devices only through that group.
    hardware.uinput.enable = true;
    environment.systemPackages = [
      moreland
      usbHost
    ];
    users.groups.moreland = { };

    # The Iris encoder's node number moves with probe order (video1 on one
    # boot, video16 on the next, after the camera nodes): a stable name.
    services.udev.extraRules = ''
      SUBSYSTEM=="video4linux", ATTR{name}=="qcom-iris-encoder", SYMLINK+="iris-encoder"
      SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="${cfg.vendorId}", ENV{ID_USB_INTERFACES}=="*:ff4201:*", GROUP="moreland", MODE="0660", TAG+="systemd", ENV{SYSTEMD_ALIAS}="/sys/subsystem/usb/moreland-tablet", ENV{SYSTEMD_WANTS}+="moreland.service"
    '';

    systemd.services.moreland = {
      description = "Tablet monitor (Moreland, Iris HEVC over ADB)";
      bindsTo = [ "sys-subsystem-usb-moreland\\x2dtablet.device" ];
      after = [ "sys-subsystem-usb-moreland\\x2dtablet.device" ];
      environment = {
        HOME = "/home/simon";
        XDG_RUNTIME_DIR = "/run/user/1000";
        WAYLAND_DISPLAY = "wayland-1";
        XDG_CURRENT_DESKTOP = "Denial";
        MORELAND_IRIS_DEVICE = "/dev/iris-encoder";
        MORELAND_IRIS_MIN_QP = toString cfg.minQp;
        RUST_LOG = "info";
      };
      serviceConfig = {
        User = "simon";
        SupplementaryGroups = [
          "moreland"
          "uinput"
          "video"
          "render"
        ];
        # "+": as root, before the switch to simon.
        ExecStartPre = "+${pkgs.kmod}/bin/modprobe uinput";
        ExecStart = "${moreland}/bin/moreland ${args}";
        # The ADB server Moreland starts belongs to this unit.
        KillMode = "control-group";
        Restart = "on-failure";
        RestartSec = 3;
      };
    };
  };
}

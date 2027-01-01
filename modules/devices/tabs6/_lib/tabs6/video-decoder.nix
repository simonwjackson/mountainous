# The decoder's firmware (Venus, qcom_iris) sometimes crashes as it starts: on
# 2027-01-01 in the first start of the installed system, in none of the trial
# starts before, with the same driver to the byte. The driver takes the error
# status 0x2 for a start, and cannot recover by itself. Two remedies, until the
# driver does:
{ config, lib, pkgs, ... }:
{
  # Our own driver module: a failed start switches the decoder off, and so does
  # five seconds without an open file. The installed one stayed on for good.
  boot.extraModulePackages = [
    (import ./iris-module.nix { inherit (config.boot.kernelPackages) kernel; inherit lib; })
  ];

  # Load the driver once more when its firmware failed. Not ordered before the
  # session: a driver that hangs must not keep the tablet from starting.
  systemd.services.tabs6-video-decoder = {
    description = "Start the Tab S6 video decoder again if its firmware crashed";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-udev-trigger.service" ];
    restartIfChanged = false;
    path = [ pkgs.kmod pkgs.systemd pkgs.gnugrep ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      TimeoutStartSec = 90;
    };
    script = builtins.readFile ./video-decoder.sh;
  };

  # WirePlumber opens every V4L2 node to look for cameras, and with a crashed
  # decoder it then gave no sound. This tablet has no camera in V4L2. The
  # libcamera monitor stays on for a USB camera.
  # Not `device.disabled` in a rule for this one device: in 0.5.17 that hook
  # returns without an answer (monitors/v4l2/create-device.lua, corrected
  # upstream later), and WirePlumber handles one event at a time.
  services.pipewire.wireplumber.extraConfig."52-tabs6-no-v4l2"."wireplumber.profiles".main."monitor.v4l2" =
    "disabled";
}

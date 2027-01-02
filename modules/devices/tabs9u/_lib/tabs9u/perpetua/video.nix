# The video decoder of the SM8550 (Iris), docs/tabs9u-perpetua.md "Video".
# Nothing here starts by itself:
#
#   systemctl start tabs9u-video-decoder
#
# loads its drivers for this boot. After a reset the next boot is a normal one, and
# the unit stays off until /var/lib/tabs9u/video-decoder-started is gone.
{ config, lib, pkgs, inputs, ... }:
let
  guarded = config.system.build.tabs9uGuarded;
  provision = "${inputs.gts9u}/packaging/ubuntu-gts9u-device/usr/libexec/ubuntu-gts9u-fingerprint-provision";
in
{
  options.mountainous.tabs9u.videoDecoder.enable = lib.mkEnableOption ''
    the hardware video decoder: the built-in tree that has it, the units and the test
    program. They load no driver by themselves. The kernel is the same build'';

  config = lib.mkMerge [
    # With the tree of the decoder udev would load the driver in each boot.
    (lib.mkIf (config.mountainous.tabs9u.kernel == "perpetua") {
      boot.blacklistedKernelModules = [ "qcom_iris" ];
    })
    (lib.mkIf (config.mountainous.tabs9u.kernel == "perpetua" && config.mountainous.tabs9u.videoDecoder.enable) {
      systemd.services.tabs9u-video-files = {
        description = "Copy the video decoder's firmware from the Android partitions";
        path = [ pkgs.util-linux pkgs.kmod ];
        restartIfChanged = false;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          TimeoutStartSec = 60;
          PrivateMounts = true;
          ExecStart = "${pkgs.python3}/bin/python3 -B ${./video-files.py} ${provision}";
        };
      };
      systemd.services.tabs9u-video-decoder = {
        description = "Load the drivers of the video decoder";
        requires = [ "tabs9u-video-files.service" ];
        after = [ "tabs9u-video-files.service" "tabs9u-panel.service" "tabs9u-adsp.service" ];
        path = [ pkgs.kmod ];
        restartIfChanged = false;
        serviceConfig = { Type = "oneshot"; RemainAfterExit = true; TimeoutStartSec = 120; KillMode = "mixed"; TimeoutStopSec = 15; };
        script = ''
          exec ${guarded} video-decoder ${pkgs.bash}/bin/bash -eu ${./video-decoder.sh}
        '';
      };
      environment.systemPackages = [
        (pkgs.writeShellApplication {
          name = "tabs9u-video-test";
          runtimeInputs = with pkgs; [ coreutils gawk gnugrep ffmpeg gst_all_1.gstreamer ];
          runtimeEnv.GST_PLUGIN_SYSTEM_PATH_1_0 = lib.makeSearchPathOutput "lib" "lib/gstreamer-1.0"
            (with pkgs.gst_all_1; [ gstreamer gst-plugins-base gst-plugins-good gst-plugins-bad ]);
          text = builtins.readFile ./tests/video-test.sh;
        })
        (pkgs.writeShellApplication {
          name = "tabs9u-video-day";
          runtimeInputs = with pkgs; [ coreutils curl findutils gawk gnugrep gnused jq procps systemd util-linux ];
          text = builtins.readFile ./tests/video-day.sh;
        })
      ];
    })
  ];
}

# The video decoder of the SM8550 (Iris), docs/tabs9u-perpetua.md "Video".
# tabs9u-video-decoder loads its drivers at each boot, about 100 seconds after the start:
# when tabs9u-adsp has succeeded, and never without it. No target waits for it. After a
# reset the next boot is a normal one without the decoder, and it stays off until
# /var/lib/tabs9u/video-decoder-started is gone.
{ config, lib, pkgs, inputs, ... }:
let
  guarded = config.system.build.tabs9uGuarded;
  provision = "${inputs.gts9u}/packaging/ubuntu-gts9u-device/usr/libexec/ubuntu-gts9u-fingerprint-provision";
in
{
  options.mountainous.tabs9u.videoDecoder.enable = lib.mkEnableOption ''
    the hardware video decoder: the built-in tree that has it, the units and the test
    program. It starts by itself after the audio DSP. The kernel is the same build'';

  config = lib.mkMerge [
    # With the tree of the decoder udev would load the driver early in each boot, and the
    # votes of the boot would go before the suspend cycle of the panel. videocc_sm8550 is on
    # the list of ../board.nix.
    (lib.mkIf (config.mountainous.tabs9u.kernel == "perpetua") {
      boot.blacklistedKernelModules = [ "qcom_iris" ];
    })
    (lib.mkIf (config.mountainous.tabs9u.kernel == "perpetua" && config.mountainous.tabs9u.videoDecoder.enable) {
      # Its timer starts the DSP, and that start brings the decoder with it. (OnSuccess would
      # wait until the unit of the DSP stops, and that is the shutdown.)
      systemd.services.tabs9u-adsp.wants = [ "tabs9u-video-decoder.service" ];
      systemd.services.tabs9u-video-files = {
        after = [ "tabs9u-adsp.service" ];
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
        # Not "requires": a start by hand must not start the DSP too early. The others are
        # there because they use the DSP and the power rails whose votes go here.
        requisite = [ "tabs9u-adsp.service" ];
        after = map (name: "tabs9u-${name}.service") [ "video-files" "panel" "adsp" "sensors" "cameras" "qcomtee" ];
        path = [ pkgs.kmod ];
        restartIfChanged = false;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          TimeoutStartSec = 120;
          KillMode = "mixed";
          # The five steps take about 30 seconds. A restart in the middle waits for them, else
          # it would look like a hang, and the next boot would have no decoder.
          TimeoutStopSec = 60;
        };
        script = ''
          exec ${guarded} video-decoder ${pkgs.bash}/bin/bash -eu ${./video-decoder.sh}
        '';
        # At a second start in one boot guarded says so and does nothing. That is no success
        # when the first start failed.
        postStart = "grep -qsx qcom-iris-decoder \${TABS9U_TEST_SYS:-/sys}/class/video4linux/video*/name";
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

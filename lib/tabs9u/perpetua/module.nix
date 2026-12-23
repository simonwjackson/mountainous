# The choice between the two kernels, and what the system needs with Perpetua.
{ config, lib, pkgs, ... }:
{
  options.mountainous.tabs9u.kernel = lib.mkOption {
    type = lib.types.enum [ "port" "perpetua" ];
    default = "port";
    description = ''
      The kernel of the Galaxy Tab S9 Ultra. "port" is Linux 7.2.9 with the
      patches of the gts9u Ubuntu port. "perpetua" is linux-perpetua, the kernel
      that asama runs, with this tablet added (docs/tabs9u-perpetua.md).
    '';
  };

  config = lib.mkIf (config.mountainous.tabs9u.kernel == "perpetua") {
    services.korriProduct.kernel.overrideReason =
      lib.mkForce "SM-X910 runs linux-perpetua with the drivers of the gts9uwifi port.";

    # The panel starts only after one suspend cycle (tabs9u-panel). When the
    # audio DSP starts during that cycle, the microphones stay silent, and the
    # Wi-Fi firmware can hang the resume. Both drivers are modules here, so
    # they can wait. A blacklisted module loads only by name.
    boot.blacklistedKernelModules = [ "qcom_q6v5_pas" "ath12k_wifi7" ];
    systemd.services.tabs9u-late-drivers = {
      description = "Start the audio DSP and Wi-Fi after the panel's suspend cycle";
      wantedBy = [ "multi-user.target" ];
      after = [ "tabs9u-panel.service" ];
      path = [ pkgs.kmod ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      script = "modprobe -a qcom_q6v5_pas ath12k_wifi7";
    };
  };
}

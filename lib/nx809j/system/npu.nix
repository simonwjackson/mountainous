# The CDSP (the NPU's processor) and FastRPC to it.
#
# The kernel boots the CDSP (../kernel/patches/0021); its FastRPC node gives
# /dev/fastrpc-cdsp and /dev/fastrpc-cdsp-secure. Qualcomm's open fastrpc
# (./npu/fastrpc.nix) runs cdsprpcd, the listener of the CDSP's root
# process, and gives libcdsprpc to programs. A user process on the CDSP
# runs in a shell, fastrpc_shell_3 (signed) or fastrpc_shell_unsigned_3,
# which are Qualcomm-signed files of the phone's stock dsp partition, in
# the phone's own firmware (../firmware, share/qcom/.../NX809J-npu). This
# module links them to /run/current-system/sw/lib/rfsa/adsp, the first
# directory libcdsprpc searches.
#
# As Phonewave's fastrpc package does (services/dsp/fastrpc): only the
# CDSP. hexagonrpcd keeps the ADSP (audio.nix, denial-sensors.nix);
# upstream's 60-fastrpc.rules would start adsprpcd on the ADSP's node.
#
# Smoke test, as root: fastrpc_test -d 3 -U 1 -t linux -a v75
# (docs/asama.md, "NPU").
{
  pkgs,
  inputs,
  nx809jFirmware,
  ...
}:
let
  fastrpc = pkgs.callPackage ./npu/fastrpc.nix { src = inputs.nx809j-fastrpc; };

  # The stock dsp/cdsp directory: the shells and the stock skeletons.
  cdspLibs = pkgs.runCommand "nx809j-cdsp-dsp-libs" { } ''
    mkdir -p $out/lib/rfsa
    ln -s ${nx809jFirmware}/share/qcom/kaanapali/Nubia/NX809J-npu/dsp/cdsp $out/lib/rfsa/adsp
  '';

  # The kernel creates the node when the CDSP's FastRPC GLINK channel opens,
  # after remoteproc booted the CDSP. Start at that device event.
  device = "dev-fastrpc\\x2dcdsp.device";
in
{
  _module.args.nx809jFastrpc = fastrpc;

  environment.systemPackages = [
    fastrpc
    cdspLibs
  ];

  # Upstream's sysusers group; programs that use the CDSP join it.
  users.groups.fastrpc = { };

  # Upstream's rule for the CDSP only (files/60-fastrpc.rules).
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="misc", KERNEL=="fastrpc-cdsp", OWNER="root", GROUP="fastrpc", MODE="0640", TAG+="systemd", ENV{SYSTEMD_WANTS}+="cdsprpcd.service"
    ACTION=="add", SUBSYSTEM=="misc", KERNEL=="fastrpc-cdsp-secure", TAG+="systemd", ENV{SYSTEMD_WANTS}+="cdsprpcd.service"
  '';

  # Upstream's files/cdsprpcd.service.in, bound to the node.
  systemd.services.cdsprpcd = {
    description = "Default listener for the CDSP's root process (cdsprpcd)";
    bindsTo = [ device ];
    after = [ device ];
    unitConfig.ConditionPathExists = "/dev/fastrpc-cdsp";
    serviceConfig = {
      Type = "exec";
      ExecStart = "${fastrpc}/bin/cdsprpcd";
      Restart = "on-failure";
      RestartSec = 5;
      RestartForceExitStatus = "SIGTERM";
      # AEE_EITEMBUSY: another listener holds the root process.
      RestartPreventExitStatus = 32;
      DevicePolicy = "closed";
      DeviceAllow = [
        "/dev/fastrpc-cdsp rw"
        "/dev/fastrpc-cdsp-secure rw"
        "/dev/dma_heap/system rw"
      ];
      ProtectSystem = "strict";
      ProtectHome = true;
      NoNewPrivileges = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      PrivateTmp = true;
    };
  };
}

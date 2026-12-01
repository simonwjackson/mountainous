# Audio and the firmware in the closure.
#
# From the port's device/rootfs (Reixo0/nx809j-mainline 6a674f0):
#   usr/share/alsa/ucm2/...                      UCM profile (./device/ucm2)
#   usr/lib/modules-load.d/nx809j-audio.conf     LPASS macros, SoundWire
#   usr/lib/systemd/system/nx809j-audio-hexagonrpcd.service
#   fedora/hexagonrpc/0001-hexagonrpcd-create-the-audio-PD.patch
#   fedora/rpm/hexagonrpc.spec                   hexagonrpc da7a374
# and the topology from audio/topology (../audio/topology.nix).
{
  config,
  lib,
  pkgs,
  inputs,
  nx809jFirmware,
  ...
}:
let
  # hexagonrpc at the commit the port packages, with its audio PD patch
  # (-a creates the static audio PD; file-backed fopen for the voice modules).
  hexagonrpc = pkgs.hexagonrpc.overrideAttrs (old: {
    version = "0.5.0-unstable-da7a374";
    src = inputs.nx809j-hexagonrpc;
    patches = (old.patches or [ ]) ++ [ ./hexagonrpc/0001-hexagonrpcd-create-the-audio-PD.patch ];
  });

  # The directory the port serves to the audio PD
  # (/usr/share/qcom/kaanapali/Nubia/NX809J-audio there): the ADSP's voice
  # modules from Android's vendor/dsp/adsp, in the phone's own firmware
  # (../firmware, share/qcom/...).
  audioRoot = "${nx809jFirmware}/share/qcom/kaanapali/Nubia/NX809J-audio";

  # alsa-ucm-conf plus the NX809J profile, as tabs6 layers its own.
  ucm2 = pkgs.runCommand "nx809j-ucm2" { } ''
    mkdir -p $out
    cp -r ${pkgs.alsa-ucm-conf}/share/alsa/ucm2/. $out/
    chmod -R u+w $out
    cp -r ${./device/ucm2}/. $out/
  '';

  # Adreno 840 microcode: from linux-firmware, not from the phone (port
  # firmware/README.md: mainline does not work with the phone's newer GMU
  # firmware; scripts/pack-firmware.py names the three files).
  gpuMicrocode = pkgs.runCommand "nx809j-gpu-microcode" { } ''
    mkdir -p $out/lib/firmware/qcom
    for f in gen80200_sqe.fw gen80200_gmu.bin gen80200_aqe.fw; do
      src=${pkgs.linux-firmware}/lib/firmware/qcom/$f
      if [ -e "$src" ]; then cp "$src" $out/lib/firmware/qcom/
      elif [ -e "$src.zst" ]; then cp "$src.zst" $out/lib/firmware/qcom/
      else echo "linux-firmware has no qcom/$f" >&2; exit 1
      fi
    done
  '';

  topology = pkgs.callPackage ../audio/topology.nix { library = inputs.nx809j-audioreach; };
in
{
  options.nx809j.publicFirmware = lib.mkOption {
    type = lib.types.package;
    readOnly = true;
    description = "The redistributable NX809J firmware in the closure: GPU microcode and the audio topology.";
  };

  config = {
    _module.args.nx809jHexagonrpc = hexagonrpc;

    # Real files, not symlinks: NixOS compresses hardware.firmware and links
    # each compressed file to its source, which must sit in the same tree.
    nx809j.publicFirmware = pkgs.runCommand "nx809j-public-firmware" { } ''
      mkdir -p $out
      cp -rL --no-preserve=mode ${gpuMicrocode}/. ${topology}/. $out/
    '';
    # The phone's own firmware (../firmware) and the files above. Both reach
    # the kernel and tqftpserv through /run/current-system/firmware, the
    # firmware_class.path NixOS sets. The phone's firmware is proprietary:
    # the closure that carries it must never go to a binary cache.
    hardware.firmware = [
      nx809jFirmware
      config.nx809j.publicFirmware
    ];
    # Signed remoteproc images stay byte for byte as the port installs them.
    hardware.firmwareCompression = "none";
    hardware.enableRedistributableFirmware = lib.mkForce false;

    # nx809j-audio.conf: load the codec macros and SoundWire controllers at
    # boot; on some boots they were never requested and there was no card.
    environment.etc."modules-load.d/nx809j-audio.conf".source = ./device/nx809j-audio.conf;

    # nx809j-audio-hexagonrpcd.service: serves the ADSP's voice modules
    # (Fluence) to its audio PD.
    systemd.services.nx809j-audio-hexagonrpcd = {
      description = "RedMagic 11 Pro audio PD modules for the ADSP (hexagonrpcd)";
      wantedBy = [ "multi-user.target" ];
      unitConfig.ConditionPathExists = "${audioRoot}/dsp";
      serviceConfig = {
        Type = "exec";
        ExecStart = "${hexagonrpc}/bin/hexagonrpcd -f /dev/fastrpc-adsp-secure -d adsp -a -R ${audioRoot}";
        Restart = "always";
        RestartSec = 1;
        PrivateDevices = true;
        DevicePolicy = "closed";
        DeviceAllow = "/dev/fastrpc-adsp-secure rw";
        BindPaths = "/dev/fastrpc-adsp-secure";
        ProtectSystem = "strict";
        ProtectHome = true;
        NoNewPrivileges = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        PrivateTmp = true;
      };
    };

    # Preserve the port's SPA-JSON roles configuration as shipped.
    services.pipewire.wireplumber.configPackages = [
      (pkgs.runCommand "nx809j-denial-roles" { } ''
        install -Dm644 ${./denial/50-nx809j-roles.conf} \
          $out/share/wireplumber/wireplumber.conf.d/50-nx809j-roles.conf
      '')
    ];

    # PipeWire with the NX809J UCM profile. As on the tabs6 console, only
    # simon's user manager runs it: root's manager on an SSH login would open
    # the card first.
    security.rtkit.enable = true;
    services.pipewire = {
      enable = true;
      alsa.enable = true;
      pulse.enable = true;
      wireplumber.enable = true;
    };
    environment.sessionVariables.ALSA_CONFIG_UCM2 = "${ucm2}";
    systemd.user.services.wireplumber.environment.ALSA_CONFIG_UCM2 = "${ucm2}";
    systemd.user.services.pipewire.environment.ALSA_CONFIG_UCM2 = "${ucm2}";
    systemd.user.services.pipewire = {
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = "simon";
    };
    systemd.user.services.wireplumber = {
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = "simon";
    };
    systemd.user.services.pipewire-pulse.unitConfig.ConditionUser = "simon";
  };
}

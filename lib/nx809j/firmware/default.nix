# The phone's own firmware, laid out as the port's scripts/firmware-files.sh
# maps it (Reixo0/nx809j-mainline 6a674f0), with the .mdt/.bNN images
# squashed into .mbn as its scripts/pack-firmware.py does (./squash.py):
#
#   lib/firmware/qcom/kaanapali/nubia/nx809j/
#     gen80200_zap.mbn vpu40_2v.mbn                        vendor/firmware
#     aw88461_acf.bin  (from aw882xx_acf.bin)              vendor/firmware
#     aw9620x_reg_0.bin aw9620x_reg_1.bin                  vendor/firmware
#     adsp adsp_dtb cdsp cdsp_dtb modem modem_dtb ipa_fws .mbn   modem/image (squashed)
#     modemr.jsn modem_pr/ modem_oem/                      modem/image
#     soccp.mbn soccp_dtb.mbn                              soccp/image
#   lib/firmware/ath12k/PEACH/hw2.0/
#     amss.bin m3.bin aux_ucode.bin board.bin regdb.bin qdss_trace_config.cfg
#                                                          modem/image/peach
#   lib/firmware/qca/brhbtfw20.mbn brhbtnv20.*             bluetooth/image
#   share/qcom/kaanapali/Nubia/NX809J-audio/dsp/adsp/*     dsp/adsp
#                                    (firmware-files.sh share; audio.nix)
#   share/qcom/kaanapali/Nubia/NX809J-npu/dsp/cdsp/*       dsp/cdsp
#                                    (the CDSP's FastRPC shells; npu.nix)
#   share/qcom/kaanapali/Nubia/NX809J/sensors/           vendor and persist
#                                    (denial-sensors.nix)
#
# Not here: the Adreno 840 microcode (linux-firmware) and the audio topology
# (built from source); both are in the closure (../system/audio.nix). The
# voice call profile voice.bin is generated from the ACDB on a PC and is not
# part of this input.
#
# The input is one tarball made by ./make-tarball.sh from the phone's EDL
# dumps and added to the store by hash (../system/README.md). The console
# carries the output in hardware.firmware and serves share/qcom to
# hexagonrpcd (../system/audio.nix). It is proprietary: this derivation, its
# output and any closure that holds it never go to a binary cache.
{
  lib,
  stdenvNoCC,
  requireFile,
  python3,
}:
let
  tarball = requireFile {
    name = "nx809j-firmware.tar.gz";
    sha256 = "36bee5596a6ab26f32ef440d47368c982325544d9882314a0bc03ee7a2b1a544";
    message = ''
      nx809j-firmware.tar.gz holds the NX809J's own firmware, taken from its
      EDL dumps. It is proprietary and is not in the repository. Make it and
      add it to the store with:

        nix run .#nx809j-firmware-tarball -- ~/nx809j-edl/firmware ~/.local/state/korri/nx809j-firmware-cdsp ~/nx809j-edl/backup/pass1/persist.img
        nix-store --add-fixed sha256 ~/.local/state/korri/nx809j-firmware-cdsp/nx809j-firmware.tar.gz
    '';
  };
  dev = "qcom/kaanapali/nubia/nx809j";
  wifi = "ath12k/PEACH/hw2.0";
in
stdenvNoCC.mkDerivation {
  name = "nx809j-device-firmware";
  src = tarball;
  sourceRoot = ".";
  nativeBuildInputs = [ python3 ];
  preferLocalBuild = true;
  allowSubstitutes = false;

  buildPhase = ''
    runHook preBuild
    fw=$out/lib/firmware
    mkdir -p $fw/${dev} $fw/${wifi} $fw/qca

    vfw=vendor/firmware
    img=modem/image

    # scripts/firmware-files.sh: GPU zap shader, video codec, speaker tuning,
    # shoulder trigger registers.
    cp $vfw/gen80200_zap.mbn $vfw/vpu40_2v.mbn $fw/${dev}/
    cp $vfw/aw882xx_acf.bin $fw/${dev}/aw88461_acf.bin
    cp $vfw/aw9620x_reg_0.bin $vfw/aw9620x_reg_1.bin $fw/${dev}/

    # scripts/pack-firmware.py: squash the split remoteproc images.
    for name in adsp adsp_dtb cdsp cdsp_dtb modem modem_dtb ipa_fws; do
      python3 ${./squash.py} $img/$name.mdt $fw/${dev}/$name.mbn
    done

    # The modem loads these over tqftpserv from next to modem.mbn.
    cp $img/modemr.jsn $fw/${dev}/
    cp -r $img/modem_pr $img/modem_oem $fw/${dev}/

    cp soccp/image/soccp.mbn soccp/image/soccp_dtb.mbn $fw/${dev}/

    # Wi-Fi under ath12k's names (scripts/install-wifi-firmware.sh).
    for p in amss.bin:amss20.bin m3.bin:phy_ucode20.elf aux_ucode.bin:aux_ucode20.elf \
        board.bin:bdwlan.elf regdb.bin:regdb.bin qdss_trace_config.cfg:qdss_trace_config_v2.cfg; do
      cp $img/peach/''${p#*:} $fw/${wifi}/''${p%%:*}
    done

    # Bluetooth (Brahma) rampatch and NVM files, same names.
    cp bluetooth/image/brhbtfw20.mbn bluetooth/image/brhbtnv20.* $fw/qca/

    # The ADSP's voice modules for the audio PD (nx809j-audio-hexagonrpcd).
    mkdir -p $out/share/qcom/kaanapali/Nubia/NX809J-audio/dsp
    cp -r dsp/adsp $out/share/qcom/kaanapali/Nubia/NX809J-audio/dsp/

    # The CDSP's FastRPC shells and stock skeletons (../system/npu.nix).
    mkdir -p $out/share/qcom/kaanapali/Nubia/NX809J-npu/dsp
    cp -r dsp/cdsp $out/share/qcom/kaanapali/Nubia/NX809J-npu/dsp/

    # Read-only FastRPC filesystem for the sensors PD (port firmware/nx809j-firmware.sh).
    sensorRoot=$out/share/qcom/kaanapali/Nubia/NX809J
    mkdir -p "$sensorRoot"
    cp -r sensors "$sensorRoot/"

    chmod -R u+w,a+rX $out
    runHook postBuild
  '';

  doCheck = true;
  checkPhase = ''
    fw=$out/lib/firmware
    for f in ${dev}/gen80200_zap.mbn ${dev}/vpu40_2v.mbn ${dev}/aw88461_acf.bin \
      ${dev}/aw9620x_reg_0.bin ${dev}/aw9620x_reg_1.bin ${dev}/modemr.jsn \
      ${dev}/soccp.mbn ${dev}/soccp_dtb.mbn \
      ${wifi}/amss.bin ${wifi}/m3.bin ${wifi}/aux_ucode.bin ${wifi}/board.bin \
      ${wifi}/regdb.bin ${wifi}/qdss_trace_config.cfg qca/brhbtfw20.mbn qca/brhbtnv20.bin; do
      test -s "$fw/$f" || { echo "missing $f"; exit 1; }
    done
    for name in adsp adsp_dtb cdsp cdsp_dtb modem modem_dtb ipa_fws; do
      f=$fw/${dev}/$name.mbn
      [ "$(head -c4 "$f" | od -An -c | tr -d ' ')" = '177ELF' ] || { echo "$f is not an ELF"; exit 1; }
      [ "$(stat -c%s "$f")" -gt "$(stat -c%s modem/image/$name.mdt)" ] || { echo "$f has no segments"; exit 1; }
    done
    test -d $fw/${dev}/modem_pr
    test -d $fw/${dev}/modem_oem
    test -s $out/share/qcom/kaanapali/Nubia/NX809J-audio/dsp/adsp/fastrpc_shell_0
    for f in fastrpc_shell_3 fastrpc_shell_unsigned_3; do
      test -s $out/share/qcom/kaanapali/Nubia/NX809J-npu/dsp/cdsp/$f
    done
    sensorRoot=$out/share/qcom/kaanapali/Nubia/NX809J/sensors
    test -s "$sensorRoot/sns_reg.conf"
    test -n "$(find "$sensorRoot/config" -type f -size +0c -print -quit)"
    test -n "$(find "$sensorRoot/registry" -type f -size +0c -print -quit)"
  '';
  dontInstall = true;
  # Signed blobs must stay byte-identical: no patchelf, strip or shebang fixes.
  dontFixup = true;

  meta = {
    description = "Nubia RedMagic 11 Pro (NX809J) device firmware from the phone's own EDL dumps";
    license = lib.licenses.unfree;
    platforms = lib.platforms.all;
  };
}

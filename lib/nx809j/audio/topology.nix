# The AudioReach topology (the ADSP's audio graph), built as the port's
# scripts/build-topology.sh builds it (Reixo0/nx809j-mainline 6a674f0):
#
#   m4 -I "$LIB" -D NX809J_SPK_SD_LINE=SD_LINE_IDX_I2S_$SD_LINE \
#     audio/topology/Nubia-NX809J.m4 > Nubia-NX809J.conf
#   alsatplg -c Nubia-NX809J.conf -o Nubia-NX809J-tplg.bin
#
# with SD_LINE=SD1 (its default: the speakers are on primary MI2S data line
# SD1) and LIB the m4 library of infiniti-mainline/audioreach-topology. The
# port clones that library unpinned (tools/dl/infiniti-tplg); here it is
# pinned to its main branch on 2026-11-30. ./Nubia-NX809J.m4 is a copy of
# the port's audio/topology/Nubia-NX809J.m4.
#
# Built from source, so it is redistributable and goes in the closure as
# qcom/kaanapali/Nubia-NX809J-tplg.bin (scripts/firmware-files.sh).
{
  runCommand,
  m4,
  alsa-utils,
  # infiniti-mainline/audioreach-topology (flake input nx809j-audioreach).
  library,
}:
let
  sdLine = "SD1";
in
runCommand "nx809j-audio-topology"
  {
    nativeBuildInputs = [
      m4
      alsa-utils
    ];
  }
  ''
    m4 -I ${library} -D NX809J_SPK_SD_LINE=SD_LINE_IDX_I2S_${sdLine} \
      ${./Nubia-NX809J.m4} > Nubia-NX809J.conf
    mkdir -p $out/lib/firmware/qcom/kaanapali
    alsatplg -c Nubia-NX809J.conf -o $out/lib/firmware/qcom/kaanapali/Nubia-NX809J-tplg.bin
    test -s $out/lib/firmware/qcom/kaanapali/Nubia-NX809J-tplg.bin
  ''

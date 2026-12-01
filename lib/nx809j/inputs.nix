# The phone's own files that the boot chain needs. They are proprietary or
# phone-specific, so they never go into git or a binary cache: each enters
# the store by hash (requireFile), staged once on the build host with
# `nix run .#nx809j-stage-inputs` (README.md, "Phone inputs").
#
# Hashes recorded 2026-11-30 from ~/nx809j-edl on zao. `path` is relative to
# that directory. This list is the one record; the stage tool reads it too.
{ requireFile }:
let
  spec = {
    # The phone's uefi_a partition (EDL dump, backup/pass1/SHA256SUMS): its
    # Qualcomm/Nubia UEFI drivers go into Mu-Silicium (make-binaries.sh).
    uefi_a = {
      name = "uefi_a.img";
      sha256 = "7feb6d76100b3bd3afdd869e6631fd2a2013bdfcc3b1ea67b696d4b5780e918e";
      path = "backup/pass1/uefi_a.img";
    };
    # The official 11.0.18MR1_GB ABL: the image in abl_a now (abl_a.img is
    # it zero-padded to 1 MiB). Canoe's patcher turns it into boot_a.efi.
    abl = {
      name = "abl_B18MR1.img";
      sha256 = "c54776b0aa94026981f7b32759fc6e6c9e3204678c26e53e77aeb64e8b6dfb30";
      path = "official-abl/abl_B18MR1.img";
    };
    # vbmeta_a (EDL dump). canoe-image requires a vbmeta to derive the Mode 2
    # profile sidecar; the Android entry boots in Mode 0, which ignores it.
    vbmeta_a = {
      name = "vbmeta_a.img";
      sha256 = "41650a27ee1d690ef6ae84226d3f6227fe222897b0aa48181e6b95932388d85c";
      path = "backup/pass1/vbmeta_a.img";
    };
    # edl-ng printgpt of every LUN. The GPT check builds its synthetic LUN 0
    # from it; the real change compares the phone's raw sectors against it.
    gpt_txt = {
      name = "gpt.txt";
      sha256 = "1f5179b4eb030174c4d902867e4ddc89e3b8a4ec007ec366e704031f79ffa5e3";
      path = "backup/gpt.txt";
    };
  };
  input =
    s:
    requireFile {
      inherit (s) name sha256;
      message = ''
        ${s.name} is a file from the NX809J itself (~/nx809j-edl/${s.path}).
        It is never downloaded or committed. Stage it on the build host:
          nix run .#nx809j-stage-inputs -- ~/nx809j-edl
      '';
    };
in
builtins.mapAttrs (_: input) spec
// {
  inherit spec;
}

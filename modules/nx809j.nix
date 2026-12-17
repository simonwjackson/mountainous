# The Nubia RedMagic 11 Pro (NX809J, SM8850): the `nx809j` layer. Host
# asama (modules/hosts/asama.nix).
#
# The hardware support is the public flake nixos-nx809j
# (github:simonwjackson/nixos-nx809j): kernel, firmware import, the Canoe and
# Mu-Silicium boot chain, audio, modem, sensors, sleep. This layer enables it
# with this phone's own files and adds Simon's system (lib/nx809j/system).
# docs/asama.md describes the phone and its recovery.
#
# The phone's own files (firmware, uefi_a, ABL, vbmeta, gpt.txt) enter the
# store by hash (requireFile) on the build host. They are unfree, and the
# firmware rides in the system closure: no derivation here, and no closure
# of asama, may go to a binary cache (the nix-extras CI builds only the
# attributes it lists; none of these).
{
  inputs,
  config,
  lib,
  ...
}:
let
  hostSystem = "x86_64-linux";
  chain = config.flake.nixosConfigurations.asama.config.system.build.nx809j;
in
{
  nixos.modules.nx809j = {
    imports = [
      inputs.nixos-nx809j.nixosModules.default
      ../lib/nx809j/system/configuration.nix
    ];

    hardware.nx809j = {
      enable = true;
      # The NPU as a native part of the phone (docs/asama.md, "NPU"): the
      # QNN runtime system-wide (Qualcomm's licence accepted; unfree, never
      # in a cache), npud for games, and the NPU for Simon and for Korri's
      # games, which run as user korri.
      npu = {
        qnn.enable = true;
        # npud's RIFE frame generation, for Gamescope's --npu-interpolate
        # (korri-os/plugins patch 0010, per game through the Korri setting
        # video.npu-interpolate). The weights are free and built with
        # PyTorch on the build host (nixos-nx809j docs/npu.md).
        npud.frameGeneration.enable = true;
        users = [
          "simon"
          "korri"
        ];
      };
      # nx809j-firmware.tar.gz with the sensors registry and the CDSP shells
      # (its docs/firmware.md).
      firmware.tarballHash = "36bee5596a6ab26f32ef440d47368c982325544d9882314a0bc03ee7a2b1a544";
      # Linux starts through ABL (Canoe entry linux-abl, Mu-Silicium without
      # TzDxe in recovery_a), which the fingerprint needs; the Mu entry
      # stays in Canoe's menu (docs/asama.md, "Boot").
      # Off since 2026-12-17 14:23: with goodix-secure-storage running, the
      # ABL boot hard-resets in s2idle within minutes (3 of 3; docs/asama.md,
      # "Hard reset at s2idle entry"). recovery_a keeps the ABL Mu and
      # canoe.cfg keeps the linux-abl entry; nothing arms it.
      bootChain.via = "mu";
      # The under-display fingerprint: Phonewave's Goodix stack, enrolled
      # and checked by Denial. The trusted app comes from the phone's modem
      # partition (nixos-nx809j docs/fingerprint.md), recorded 2026-12-17.
      # Needs bootChain.via = "abl".
      fingerprint = {
        enable = false;
        firmwareHash = "0a31924769bf1103663edb0792fdd7af6aecb07bb4da62501b8f3dcab68967cd";
        users = [ "simon" ];
      };
      # Recorded 2026-11-30 from ~/nx809j-edl on zao.
      bootChain.phoneFiles = {
        uefi_a = {
          name = "uefi_a.img";
          sha256 = "7feb6d76100b3bd3afdd869e6631fd2a2013bdfcc3b1ea67b696d4b5780e918e";
        };
        abl = {
          name = "abl_B18MR1.img";
          sha256 = "c54776b0aa94026981f7b32759fc6e6c9e3204678c26e53e77aeb64e8b6dfb30";
        };
        vbmeta_a = {
          name = "vbmeta_a.img";
          sha256 = "41650a27ee1d690ef6ae84226d3f6227fe222897b0aa48181e6b95932388d85c";
        };
        gpt_txt = {
          name = "gpt.txt";
          sha256 = "1f5179b4eb030174c4d902867e4ddc89e3b8a4ec007ec366e704031f79ffa5e3";
        };
      };
    };
  };

  perSystem =
    { system, ... }:
    lib.optionalAttrs (system == hostSystem) {
      # The boot chain of asama's system, under the names they had here.
      packages = {
        nx809j-kernel = config.flake.nixosConfigurations.asama.config.hardware.nx809j.kernel.package;
        nx809j-firmware = config.flake.nixosConfigurations.asama.config.hardware.nx809j.firmware.package;
        nx809j-canoe-bds = chain.canoeBds;
        nx809j-efisp = chain.efisp;
        nx809j-canoe-abl = chain.canoeAbl;
        nx809j-mu-silicium = chain.muSilicium;
        nx809j-esp-dispatch = chain.espDispatch;
        nx809j-esp-image = chain.espImage;
        nx809j-rootfs-image = chain.rootfsImage;
        nx809j-gpt = chain.gptTool;
        nx809j-firmware-tarball = inputs.nixos-nx809j.packages.${system}.firmware-tarball;
        nx809j-stage-phone-files = inputs.nixos-nx809j.packages.${system}.stage-phone-files;
      };
      checks.nx809j-gpt = chain.gptCheck;
    };
}

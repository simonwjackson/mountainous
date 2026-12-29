# The Nubia RedMagic 11 Pro (NX809J, SM8850): the `nx809j` layer. Host
# asama (modules/hosts/asama.nix).
#
# The hardware support is the public flake nixos-nx809j
# (github:simonwjackson/nixos-nx809j): kernel, firmware import, the Canoe and
# Mu-Silicium boot chain, audio, modem, sensors, sleep. This layer enables it
# with this phone's own files and adds Simon's system (modules/devices/asama/_system).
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
      ./_system/configuration.nix
    ];

    environment.pathsToLink = [ "/share/npud/models" ];

    hardware.nx809j = {
      enable = true;
      # linux-perpetua 7.4 (the flake input nx809j-perpetua).
      kernel = {
        # The CPU and GPU caps by case temperature, which 7.4 left out.
        patches = [ ./_kernel/0001-nx809j-case-temperature-caps.patch ];
        configFragments = [
          # devices/nx809j/device says hardening=yes; nixos-nx809j's list of
          # fragments is from before that.
          "${inputs.nx809j-perpetua}/arch/arm64/configs/mobile-hardening.config"
          ./_kernel/console.config
        ];
      };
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
        # PP-OCRv6 small OCR models for npud: context binaries on the NPU,
        # ONNX Runtime on the CPU as fallback (cpuFallback is on by
        # default). Markup's auto-redact reads screenshots through them.
        npud.ocrModels.enable = true;
        # Private CLIP contexts. Link the npud data as well as the tokenizer.
        npud.photoModels.enable = true;
        users = [
          "simon"
          "korri"
        ];
      };
      # nx809j-firmware.tar.gz with the sensors registry, the CDSP shells and
      # the WCN7860 (gng) Bluetooth files Perpetua asks for (its
      # docs/firmware.md); made again 2026-12-17.
      firmware.tarballHash = "59ac0538e097900c781bc4db540f746afaad7afcab4b802dd7ac4f2c4a9b47c9";
      # linux-perpetua, Denial's phone kernel, through Canoe's linux-abl
      # entry: the flake's defaults (kernel.source = "perpetua",
      # bootChain.via = "perpetua-abl", bootChain.defaultEntry =
      # "linux-abl"), asama's since 2026-12-17. The phone's ABL boots
      # Perpetua from recovery_a (nixos-nx809j docs/perpetua.md). Canoe's
      # `linux` entry (Mu-Silicium, systemd-boot, the last system of the
      # mainline port on the ESP) stays in its menu as the manual fallback:
      # Volume Up at power-on, then "Linux (Mu)" (docs/asama.md, "Boot").
      # The stock ACDB (vendor_a, etc/acdbdata/canoe_mtp_wsa884x, build
      # BQ2A.250705.001-BP2A.250605.031.A3), for the voice call profile;
      # zao ~/nx809j-edl/firmware/acdb, recorded 2026-12-17.
      audio.acdbHash = "4aa12a6212a8c313c02f629d74355f52558d8acad8c963a58ace5ca960378ce6";
      # The under-display fingerprint: Phonewave's Goodix stack, enrolled
      # and checked by Denial. The trusted app comes from the phone's modem
      # partition (nixos-nx809j docs/fingerprint.md), recorded 2026-12-17.
      # On Perpetua through Canoe's linux-abl entry (mode 2), as Phonewave
      # runs it on this phone; on since 2026-12-17.
      fingerprint = {
        enable = true;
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

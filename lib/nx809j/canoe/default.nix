# The Canoe boot manager for the NX809J, with its boot root on the `esp`
# partition (README.md, "Boot chain").
#
#   bds          BDS-esp.efi (./bds.nix)
#   efisp        efisp.img: BDS-esp.efi zero-padded to the efisp partition
#                (3 MiB, gpt.txt LUN 4), with its sha256, for the install
#                stage (the parent's edl-write-guarded.sh allowlist)
#   canoeImage   Canoe's canoe-image tool (tools/canoe-image)
#   abl          boot_a.efi (+ .gm2p, .tzmap): the phone's own official
#                11.0.18MR1_GB ABL, prepared by Canoe's patcher, with the
#                port's orange-screen skip
#   bootRoot     the Canoe files for the root of esp: canoe.cfg, boot_a.efi
#                and sidecars. The dispatcher (EFI/BOOT/BOOTAA64.EFI) and
#                nx809j/mu/MU.fd come from ../esp.
{
  pkgs,
  sources,
  inputs,
}:
let
  bds = pkgs.callPackage ./bds.nix { inherit sources; };

  # efisp is 3.00 MiB (gpt.txt LUN 4: 768 sectors of 4096 bytes); the
  # parent's edl-write-guarded.sh pads to the same 3145728 bytes.
  efispBytes = 3145728;
  efisp = pkgs.runCommand "nx809j-efisp" { } ''
    mkdir -p $out
    size=$(stat -c %s ${bds}/BDS-esp.efi)
    [ "$size" -le ${toString efispBytes} ] || { echo "BDS-esp.efi ($size bytes) does not fit efisp"; exit 1; }
    cp ${bds}/BDS-esp.efi $out/BDS-esp.efi
    cp ${bds}/BDS-esp.efi $out/efisp.img
    chmod u+w $out/efisp.img
    truncate -s ${toString efispBytes} $out/efisp.img
    cmp -n "$size" $out/efisp.img $out/BDS-esp.efi
    (cd $out && sha256sum BDS-esp.efi efisp.img > SHA256SUMS)
    cat $out/SHA256SUMS
  '';

  canoeImage = pkgs.rustPlatform.buildRustPackage {
    pname = "canoe-image";
    version = "7.0.11";
    src = sources.canoe;
    sourceRoot = "source/tools/canoe-image";
    cargoLock.lockFile = "${sources.canoe}/tools/canoe-image/Cargo.lock";
    # Its tests read ablrepo fixtures outside sourceRoot; the BDS build runs
    # Canoe's own harness.
    doCheck = false;
  };

  # uefi/README.md "Dual boot with Canoe", steps 2-3, without step 1's
  # gbl-chainload profile (this phone never had one): `canoe-image build`
  # with the phone's vbmeta_a, then skip-orange.py.
  abl =
    pkgs.runCommand "nx809j-canoe-abl"
      {
        nativeBuildInputs = [
          canoeImage
          pkgs.python3
        ];
        # Built from the phone's proprietary ABL: never substituted or cached.
        preferLocalBuild = true;
        allowSubstitutes = false;
      }
      ''
        mkdir -p $out
        canoe-image build --abl ${inputs.abl} --vbmeta ${inputs.vbmeta_a} \
          --staged staged --patch-log patch.json > receipt.txt
        cat receipt.txt patch.json
        # skip-orange.py checks the bytes it replaces and refuses an ABL it
        # was not made for (the NX809J ABL built 2026-03-20).
        if python3 ${sources.port}/uefi/canoe/skip-orange.py staged/boot.efi boot_a.efi > orange.txt 2>&1; then
          echo applied > $out/orange-screen-skip
        else
          cp staged/boot.efi boot_a.efi
          echo "not applied: $(cat orange.txt)" > $out/orange-screen-skip
        fi
        cat orange.txt $out/orange-screen-skip
        cp boot_a.efi $out/boot_a.efi
        cp staged/boot.efi.gm2p $out/boot_a.efi.gm2p
        cp staged/boot.efi.tzmap $out/boot_a.efi.tzmap
        cp patch.json $out/patch-report.json
        (cd $out && sha256sum boot_a.efi boot_a.efi.gm2p boot_a.efi.tzmap > SHA256SUMS)
      '';

  # canoe.cfg, format of Canoe 7.0.11 (wiki/docs/canoe-cfg.md). Linux is the
  # default; Android (the managed ABL on boot_a) is the second entry, plain
  # Mode 0: honest unlocked, no DeviceInfo or KeyMint projection.
  # Silent start: Volume Up within 1.2 s opens the menu (the port's policy,
  # uefi/canoe/install-boot-root.sh `--menu-mode silent --key-window-ms 1200`).
  canoeCfg = pkgs.writeText "canoe.cfg" ''
    version 1
    generation 1
    menu-mode silent
    key-window 1200
    menu-timeout 3
    show-booting yes
    fastbootd-mode2 no
    default linux
    mode 0
    devinfo-repair never

    entry linux
      title Linux
      image EFI/BOOT/BOOTAA64.EFI

    entry android-a
      title Android
      image boot_a.efi
      mode 0
  '';

  bootRoot = pkgs.runCommand "nx809j-canoe-boot-root" { } ''
    mkdir -p $out
    cp ${canoeCfg} $out/canoe.cfg
    cp ${abl}/boot_a.efi ${abl}/boot_a.efi.gm2p ${abl}/boot_a.efi.tzmap $out/
  '';
in
{
  inherit
    bds
    efisp
    canoeImage
    abl
    canoeCfg
    bootRoot
    efispBytes
    ;
}

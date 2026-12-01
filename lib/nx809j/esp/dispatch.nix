# The ESP dispatcher (mu-silicium-nx809j esp-dispatch/): BOOTAA64.EFI that,
# started by the Qualcomm UEFI (Canoe's "Linux" entry), loads
# \nx809j\mu\MU.fd from its own volume and starts Mu-Silicium; started again
# by Mu-Silicium, it hands over to \EFI\systemd\systemd-bootaa64.efi. It also
# keeps the panel powered across ExitBootServices (dispatch.c, the port's
# display-power fix).
#
# esp-dispatch/build.sh: clang for aarch64-unknown-windows plus lld-link, no
# EFI SDK.
{
  stdenvNoCC,
  llvmPackages,
  sources,
}:
stdenvNoCC.mkDerivation {
  pname = "nx809j-esp-dispatch";
  version = "0-unstable-2026-10-27";
  src = sources.muNx809j;
  nativeBuildInputs = [
    llvmPackages.clang-unwrapped
    llvmPackages.lld
  ];
  dontConfigure = true;
  buildPhase = ''
    runHook preBuild
    clang -target aarch64-unknown-windows -ffreestanding -fno-stack-protector \
      -fshort-wchar -mgeneral-regs-only -fno-builtin -O2 -Wall -Werror \
      -c esp-dispatch/dispatch.c -o dispatch.o
    lld-link /subsystem:efi_application /entry:efi_main /nodefaultlib \
      /out:BOOTAA64.EFI dispatch.o
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    mkdir -p $out
    cp BOOTAA64.EFI $out/
    [ "$(head -c 2 $out/BOOTAA64.EFI)" = MZ ]
    pe=$(od -An -tu4 -j60 -N4 $out/BOOTAA64.EFI | tr -d ' ')
    [ "$(od -An -tx2 -j$((pe + 4)) -N2 $out/BOOTAA64.EFI | tr -d ' ')" = aa64 ]
    (cd $out && sha256sum BOOTAA64.EFI > SHA256SUMS)
    runHook postInstall
  '';
}

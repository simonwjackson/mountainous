# Project-Silicium/Mu-Silicium with the submodules the NX809J port builds
# with (uefi/README.md of nx809j-mainline: Common, Mu_Basecore,
# Silicium-ACPI, Silicon, recursively), without Binaries (every device's
# blobs; the NX809J's come from the phone).
#
# Pin: the upstream commit the port was built against is not recorded. This
# is the last Mu-Silicium commit before the port's last change
# (mu-silicium-nx809j 1379a96, 2026-10-27 02:41 +0100):
# 4cba43c9 "lime: reserve QSEE memory region", 2026-10-24.
{
  stdenvNoCC,
  git,
  cacert,
}:
stdenvNoCC.mkDerivation {
  name = "mu-silicium-4cba43c9-source";
  nativeBuildInputs = [
    git
    cacert
  ];
  rev = "4cba43c90e02cdbefbcd9fcdbda33d2328deaec0";
  url = "https://github.com/Project-Silicium/Mu-Silicium";
  builder = builtins.toFile "builder.sh" ''
    source $stdenv/setup
    git init -q src
    cd src
    git remote add origin "$url"
    git fetch -q origin
    git checkout -q "$rev"
    git submodule update -q --init --recursive Common Mu_Basecore Silicium-ACPI Silicon
    find . -name .git -prune -exec rm -rf {} +
    cp -a . $out
  '';
  outputHashMode = "recursive";
  outputHashAlgo = "sha256";
  outputHash = "sha256-TBoGRVOS1w8cTOBfpyJcZc29IRZ+BkYWJ3GxZ6XJKu0=";
}

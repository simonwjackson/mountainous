# Pinned public sources for the Nubia RedMagic 11 Pro (NX809J, host asama)
# boot chain, all flake inputs (flake.nix). The pins come from the bring-up
# brief (2026-11-30). Phone-specific inputs (uefi_a, abl, vbmeta, gpt.txt)
# are not here: they enter through requireFile (./inputs.nix).
#
# Exceptions to "sources are flake inputs" (AGENTS.md):
#   - port and linux stay fetchFromGitHub. The kernel's derivation, and so
#     its store path, depends on how its source arrives: a flake input is an
#     input *source*, fetchFromGitHub an input *derivation*, with the same
#     bytes. These are the exact fetchers the running kernel was built with
#     in korri (2026-11-30); keeping them keeps the kernel byte-identical
#     across the move. Move them to inputs with the next kernel change.
#   - Mu-Silicium itself (./esp/mu-silicium-source.nix) needs four of its
#     submodules, recursively, and not the rest (Binaries carries every
#     device's blobs), which a flake input cannot select.
{ flakeInputs, fetchFromGitHub }:
let
  # A flake file input is stored as `source`; tools that read a file's name
  # (pip wheels) get it back under its real name.
  named = name: input: builtins.path { path = input; inherit name; };
in
{
  # Device files, kernel config fragment, uefi/ and uefi/canoe/ scripts and
  # patches. Reixo0/nx809j-mainline at 2026-11-30.
  port = fetchFromGitHub {
    owner = "Reixo0";
    repo = "nx809j-mainline";
    rev = "6a674f02bc544e5d988c70c6d348151899d85f1b";
    hash = "sha256-4HYZXKhcHn4K6lrb9HqVMqdGicwS3vinngcHsWHRFPY=";
  };
  # The kernel: branch nx809j (linux-next 20261022 + the port's patches/).
  linux = fetchFromGitHub {
    owner = "Reixo0";
    repo = "linux";
    rev = "8ad4fba4d52e822e997eee1aad66dc51bd5ac7fe";
    hash = "sha256-I8uHcvfmaXUPHMMXg4bCc3UNkS23DZSS9xQ4ilmMuBQ=";
  };
  # Canoe boot manager (CANOE-BDS 7.0.11), its ABL patcher and canoe-image.
  canoe = flakeInputs.nx809j-canoe;
  # The Mu-Silicium device port: nx809jPkg, driver extraction and patches,
  # esp-dispatch.
  muNx809j = flakeInputs.nx809j-mu-silicium;
  # Mu's Python tooling and its OneCrypto dependency (./esp/mu-silicium.nix).
  edk2PytoolLibrary = named "edk2_pytool_library-0.23.18-py3-none-any.whl" flakeInputs.edk2-pytool-library;
  edk2PytoolExtensions = named "edk2_pytool_extensions-0.31.4-py3-none-any.whl" flakeInputs.edk2-pytool-extensions;
  oneCrypto = named "OneCrypto-Accelerated.zip" flakeInputs.mu-onecrypto;
}

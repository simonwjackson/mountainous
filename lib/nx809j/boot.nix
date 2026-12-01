# The NX809J (host asama) boot chain: kernel, Mu-Silicium, the Canoe boot
# manager, the LUN 0 partition table and the flashable images. Everything
# builds on the x86_64 build host. Nothing here writes to a phone.
#
# `consoleConfiguration` is the console system (system/, the `userland`
# worker's console, `nx809j.consoleConfiguration`). It may be null while that
# system does not exist on a branch: the images then evaluate to a derivation
# that fails with that message (the seam), and everything else still builds.
{
  nixpkgs,
  # The mountainous flake's inputs: the pinned public sources (./sources.nix).
  flakeInputs,
  consoleConfiguration ? null,
}:
let
  hostSystem = "x86_64-linux";
  hostPkgs = nixpkgs.legacyPackages.${hostSystem};
  cross = import nixpkgs {
    localSystem = hostSystem;
    crossSystem = "aarch64-linux";
  };
  sources = import ./sources.nix {
    inherit flakeInputs;
    inherit (hostPkgs) fetchFromGitHub;
  };
  # requireFile marks its result unfree; allow exactly the phone's files.
  inputNames = map (s: s.name) (
    builtins.attrValues (import ./inputs.nix { requireFile = _: null; }).spec
  );
  inputPkgs = import nixpkgs {
    system = hostSystem;
    config.allowUnfreePredicate = pkg: builtins.elem (pkg.name or "") inputNames;
  };
  inputs = import ./inputs.nix { inherit (inputPkgs) requireFile; };

  kernelParts = import ./kernel {
    inherit cross sources;
  };
  inherit (kernelParts) kernel;

  canoe = import ./canoe {
    pkgs = hostPkgs;
    inherit sources inputs;
  };

  # The DTB Mu-Silicium hands to Linux, and the ESP carries: our kernel's.
  dtb = "${kernel}/dtbs/${kernelParts.dtbName}.dtb";

  esp = import ./esp {
    pkgs = hostPkgs;
    inherit sources inputs dtb;
    canoeRoot = canoe.bootRoot;
  };

  images = import ./images {
    inherit nixpkgs consoleConfiguration kernel;
    inherit (kernelParts) dtbName;
    pkgs = hostPkgs;
    inherit esp canoe;
  };

  gpt = import ./gpt {
    pkgs = hostPkgs;
    gptTxt = inputs.gpt_txt;
  };

  stageInputs = hostPkgs.writeShellApplication {
    name = "nx809j-stage-inputs";
    runtimeInputs = [ hostPkgs.coreutils ];
    text = ''
      export NX809J_INPUTS=${
        hostPkgs.writeText "nx809j-inputs" (
          hostPkgs.lib.concatMapStrings (s: "${s.name} ${s.sha256} ${s.path}\n") (
            builtins.attrValues inputs.spec
          )
        )
      }
      ${builtins.readFile ./stage-inputs.sh}
    '';
  };
in
{
  inherit
    kernel
    sources
    inputs
    canoe
    esp
    images
    gpt
    ;
  inherit (kernelParts) kernelConfig dtbName;

  packages = {
    nx809j-kernel = kernel;
    nx809j-kernel-config = kernelParts.kernelConfig;
    nx809j-canoe-bds = canoe.bds;
    nx809j-efisp = canoe.efisp;
    nx809j-canoe-abl = canoe.abl;
    nx809j-mu-silicium = esp.mu;
    nx809j-esp-dispatch = esp.dispatch;
    nx809j-esp-image = images.esp;
    nx809j-rootfs-image = images.rootfs;
    nx809j-gpt = gpt.tool;
    nx809j-stage-inputs = stageInputs;
  };

  checks = {
    nx809j-gpt = gpt.check;
  };
}

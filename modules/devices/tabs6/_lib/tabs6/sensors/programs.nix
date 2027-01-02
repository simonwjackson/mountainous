# The programs for the sensors, built on x86_64 (../../../../_dsp-sensors).
# packages: others for the test (./test.nix).
# lightBoard: the Tab S9 Ultra only. This DSP's program has Qualcomm's ambient_light and
# not Samsung's auto_brightness.
{ pkgs, inputs, packages ? null }@args:
let
  port = "${inputs.gts9u}/packaging";
  shared = ../../../../_dsp-sensors;
  packages = if args.packages or null != null then args.packages else import (shared + "/packages.nix") { inherit pkgs port; lightBoard = "samsung,gts9uwifi"; hexagonrpcPatches = [ ./serve-ssc-core.patch ]; };
  inherit (import (shared + "/cross.nix") { inherit pkgs; }) buildPkgs;
  # A script for the tablet that needs no aarch64 builder.
  script = name: path: text: buildPkgs.writeTextFile {
    inherit name;
    executable = true;
    text = ''
      #!${pkgs.runtimeShell}
      export PATH=${pkgs.lib.makeBinPath path}
      ${text}
    '';
    checkPhase = "${buildPkgs.runtimeShell} -n $target";
  };
  registryTool = "${pkgs.python3}/bin/python3 -B ${./registry.py}";
  copyFiles = "env TABS6_REGISTRY_TOOL=${./registry.py} unshare --mount --propagation private ${pkgs.python3}/bin/python3 -B ${./files.py} ${shared + "/sensor-files.py"}";
  tools = with pkgs; [ coreutils gnugrep gnused diffutils kmod util-linux systemd packages.libssc ];
in
packages // {
  inherit script copyFiles registryTool tools;
  sscTypes = "${pkgs.python3}/bin/python3 -B ${./ssc-types.py}";
}

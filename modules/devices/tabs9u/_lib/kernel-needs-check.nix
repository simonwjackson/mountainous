# What a system asks of its kernel at start: the modules in modules-load.d and
# the iptables matches and targets of the firewall. Without one match NixOS's
# firewall script stops, and the host runs with no firewall at all.
{ pkgs, name, system }:
let
  inherit (pkgs) lib;
  firewall = lib.optional system.networking.firewall.enable
    (lib.removePrefix "@" (lib.head (lib.splitString " " system.systemd.services.firewall.serviceConfig.ExecStart)));
  release = system.boot.kernelPackages.kernel.modDirVersion;
  directories = map (package: "${package}/lib/modules/${release}")
    ([ system.boot.kernelPackages.kernel ] ++ system.boot.extraModulePackages);
in
pkgs.runCommand "${name}-kernel-needs" { nativeBuildInputs = [ pkgs.python3 ]; } ''
  python3 ${./kernel-needs-check.py} ${lib.concatStringsSep ":" directories} \
    ${lib.escapeShellArg (lib.concatStringsSep " " system.boot.kernelModules)} ${toString firewall}
  touch $out
''

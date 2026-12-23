# What a system asks of its kernel at start: the modules in modules-load.d and
# the iptables matches and targets of the firewall. Without one match NixOS's
# firewall script stops, and the host runs with no firewall at all.
{ pkgs, name, system }:
let
  inherit (pkgs) lib;
  firewall = lib.optional system.networking.firewall.enable
    (lib.removePrefix "@" (lib.head (lib.splitString " " system.systemd.services.firewall.serviceConfig.ExecStart)));
in
pkgs.runCommand "${name}-kernel-needs" { nativeBuildInputs = [ pkgs.python3 ]; } ''
  python3 ${./kernel-needs-check.py} ${system.boot.kernelPackages.kernel}/lib/modules/${system.boot.kernelPackages.kernel.modDirVersion} \
    ${lib.escapeShellArg (lib.concatStringsSep " " system.boot.kernelModules)} ${toString firewall}
  touch $out
''

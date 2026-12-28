# `fleet switch MACHINE COMMIT`: a change of a machine that undoes itself when the machine is not well afterwards.
# docs/operations/fleet-switch.md. The two halves are fleet.py (the caller) and machine.sh (sent to the machine).
#
# A machine needs nothing of this to be switched. What it is there for stands here, so that the caller can ask for it.
{ self, ... }:
let
  module =
    { config, lib, ... }:
    let
      inherit (lib) mkOption types;
    in
    {
      options.mountainous.switch = {
        answers = mkOption {
          type = types.listOf (types.strMatching "tcp:[0-9]+|http:[0-9]+/.*");
          default = [ ];
          example = [
            "tcp:631"
            "http:8080/health"
          ];
          description = "What has to answer over the tailnet after a switch. The module of a service adds its own.";
        };
        units = mkOption {
          type = types.listOf types.str;
          default = [ ];
          example = [
            "cups.service"
            "simon:forgerie-launch.service"
          ];
          description = "Units that have to run after a switch, beside sshd and tailscaled. ACCOUNT:UNIT is one of an account's own.";
        };
        mayRestart = mkOption {
          type = types.bool;
          default = true;
          description = "Whether the way back may restart the machine when nothing else brings it back.";
        };
      };
      config.environment.etc."fleet-switch.json".text = builtins.toJSON {
        inherit (config.mountainous.switch) answers units mayRestart;
      };
    };
in
{
  nixos.modules.base = module;

  perSystem =
    { pkgs, lib, ... }:
    {
      # From a checkout: --repo, or MOUNTAINOUS, names it.
      packages.fleet = pkgs.writeShellApplication {
        name = "fleet";
        runtimeInputs = [
          pkgs.git
          pkgs.openssh
          pkgs.python3
        ];
        text = ''exec python3 ${
          lib.fileset.toSource {
            root = ./.;
            fileset = lib.fileset.unions [
              ./fleet.py
              ./machine.sh
            ];
          }
        }/fleet.py "$@"'';
      };
      checks = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 {
        fleet-switch-vm = import ./_tests/switch-vm.nix {
          inherit pkgs module;
          inherit (self.packages.${pkgs.stdenv.hostPlatform.system}) fleet;
        };
      };
    };
}

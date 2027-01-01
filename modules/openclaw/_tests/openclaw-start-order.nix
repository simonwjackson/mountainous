# Whatever runs OpenClaw beside a gateway opens the gateway's database by itself. Before the gateway is healthy it can take the
# database from it (2027-01-01: both gateways of Yari failed their first start that way). So each such unit waits, and its wait
# is part of the running unit: a switch or a boot does not wait with it.
{
  pkgs,
  lib,
  inputs,
}:
let
  profile = pkgs.writeShellScriptBin "openclaw" ''echo "$1" >> "$CALLS"'';
  people = import ../_lib/openclaw-instances.nix { legacyEnabled = false; };
  services =
    person:
    (inputs.nixpkgs.lib.nixosSystem {
      inherit (pkgs.stdenv.hostPlatform) system;
      modules = [
        (import ../_lib/openclaw-container.nix {
          inherit inputs person;
          profilePath = "${profile}";
        })
        { boot.isContainer = true; }
      ];
    }).config.systemd.services;
  units = lib.concatMap (
    person:
    lib.mapAttrsToList
      (name: unit: {
        inherit name;
        person = person.name;
        type = unit.serviceConfig.Type or "simple";
        restart = unit.serviceConfig.Restart or "no";
        limit = unit.unitConfig.StartLimitIntervalSec or null;
        start = toString unit.serviceConfig.ExecStart;
      })
      (
        lib.filterAttrs (name: _: lib.hasPrefix "openclaw-" name && name != "openclaw-gateway") (
          services person
        )
      )
  ) (lib.attrValues people);
in
pkgs.runCommand "openclaw-start-order" {
  nativeBuildInputs = [ pkgs.python3 ];
  units = builtins.toJSON units;
  passAsFile = [ "units" ];
} "python3 ${./openclaw-start-order.py} $unitsPath && touch $out"

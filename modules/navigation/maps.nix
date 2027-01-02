# Maps and turn-by-turn driving directions on a Linux device: the `maps` layer.
# Asama and daisen take it (modules/hosts/).
#
# Wayfare has maps, search and turn-by-turn guidance on the device alone. It
# starts its own Valhalla with the roads of its Colorado pack, so it needs no
# network and no fleet server.
{
  config,
  inputs,
  self,
  ...
}:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      problems = lib.concatMap (
        host:
        let
          system = self.nixosConfigurations.${host};
          want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
          app = inputs.wayfare.packages.${system.pkgs.stdenv.hostPlatform.system}.default;
        in
        want (lib.any (p: p.outPath == app.outPath) system.config.environment.systemPackages) "Wayfare is missing from the system profile"
        ++ want (!(system.config.environment.sessionVariables ? MAPS_VALHALLA_URL)) "Wayfare must not depend on a server: it brings its own router"
      ) (lib.attrNames (lib.filterAttrs (_: host: lib.elem "maps" host.layers) config.nixos.enrolledHosts));
    in
    {
      checks.maps =
        if problems == [ ] then
          pkgs.runCommand "maps" { } "touch $out"
        else
          throw "maps:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.maps =
    { pkgs, ... }:
    {
      environment.systemPackages = [
        inputs.wayfare.packages.${pkgs.stdenv.hostPlatform.system}.default
      ];
    };
}

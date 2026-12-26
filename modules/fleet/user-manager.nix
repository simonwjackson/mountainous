# The user-manager layer: a host on which work runs as units of the user's own
# systemd (`user@1000.service`), such as Forgerie with its agents. When that
# manager fails, all of them end with it, and by default nothing starts it
# again until root does. With this layer systemd starts it again.
#
# It saves no work: what ran under the manager is lost. A stop by root or at
# shutdown is no failure and stays a stop.
#
# Fuji, the chat server, names it. Zao, which still runs `unified`, has its own.
{ inputs, ... }:
let
  layer = {
    # On the template and not on `user@1000`: NixOS keeps a switch from
    # restarting `user@`, and a unit of another name would lack that.
    systemd.services."user@" = {
      # No limit on the tries: the one that would give up is the one that
      # nobody is there to notice.
      startLimitIntervalSec = 0;
      serviceConfig = {
        Restart = "on-failure";
        RestartSec = 2;
      };
    };
  };
in
{
  nixos.modules.user-manager = layer;

  perSystem =
    { pkgs, lib, ... }:
    let
      host = inputs.nixpkgs.lib.nixosSystem {
        modules = [
          layer
          { nixpkgs.hostPlatform = pkgs.stdenv.hostPlatform.system; }
        ];
      };
      unit = host.config.systemd.units."user@.service".text;
      missing = lib.filter (line: !lib.elem line (lib.splitString "\n" unit)) [
        "Restart=on-failure"
        "RestartSec=2"
        "StartLimitIntervalSec=0"
        # A switch that restarts it ends everything that runs under it.
        "X-RestartIfChanged=false"
      ];
    in
    {
      checks.user-manager =
        if missing == [ ] && !(host.config.systemd.services ? "user@1000") then
          pkgs.runCommand "user-manager-check" { } "touch $out"
        else
          throw "user-manager: the unit lacks ${lib.concatStringsSep ", " missing}";
    };
}

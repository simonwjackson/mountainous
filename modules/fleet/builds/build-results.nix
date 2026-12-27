# A builder offers what it built, signed, on the tailnet.
#
# A builder with a `resultsKey` in its fleet.builders entry serves its Nix store, signed with a key of its own. The other
# machines take a path from it only when a command asks that store for it (`--extra-substituters`), as
# modules/fleet/builds-there does after a build. It is no substituter of every command: a builder that sleeps or is
# away would then cost each of them a wait.
#
#   fleet.builders.aka.resultsKey = "aka-results-1:...";    # the public half
#   secrets/hosts/aka.yaml: nix-results-key                 # the secret half
#
# scripts/nix-results-key <host> makes both.
#
# A builder that roams serves no store: that would sign whatever is in it, also what a full memory has spoilt. There the
# agents' own daemon signs each result that it has judged (_roaming/judge.sh), and who sent the build fetches it over ssh.
#
# Trust: who has root or is in `trusted-users` on a builder can put any path into its store, and a machine that takes it
# runs it. That was so before: a build that a builder returns is not checked either.
{ config, lib, ... }:
let
  serving = lib.filterAttrs (_: b: b.resultsKey != null) config.fleet.builders;
  port = 5097;
in
{
  options.fleet.builders = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, ... }:
        {
          options.resultsKey = lib.mkOption {
            type = lib.types.nullOr (lib.types.strMatching "[A-Za-z0-9._-]+:[A-Za-z0-9+/]{43}=");
            default = null;
            description = "Public key of the results this builder offers the others; null: it offers none.";
          };
          options.resultsUrl = lib.mkOption {
            type = lib.types.str;
            readOnly = true;
            default = "http://${name}:${toString port}";
            description = "Where it offers them.";
          };
        }
      )
    );
  };

  config.nixos.modules.base =
    { config, lib, ... }:
    let
      name = config.networking.hostName;
      others = lib.filterAttrs (n: _: n != name) serving;
      stores = lib.filterAttrs (_: b: !b.roams) others;
      me = serving.${name} or null;
    in
    lib.mkMerge [
      (lib.mkIf (config.mountainous.federation.client && others != { }) {
        nix.settings = {
          trusted-substituters = lib.mapAttrsToList (_: b: b.resultsUrl) stores;
          extra-trusted-public-keys = lib.mapAttrsToList (_: b: b.resultsKey) others;
        };
      })
      (lib.mkIf (me != null) {
        sops.secrets.nix-results-key.sopsFile = ../../../secrets/hosts/${name}.yaml;
      })
      (lib.mkIf (me != null && me.roams) {
        mountainous.federation.resultsKeyFile = config.sops.secrets.nix-results-key.path;
      })
      (lib.mkIf (me != null && !me.roams) {
        services.harmonia.cache = {
          enable = true;
          signKeyPaths = [ config.sops.secrets.nix-results-key.path ];
          settings = {
            bind = "[::]:${toString port}";
            priority = 60;
            workers = 2;
          };
        };
        # Closed everywhere but on the tailnet.
        networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ port ];
      })
    ];
}

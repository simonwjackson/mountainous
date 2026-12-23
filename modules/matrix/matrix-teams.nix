# Microsoft Teams in Matrix: mautrix-teams as an appservice of the host's
# Synapse, built by the shared bridge helper (modules/matrix/_lib/matrix-bridge.nix: config,
# registration, secrets, database, router entry, unit). The bridge bot is
# @teamsbot:<server>; each Teams user is a ghost, @teams_<id>:<server>.
# The router lists it in the client well-known as `teams`. Sennit has no
# Teams network yet (its ChatNetwork enum, 2026-12-18), so it shows the
# bridge's chats under an unknown network; the bot's chat works regardless.
#
# The bridge is a community one (modules/matrix/_packages/mautrix-teams). It uses the Teams
# web client's own APIs with Microsoft's Teams client id, so it needs no
# Azure app and no tenant admin consent. Sign-in (`login` to the bot) is a
# Microsoft device code: open microsoft.com/devicelogin on any browser and
# type the code. Where the tenant blocks device codes, `login auth_code`
# gives a sign-in link instead; paste back the address of the blank page the
# browser lands on. The tokens then refresh from Yari's address.
#
# Calls stay off: no Element Call (Synapse here has no LiveKit focus), and
# no STUN server, so the bridge asks nobody but Microsoft for anything.
{ inputs, self, ... }:
let
  bridge = import ./_lib/matrix-bridge.nix { inherit self; } {
    name = "teams";
    title = "Microsoft Teams";
    port = 29337;
    commandPrefix = "!teams";
    network = _: {
      # Upstream's default would ask stun.l.google.com for Yari's address.
      calls = {
        stun_server = "";
        element_call = false;
        video = false;
      };
    };
    # ffmpeg converts videos and voice messages.
    path = pkgs: [ pkgs.ffmpeg-headless ];
  };
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      # The helper's wiring, then what only Teams has.
      teams =
        host: system:
        let
          c = system.config;
          settings = builtins.fromJSON c.sops.templates."mautrix-teams-config.yaml".content;
          want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
        in
        lib.optionals (c.systemd.services ? mautrix-teams) (
          want (c.mountainous.features.matrix.bridges ? teams) "the bridge is not listed as `teams`"
          ++ want (settings.appservice.bot.username == "teamsbot") "the bot is not @teamsbot"
          ++ want (settings.network.calls.stun_server == "") "the bridge asks a third-party STUN server for its address"
          ++ want (!settings.network.calls.element_call) "Element Call is on, but Synapse has no LiveKit focus"
        );
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system: bridge.problems { inherit lib; } host system ++ teams host system
        ) self.nixosConfigurations
      );
    in
    {
      packages.mautrix-teams = pkgs.callPackage ./_packages/mautrix-teams {
        src = inputs.mautrix-teams-src;
      };
      checks.matrix-teams =
        if problems == [ ] then
          pkgs.runCommand "matrix-teams" { } "touch $out"
        else
          throw "matrix-teams:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.matrix-teams = bridge.module;
}

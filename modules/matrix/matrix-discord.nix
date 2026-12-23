# Discord in Matrix: mautrix-discord as an appservice of the host's Synapse,
# built by the shared bridge helper (modules/matrix/_lib/matrix-bridge.nix, layout "legacy":
# config, registration, secrets, database, unit). The bridge bot is
# @discordbot:<server>, the name Sennit probes for; each Discord user is a
# ghost, @discord_<id>:<server>.
#
# mautrix-discord is a legacy (pre-bridgev2) mautrix-go bridge. Its
# provisioning API is /v1 and takes only its shared secret, so the router
# does not publish it and the client well-known does not list `discord`.
# Sennit finds @discordbot by its profile and signs in through the bot's
# chat, typing `!discord login` (a QR code for the Discord mobile app) or
# `!discord login-token user <token>`. The prefix must stay `!discord`:
# Sennit types it, and the legacy bridge ignores bare commands outside the
# management room it has on record.
#
# Guild channels are not bridged until Simon asks (`!discord guilds bridge
# <id>`); direct messages are, with 50 messages of backfill.
{ inputs, self, ... }:
let
  bridge = import ./_lib/matrix-bridge.nix { inherit self; } {
    name = "discord";
    title = "Discord";
    port = 29334;
    commandPrefix = "!discord";
    layout = "legacy";
    # Keys of the config's bridge section.
    network = _: {
      backfill.forward_limits = {
        initial = {
          dm = 50;
          channel = 0;
          thread = 0;
        };
        missed = {
          dm = 500;
          channel = 100;
          thread = 100;
        };
      };
    };
    # ffmpeg converts media; lottieconverter converts animated stickers.
    path = pkgs: [
      pkgs.ffmpeg-headless
      pkgs.lottieconverter
    ];
  };
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      # The helper's wiring, then what only Discord has.
      discord =
        host: system:
        let
          c = system.config;
          settings = builtins.fromJSON c.sops.templates."mautrix-discord-config.yaml".content;
          want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
        in
        lib.optionals (c.systemd.services ? mautrix-discord) (
          want (
            settings.appservice.bot.username == "discordbot"
          ) "the bot is not @discordbot, the user Sennit probes"
          ++ want (
            settings.bridge.command_prefix == "!discord"
          ) "the command prefix is not !discord, the one Sennit types"
          ++ want (
            settings.appservice ? database && !(settings ? network) && !(settings ? database)
          ) "the config is not in the legacy layout mautrix-discord reads"
        );
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system: bridge.problems { inherit lib; } host system ++ discord host system
        ) self.nixosConfigurations
      );
    in
    {
      packages.mautrix-discord = pkgs.callPackage ./_packages/mautrix-discord {
        src = inputs.mautrix-discord-src;
      };
      checks.matrix-discord =
        if problems == [ ] then
          pkgs.runCommand "matrix-discord" { } "touch $out"
        else
          throw "matrix-discord:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.matrix-discord = bridge.module;
}

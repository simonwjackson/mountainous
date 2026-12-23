# LinkedIn in Matrix: mautrix-linkedin (bridgev2) as an appservice of the
# host's Synapse, built by the shared bridge helper (modules/matrix/_lib/matrix-bridge.nix:
# config, registration, secrets, database, router entry, unit). The bridge
# bot is @linkedinbot:<server>, the name Sennit probes for; each LinkedIn
# member is a ghost, @linkedin_<id>:<server>. Sennit finds it in the client
# well-known as `linkedin`.
#
# Sign-in (Sennit, or `login` to the bot) has two flows: "cookies" takes the
# Cookie header (with JSESSIONID and li_at), X-LI-Track and
# X-LI-Page-Instance of a signed-in www.linkedin.com request, or a whole
# "Copy as cURL" of one; "password" takes the email or phone and password
# (and a 2FA code when asked).
{ inputs, self, ... }:
let
  bridge = import ./_lib/matrix-bridge.nix { inherit self; } {
    name = "linkedin";
    title = "LinkedIn";
    port = 29341;
    commandPrefix = "!linkedin";
    # Upstream's defaults: names "<first> <last> (LinkedIn)", portals for
    # the 10 most recent chats.
    network = _: { };
    # ffmpeg converts voice messages.
    path = pkgs: [ pkgs.ffmpeg-headless ];
  };
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      # The helper's wiring, then what only LinkedIn has.
      linkedin =
        host: system:
        let
          c = system.config;
          settings = builtins.fromJSON c.sops.templates."mautrix-linkedin-config.yaml".content;
          want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
        in
        lib.optionals (c.systemd.services ? mautrix-linkedin) (
          want (
            c.mountainous.features.matrix.bridges ? linkedin
          ) "the bridge is not listed as `linkedin`, the id Sennit reads"
          ++ want (
            settings.appservice.bot.username == "linkedinbot"
          ) "the bot is not @linkedinbot, the user Sennit probes"
        );
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system: bridge.problems { inherit lib; } host system ++ linkedin host system
        ) self.nixosConfigurations
      );
    in
    {
      packages.mautrix-linkedin = pkgs.callPackage ./_packages/mautrix-linkedin {
        src = inputs.mautrix-linkedin-src;
      };
      checks.matrix-linkedin =
        if problems == [ ] then
          pkgs.runCommand "matrix-linkedin" { } "touch $out"
        else
          throw "matrix-linkedin:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.matrix-linkedin = bridge.module;
}

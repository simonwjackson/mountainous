# Instagram messages in Matrix: mautrix-instagram (mautrix-meta's Instagram
# program, bridgev2) as an appservice of the host's Synapse, built by the
# shared bridge helper (modules/matrix/_lib/matrix-bridge.nix: config, registration, secrets,
# database, router entry, unit). The bridge bot is @instagrambot:<server>;
# each Instagram user is a ghost, @instagram_<id>:<server>. A client finds it
# in the client well-known as `instagram`.
#
# Sign-in (the client, or `login` to the bot) has three flows: "android" takes
# the username and password, and a verification code when Instagram asks for
# one; "instagram-password" does the same with the web API and may need a web
# view; "instagram" takes the cookies of a signed-in www.instagram.com, as JSON
# or a "Copy as cURL". Instagram can ask the account owner to confirm a new
# sign-in in its own app.
{ inputs, self, ... }:
let
  bridge = import ./_lib/matrix-bridge.nix { inherit self; } {
    name = "instagram";
    title = "Instagram";
    port = 29330;
    commandPrefix = "!ig";
    # He can leave a group for real. The portal and its messages stay.
    leavesGroups = true;
    # Upstream's defaults: the display name, else the username.
    network = _: { };
    # ffmpeg converts voice messages and GIFs.
    path = pkgs: [ pkgs.ffmpeg-headless ];
  };
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      # The helper's wiring, then what only Instagram has.
      instagram =
        host: system:
        let
          c = system.config;
          settings = builtins.fromJSON c.sops.templates."mautrix-instagram-config.yaml".content;
          want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
        in
        lib.optionals (c.systemd.services ? mautrix-instagram) (
          want (
            c.mountainous.features.matrix.bridges ? instagram
          ) "the bridge is not listed as `instagram`, the id clients read"
          ++ want (
            settings.appservice.bot.username == "instagrambot"
          ) "the bot is not @instagrambot, the user clients probe"
        );
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system: bridge.problems { inherit lib; } host system ++ instagram host system
        ) self.nixosConfigurations
      );
    in
    {
      packages.mautrix-instagram = pkgs.callPackage ./_packages/mautrix-instagram {
        src = inputs.mautrix-meta-src;
      };
      checks.matrix-instagram =
        if problems == [ ] then
          pkgs.runCommand "matrix-instagram" { } "touch $out"
        else
          throw "matrix-instagram:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.matrix-instagram = bridge.module;
}

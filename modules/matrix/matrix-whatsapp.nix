# WhatsApp in Matrix: mautrix-whatsapp as an appservice of the host's
# Synapse, built by the shared bridge helper (modules/matrix/_lib/matrix-bridge.nix: config,
# registration, secrets, database, router entry, unit). The bridge bot is
# @whatsappbot:<server>, the name Sennit probes for; each WhatsApp user is a
# ghost, @whatsapp_<id>:<server>. Sennit finds it in the client well-known
# as `whatsapp`.
#
# The bridge is a linked device of Simon's WhatsApp account, like WhatsApp
# Web. Sign-in (Sennit, or `login qr` to the bot) shows a QR code: a 512 px
# image whose message body and code block are the code's text. The phone
# scans it in WhatsApp > Linked devices > Link a device. The bridge replaces
# the code after 60 seconds, then every 20 seconds (an edit of the same
# message), and gives up after six codes, about 160 seconds. `login phone`
# asks for the phone number instead and shows an 8-character code that the
# phone enters under "Link with phone number instead".
#
# WhatsApp unlinks a device whose phone stays offline for about two weeks.
# After 12 days without the phone, the bridge reports the state
# wa-phone-offline, and posts it to the bot chat (bridge_status_notices:
# errors, the default). Open WhatsApp on the phone to clear it.
#
# Old bridge versions are refused ("client outdated"): keep the package on
# upstream's monthly release.
{ inputs, self, ... }:
let
  bridge = import ./_lib/matrix-bridge.nix { inherit self; } {
    name = "whatsapp";
    title = "WhatsApp";
    port = 29318;
    commandPrefix = "!wa";
    # He can leave a group for real. The portal and its messages stay.
    leavesGroups = true;
    network =
      { config, ... }:
      {
        # Its name in WhatsApp's list of linked devices.
        os_name = "Matrix (${config.networking.hostName})";
        browser_name = "unknown";
        # One user: names from Simon's own contact list are safe.
        displayname_template = ''{{or .FullName .BusinessName .PushName .Phone "Unknown user"}}'';
        # Status updates are noise in a chat client; leave them out.
        enable_status_broadcast = false;
        # Animated stickers as WebP, which ffmpeg makes.
        animated_sticker.target = "webp";
      };
    # ffmpeg converts voice messages, GIFs and animated stickers.
    path = pkgs: [ pkgs.ffmpeg-headless ];
  };
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      # The helper's wiring, then what only WhatsApp has.
      whatsapp =
        host: system:
        let
          c = system.config;
          settings = builtins.fromJSON c.sops.templates."mautrix-whatsapp-config.yaml".content;
          want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
        in
        lib.optionals (c.systemd.services ? mautrix-whatsapp) (
          want (
            c.mountainous.features.matrix.bridges ? whatsapp
          ) "the bridge is not listed as `whatsapp`, the id Sennit reads"
          ++ want (
            settings.appservice.bot.username == "whatsappbot"
          ) "the bot is not @whatsappbot, the user Sennit probes"
          ++ want (lib.hasPrefix "Matrix (" settings.network.os_name) "the linked device has no name of its own"
          ++ want (
            settings.bridge.bridge_status_notices or "errors" == "errors"
          ) "the bot chat does not get error notices (the phone-offline warning)"
        );
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system: bridge.problems { inherit lib; } host system ++ whatsapp host system
        ) self.nixosConfigurations
      );
    in
    {
      packages.mautrix-whatsapp = pkgs.callPackage ./_packages/mautrix-whatsapp {
        src = inputs.mautrix-whatsapp-src;
      };
      checks.matrix-whatsapp =
        if problems == [ ] then
          pkgs.runCommand "matrix-whatsapp" { } "touch $out"
        else
          throw "matrix-whatsapp:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.matrix-whatsapp = bridge.module;
}

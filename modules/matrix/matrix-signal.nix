# Signal in Matrix: mautrix-signal as an appservice of the host's Synapse,
# built by the shared bridge helper (modules/matrix/_lib/matrix-bridge.nix: config,
# registration, secrets, database, router entry, unit). The bridge bot is
# @signalbot:<server>, the name Sennit probes for; each Signal user is a
# ghost, @signal_<uuid>:<server>. Sennit finds it in the client well-known
# as `signal`.
#
# The bridge is a linked device of Simon's Signal account, like Signal
# Desktop. Sign-in (Sennit, or `login` to the bot) shows a QR code: an image
# whose message body and code block are the sgnl://linkdevice?uuid=...&
# pub_key=...&capabilities=... URL. The primary device scans it or opens the
# URL. The bridge replaces the code every 45 seconds (an edit of the same
# message); an old URL stops working then.
#
# The package pins libsignal to the version the bridge needs
# (modules/matrix/_packages/mautrix-signal); Signal's servers stop accepting old libsignal
# clients, so update the bridge when they do.
{ inputs, self, ... }:
let
  bridge = import ./_lib/matrix-bridge.nix { inherit self; } {
    name = "signal";
    title = "Signal";
    port = 29328;
    commandPrefix = "!signal";
    # He can leave a group for real. The portal and its messages stay.
    leavesGroups = true;
    network =
      { config, ... }:
      {
        # One user: names and avatars from Simon's own contact list are safe.
        displayname_template = ''{{or .ContactName .Nickname .ProfileName .PhoneNumber .Username "Unknown user"}}'';
        use_contact_avatars = true;
        sync_contacts_on_startup = true;
        number_in_topic = true;
        # Its name in Signal's list of linked devices.
        device_name = "Matrix (${config.networking.hostName})";
      };
    # ffmpeg converts voice messages between Signal's and Matrix's formats.
    path = pkgs: [ pkgs.ffmpeg-headless ];
  };
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      package = pkgs.callPackage ./_packages/mautrix-signal {
        src = inputs.mautrix-signal-src;
        libsignalSrc = inputs.libsignal-src;
      };
      # The helper's wiring, then what only Signal has.
      signal =
        host: system:
        let
          c = system.config;
          settings = builtins.fromJSON c.sops.templates."mautrix-signal-config.yaml".content;
          want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
        in
        lib.optionals (c.systemd.services ? mautrix-signal) (
          want (
            c.mountainous.features.matrix.bridges ? signal
          ) "the bridge is not listed as `signal`, the id Sennit reads"
          ++ want (
            settings.appservice.bot.username == "signalbot"
          ) "the bot is not @signalbot, the user Sennit probes"
          ++ want (lib.hasPrefix "Matrix (" settings.network.device_name) "the linked device has no name of its own"
        );
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system: bridge.problems { inherit lib; } host system ++ signal host system
        ) self.nixosConfigurations
      );
      # The libsignal the package links is the one the bridge's source pins.
      pinned = lib.fileContents "${inputs.mautrix-signal-src}/pkg/libsignalgo/signalversion/version.go";
      libsignal = package.libsignal-ffi.version;
    in
    {
      packages.mautrix-signal = package;
      checks.matrix-signal =
        if !(lib.hasInfix ''const Version = "v${libsignal}"'' pinned) then
          throw "matrix-signal: modules/matrix/_packages/mautrix-signal builds libsignal ${libsignal}, but the bridge's pkg/libsignalgo wants another; move libsignal-src with mautrix-signal-src"
        else if problems == [ ] then
          pkgs.runCommand "matrix-signal" { } "touch $out"
        else
          throw "matrix-signal:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.matrix-signal = bridge.module;
}

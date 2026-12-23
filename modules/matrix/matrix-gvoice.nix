# Google Voice in Matrix: mautrix-gvoice as an appservice of the host's
# Synapse, built by the shared bridge helper (modules/matrix/_lib/matrix-bridge.nix: config,
# registration, secrets, database, router entry, unit). The bridge bot is
# @gvoicebot:<server>; each Google Voice contact is a ghost,
# @gvoice_<id>:<server>. Sennit finds it in the client well-known as
# `gvoice`.
#
# Logins (Sennit or the bot's `login`) take Google cookies from a signed-in
# voice.google.com session; see docs.mau.fi/bridges/go/gvoice.
#
# Electron is not on PATH, as in upstream's Docker image. The bridge uses it
# only to sign outgoing texts; on Yari it crashes headless and cannot load the
# page upstream's script needs, so sends go unsigned and Google may rate-limit
# them (a 429 the bridge reports in the room).
{ inputs, self, ... }:
let
  bridge = import ./_lib/matrix-bridge.nix { inherit self; } {
    name = "gvoice";
    title = "Google Voice";
    port = 29338;
    commandPrefix = "!gv";
    network = _: {
      displayname_template = "{{ or .Contact.Name .Name }}";
      initial_thread_sync_count = 20;
    };
    # ffmpeg converts voicemail audio and media.
    path = pkgs: [ pkgs.ffmpeg-headless ];
  };
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      problems = lib.concatLists (
        lib.mapAttrsToList (bridge.problems { inherit lib; }) self.nixosConfigurations
      );
    in
    {
      packages.mautrix-gvoice = pkgs.callPackage ./_packages/mautrix-gvoice {
        src = inputs.mautrix-gvoice-src;
      };
      checks.matrix-gvoice =
        if problems == [ ] then
          pkgs.runCommand "matrix-gvoice" { } "touch $out"
        else
          throw "matrix-gvoice:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.matrix-gvoice = bridge.module;
}

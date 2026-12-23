# Telegram in Matrix: mautrix-telegram (the Go, bridgev2 rewrite) as an
# appservice of the host's Synapse, built by the shared bridge helper
# (modules/matrix/_lib/matrix-bridge.nix: config, registration, secrets, database, router
# entry, unit). The bridge bot is @telegrambot:<server>, the name Sennit
# probes for; each Telegram user is a ghost, @telegram_<id>:<server>.
# Sennit finds it in the client well-known as `telegram`.
#
# Telegram sign-in (Sennit or the bot's `login`) is a QR code or a phone
# number with its code (and the 2FA password when the account has one).
#
# Besides the helper's random values, the host's sops file holds Simon's
# Telegram app, from https://my.telegram.org/apps:
#   matrix-telegram-api-id, matrix-telegram-api-hash
#
# The bridge has no usable default Telegram app: it refuses to start without
# an api_id or with the example api_hash. The unit's ExecCondition guards
# that: when the sops values do not look real (an api_id of digits, an
# api_hash of 32 hex digits), it skips the start, and the unit stays
# inactive, not failed. A new host gets the two keys with `sops set` and a
# redeploy; the changed config restarts the unit.
{ inputs, self, ... }:
let
  # Exits 0 when both files hold real-looking Telegram app values, 1 (skip
  # the start) otherwise. checks.matrix-telegram runs it on samples.
  credentialsGate =
    pkgs:
    pkgs.writeShellScript "mautrix-telegram-credentials" ''
      if ${pkgs.gnugrep}/bin/grep -Eqx '[1-9][0-9]{0,11}' "$1" 2>/dev/null \
        && ${pkgs.gnugrep}/bin/grep -Eqx '[0-9a-f]{32}' "$2" 2>/dev/null; then
        exit 0
      fi
      echo "no Telegram api_id/api_hash in sops (matrix-telegram-api-id, matrix-telegram-api-hash); not starting"
      exit 1
    '';

  bridge = import ./_lib/matrix-bridge.nix { inherit self; } {
    name = "telegram";
    title = "Telegram";
    port = 29317;
    commandPrefix = "!tg";
    network =
      { config, ph }:
      {
        api_id = ph.matrix-telegram-api-id;
        api_hash = ph.matrix-telegram-api-hash;
        device_info = {
          device_model = "mautrix-telegram (${config.networking.hostName})";
          app_version = "auto";
        };
        animated_sticker.target = "gif";
        sync = {
          update_limit = 100;
          create_limit = 15;
          direct_chats = true;
        };
      };
    # Read by the unit's ExecCondition, which runs as the bridge user.
    extraSecrets =
      { secret, unit }:
      let
        appSecret = secret // {
          owner = unit;
          group = unit;
          restartUnits = [ "${unit}.service" ];
        };
      in
      {
        matrix-telegram-api-id = appSecret;
        matrix-telegram-api-hash = appSecret;
      };
    # api_id is an integer in the bridge's config: its placeholder renders
    # bare, a YAML number.
    unquoted = ph: [ ph.matrix-telegram-api-id ];
    # ffmpeg converts media and video stickers; lottieconverter converts
    # animated stickers to GIF.
    path = pkgs: [
      pkgs.ffmpeg-headless
      pkgs.lottieconverter
    ];
    # No Telegram app values yet: skip the start (inactive, not failed).
    serviceConfig =
      { config, pkgs }:
      {
        ExecCondition = "${credentialsGate pkgs} ${config.sops.secrets.matrix-telegram-api-id.path} ${config.sops.secrets.matrix-telegram-api-hash.path}";
      };
  };
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      gate = credentialsGate pkgs;
      # The helper's wiring, then what only Telegram has.
      telegram =
        host: system:
        let
          c = system.config;
          ph = c.sops.placeholder;
          secrets = c.sops.secrets;
          raw = c.sops.templates."mautrix-telegram-config.yaml".content;
          apiId = ph.matrix-telegram-api-id;
          settings = builtins.fromJSON (
            builtins.replaceStrings [ ":${apiId}," ] [ ":${builtins.toJSON apiId}," ] raw
          );
          unit = c.systemd.services.mautrix-telegram;
          condition = toString (unit.serviceConfig.ExecCondition or "");
          want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
        in
        lib.optionals (c.systemd.services ? mautrix-telegram) (
          # api_id is an integer: the placeholder must render bare, not quoted.
          want (
            lib.hasInfix ''"api_id":${apiId},'' raw
            && settings.network.api_id == apiId
            && settings.network.api_hash == ph.matrix-telegram-api-hash
          ) "the Telegram api_id/api_hash are not the sops values (api_id unquoted)"
          ++ want (
            condition
            == "${credentialsGate system.pkgs} ${secrets.matrix-telegram-api-id.path} ${secrets.matrix-telegram-api-hash.path}"
          ) "the unit does not wait for the Telegram app values (ExecCondition)"
          ++ want (
            secrets.matrix-telegram-api-id.owner == "mautrix-telegram"
            && secrets.matrix-telegram-api-hash.owner == "mautrix-telegram"
          ) "the ExecCondition cannot read the Telegram app values"
        );
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system: bridge.problems { inherit lib; } host system ++ telegram host system
        ) self.nixosConfigurations
      );
    in
    {
      packages.mautrix-telegram = pkgs.callPackage ./_packages/mautrix-telegram {
        src = inputs.mautrix-telegram-src;
      };
      # The evaluated wiring above, then the credentials gate on samples: the
      # placeholders skip the start, real-looking values let it start.
      checks.matrix-telegram =
        if problems == [ ] then
          pkgs.runCommand "matrix-telegram" { } ''
            cd $TMPDIR
            run() { printf '%s' "$1" > id; printf '%s' "$2" > hash; ${gate} id hash >/dev/null; }
            expect() { if run "$2" "$3"; then got=0; else got=$?; fi
              [ "$got" = "$1" ] || { echo "gate($2, $3) exited $got, want $1"; exit 1; }; }
            expect 1 0 unset
            expect 1 12345 tjyd5yge35lbodk1xwzw2jstp90k55qz
            expect 1 "" ""
            expect 1 12345 0123456789abcdef0123456789abcdeX
            expect 1 abc 0123456789abcdef0123456789abcdef
            expect 0 12345 0123456789abcdef0123456789abcdef
            expect 0 "$(printf '12345\n')" "$(printf '0123456789abcdef0123456789abcdef\n')"
            ${gate} missing-id missing-hash >/dev/null && { echo "gate passed with no files"; exit 1; }
            touch $out
          ''
        else
          throw "matrix-telegram:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.matrix-telegram = bridge.module;
}

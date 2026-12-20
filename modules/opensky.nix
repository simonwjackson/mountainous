# Opensky (github.com/saadkamal/opensky, MIT): control the desktop by text
# or voice through a vision model. The `opensky` layer; asama takes it.
#
# Upstream drives only X11 and Hyprland on Linux. opensky/denial.patch adds
# a Denial driver: grim captures the output through wlr-screencopy, wtype
# sends keys and text through virtual-keyboard, wlrctl moves, clicks and
# scrolls through wlr-virtual-pointer, and denialctl names the outputs.
# Denial offers both only with automation.protocols on (upstream #466;
# asama's settings-defaults.json sets it). wlrctl moves only by a
# distance and Denial has no IPC for the pointer position, so a move first
# pushes the pointer far toward a corner where the target output sits
# alone, then moves from that corner. A Denial without the virtual pointer refuses pointer actions
# with a message. Docked, the driver captures the lit output (the largest,
# if several).
#
# Start: the Opensky icon, or a Denial shortcut that runs `opensky` (Denial
# shortcuts are phone state in ~/.config/denial/shortcuts.json; asama has
# Super+Alt+O for `opensky` and Super+Alt+Escape for `opensky --stop`,
# docs/decisions/kanata.md). Opensky's own Ctrl+Space works only while an
# X11 window has focus.
#
# The model is the fleet's AI gateway (modules/ai-gateway.nix), as
# Opensky's "OpenAI-compatible API" connection, with the host's own grant
# opensky@<host>. Each model turn sends the request text and one JPEG of the
# screen to https://ai.<tailnet>/v1. The key stays in sops; the launcher
# reads it into OPENSKY_CUSTOM_API_KEY at start.
#
# Speech: Opensky expects whisper-server on 127.0.0.1:8178. The user unit
# opensky-whisper answers there (opensky/whisper-bridge.py) and sends each
# clip to the gateway's whisper-1, which Zao runs. So spoken clips leave the
# phone, unlike upstream's local Whisper.
{ inputs, ... }:
let
  gatewayUrl = "https://ai.hummingbird-lake.ts.net/v1";
  # Fastest of three that read the screen and made a valid tool call
  # (2026-12-15, 3 runs, one PNG screenshot through the gateway): Claude
  # Haiku 5.5 0.9-1.4 s, GPT-6.3 Astra 2.3-3.4 s, Gemini 4 Neon low 3.1-4.5 s.
  model = "claude-haiku-5-5";

  source =
    pkgs:
    pkgs.applyPatches {
      name = "opensky-source";
      src = inputs.opensky;
      patches = [ ./opensky/denial.patch ];
    };
in
{
  perSystem =
    { pkgs, ... }:
    {
      # Upstream's Linux driver tests, with the Denial driver's test.
      # and the Whisper bridge against a stand-in gateway.
      checks.opensky =
        pkgs.runCommand "opensky"
          {
            nativeBuildInputs = [
              pkgs.nodejs
              pkgs.python3
              pkgs.curl
            ];
          }
          ''
            (cd ${source pkgs} && node --test test/linux.test.js)
            bash ${./opensky/whisper-bridge-test.sh} ${./opensky/whisper-bridge.py}
            touch $out
          '';
    };

  nixos.modules.opensky =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      host = config.networking.hostName;
      src = source pkgs;
      modules = pkgs.importNpmLock.buildNodeModules {
        npmRoot = src;
        nodejs = pkgs.nodejs;
        # --legacy-peer-deps: electron-builder's optional Windows peer is
        # not in the lockfile; Nix brings Electron itself.
        derivationArgs.npmFlags = [
          "--legacy-peer-deps"
          "--ignore-scripts"
          "--omit=dev"
        ];
      };
      app = pkgs.runCommand "opensky-app" { } ''
        mkdir -p $out
        cp -r ${src}/app ${src}/assets ${src}/package.json $out/
        ln -s ${modules}/node_modules $out/node_modules
      '';
      # First start only: connect to the gateway. Opensky reads the key from
      # the environment only while customBaseUrl equals OPENSKY_CUSTOM_BASE_URL.
      preferences = builtins.toJSON {
        provider = "custom";
        customBaseUrl = gatewayUrl;
        models.custom = model;
        onboarded = true;
      };
      opensky = pkgs.writeShellApplication {
        name = "opensky";
        runtimeInputs = [
          pkgs.grim
          pkgs.wlrctl
          pkgs.wtype
          pkgs.xdg-utils
        ];
        text = ''
          dir="''${XDG_CONFIG_HOME:-$HOME/.config}/Opensky"
          if [ ! -e "$dir/preferences.json" ]; then
            mkdir -p "$dir"
            (umask 077 && printf '%s' ${lib.escapeShellArg preferences} >"$dir/preferences.json")
          fi
          key=${config.sops.secrets.opensky-ai-gateway-api-key.path}
          if [ -r "$key" ]; then
            OPENSKY_CUSTOM_API_KEY=$(cat "$key")
            export OPENSKY_CUSTOM_API_KEY
          fi
          export OPENSKY_CUSTOM_BASE_URL=${gatewayUrl}
          # X11 on the command line: Opensky asks for X11 only at run time,
          # after NIXOS_OZONE_WL's Wayland hint has chosen the browser's
          # platform, and its GPU process then crashed on the X11 one.
          exec ${lib.getExe pkgs.electron_44} ${app} --ozone-platform=x11 --password-store=basic "$@"
        '';
      };
      desktop = pkgs.makeDesktopItem {
        name = "opensky";
        desktopName = "Opensky";
        comment = "Control the desktop by text";
        exec = "opensky";
        icon = "${src}/assets/icon.png";
        categories = [ "Utility" ];
      };
    in
    {
      systemd.user.services.opensky-whisper = {
        description = "Opensky speech through the AI gateway's whisper-1";
        wantedBy = [ "default.target" ];
        environment = {
          OPENSKY_GATEWAY_URL = gatewayUrl;
          OPENSKY_KEY_FILE = config.sops.secrets.opensky-ai-gateway-api-key.path;
        };
        unitConfig.ConditionUser = "simon";
        serviceConfig = {
          ExecStart = "${pkgs.python3}/bin/python3 ${./opensky/whisper-bridge.py}";
          Restart = "on-failure";
        };
      };
      environment.systemPackages = [
        opensky
        desktop
      ];
      # The host's grant on the AI gateway (modules/ai-gateway.nix).
      sops.secrets.opensky-ai-gateway-api-key = {
        sopsFile = ../secrets/hosts/${host}.yaml;
        key = "ai-gateway-key-opensky-${host}";
        owner = "simon";
        mode = "0400";
      };
    };
}

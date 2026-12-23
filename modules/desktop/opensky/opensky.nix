# Opensky (github.com/saadkamal/opensky, MIT): control the desktop by text
# or voice through a vision model. The `opensky` layer; asama and myoko
# take it. `mountainous.features.opensky.desktop` picks the build.
#
# Hyprland (myoko) runs upstream v0.9.10. Upstream refuses more than one
# active output there; opensky/hyprland-outputs.patch keeps each request on
# the output with the window in use, from the picture to the click. The
# shortcuts and window rules are opensky/hyprland.lua, which hyprland.lua
# loads where it is installed. Screen recording still takes the panel only.
#
# Denial (asama) runs 0.6.3: denial.patch does not apply to later releases.
# That upstream drives only X11 and Hyprland on Linux. opensky/denial.patch adds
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
# Start: the Opensky icon, Super+Alt+O for `opensky` or Super+Alt+Escape
# for `opensky --stop`. On Denial the shortcuts are phone state in
# ~/.config/denial/shortcuts.json (docs/decisions/kanata.md). Opensky's own
# Ctrl+Space works only while an X11 window has focus.
#
# The model is the fleet's AI gateway (modules/ai/gateway/ai-gateway.nix), as
# Opensky's "OpenAI-compatible API" connection, with the host's own grant
# opensky@<host>. Each model turn sends the request text and one JPEG of the
# screen to https://ai.<tailnet>/v1. The key stays in sops; the launcher
# reads it into OPENSKY_CUSTOM_API_KEY at start.
#
# Speech: Opensky expects whisper-server on 127.0.0.1:8178. The user unit
# opensky-whisper answers there (opensky/whisper-bridge.py) and sends each
# clip to the gateway's whisper-1, which Zao runs. So spoken clips leave the
# device, unlike upstream's local Whisper.
{ inputs, ... }:
let
  gatewayUrl = "https://ai.hummingbird-lake.ts.net/v1";
  # Fastest of three that read the screen and made a valid tool call
  # (2026-12-15, 3 runs, one PNG screenshot through the gateway): Claude
  # Haiku 5.5 0.9-1.4 s, GPT-6.3 Astra 2.3-3.4 s, Gemini 4 Neon low 3.1-4.5 s.
  model = "claude-haiku-5-5";

  sources = pkgs: {
    denial = pkgs.applyPatches {
      name = "opensky-source";
      src = inputs.opensky;
      patches = [ ./opensky/denial.patch ];
    };
    hyprland = pkgs.applyPatches {
      name = "opensky-hyprland-source";
      src = inputs.opensky-hyprland;
      patches = [ ./opensky/hyprland-outputs.patch ];
    };
  };
in
{
  perSystem =
    { pkgs, ... }:
    {
      # Upstream's Linux driver tests with each patch's own tests, the
      # Hyprland shortcuts, and the Whisper bridge against a stand-in gateway.
      checks.opensky =
        pkgs.runCommand "opensky"
          {
            nativeBuildInputs = [
              pkgs.nodejs
              pkgs.python3
              pkgs.curl
              pkgs.lua
            ];
          }
          ''
            (cd ${(sources pkgs).denial} && node --test test/linux.test.js)
            (cd ${(sources pkgs).hyprland} && node --test test/linux.test.js test/headless-capture.test.js)
            lua ${./opensky/hyprland.test.lua} ${./opensky/hyprland.lua} ${../session/hyprland/hyprland.lua}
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
      cfg = config.mountainous.features.opensky;
      onHyprland = cfg.desktop == "hyprland";
      host = config.networking.hostName;
      src = (sources pkgs).${cfg.desktop};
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
      preferences = builtins.toJSON (
        {
          provider = "custom";
          customBaseUrl = gatewayUrl;
          models.custom = model;
          onboarded = true;
        }
        // lib.optionalAttrs onHyprland {
          # Nix brings the new versions.
          automaticUpdates = false;
        }
      );
      opensky = pkgs.writeShellApplication {
        name = "opensky";
        runtimeInputs = [
          pkgs.grim
          pkgs.wlrctl
          pkgs.wtype
          pkgs.xdg-utils
        ]
        ++ lib.optionals onHyprland [
          config.programs.hyprland.package # hyprctl
          pkgs.jq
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
          export OPENSKY_CUSTOM_BASE_URL=${gatewayUrl}${lib.optionalString onHyprland ''

            # XWayland windows are not scaled here (force_zero_scaling), so
            # the bar would show at two thirds of its size on a 1.5 screen.
            scale=$(hyprctl -j monitors | jq -r 'map(.scale) | max // 1') || scale=1
            set -- "--force-device-scale-factor=''${scale:-1}" "$@"
          ''}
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
      options.mountainous.features.opensky.desktop = lib.mkOption {
        type = lib.types.enum [
          "denial"
          "hyprland"
        ];
        default = if config.programs.hyprland.enable then "hyprland" else "denial";
        defaultText = lib.literalExpression ''if config.programs.hyprland.enable then "hyprland" else "denial"'';
        description = "The desktop Opensky controls on this host.";
      };
      config = {
        hjem.users.simon.files.".config/hypr/opensky.lua" = lib.mkIf onHyprland {
          source = ./opensky/hyprland.lua;
        };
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
        # The host's grant on the AI gateway (modules/ai/gateway/ai-gateway.nix).
        sops.secrets.opensky-ai-gateway-api-key = {
          sopsFile = ../../../secrets/hosts/${host}.yaml;
          key = "ai-gateway-key-opensky-${host}";
          owner = "simon";
          mode = "0400";
        };
      };
    };
}

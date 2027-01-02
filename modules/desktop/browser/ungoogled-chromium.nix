# The `ungoogled-chromium` layer: Simon's browser on asama (2026-12-13) and daisen.
# docs/asama.md "Browser" has the how and why.
#
#   - ungoogled-chromium from nixpkgs, on Simon's own profile
#     (~/.config/chromium, the same directory as Chromium's).
#   - Two seeded extensions, chromium-web-store and Dark Reader. Simon installs and updates
#     every other extension in the browser; Nix never does.
#   - AI agents drive tabs that Simon approves, through Microsoft's
#     Playwright extension and `browser-mcp` (Playwright MCP, extension
#     mode). It works through chrome.debugger: no CDP port, and nothing here
#     passes --remote-debugging-port.
#   - A chromeless app window (--app) for YouTube, and for no other app
#     (Simon, 2027-01-01). web-apps.json is the desktop layer's list.
#   - Managed policies for the settings below. Chromium shows "Your browser
#     is managed" because of them (accepted, Simon).
{ inputs, self, ... }:
let
  # chromium-web-store's ID (from the key in its manifest) and the version of
  # the pinned CRX. checks.ungoogled-chromium reads both from the CRX.
  webStore = {
    id = "ocaahdebbfolfmndjeplogmgcagdmblk";
    version = "1.5.5.4";
  };

  # Launch switches only: pages cannot see them.
  flags = [
    # ungoogled's own switch (chrome://flags/#extension-mime-request-handling):
    # a CRX link prompts to install, which chromium-web-store needs.
    "--extension-mime-request-handling=always-prompt-for-install"
    # The Playwright extension attaches with chrome.debugger. This switch
    # hides the infobar that says an extension is debugging the browser.
    "--silent-debugger-extension-api"
    # Scrollbars stay hidden until a page scrolls, then fade out
    # (chrome://flags/#overlay-scrollbars, "Overlay (with fade out)"; Simon,
    # 2026-12-13). Chromium keeps only the last --enable-features, and
    # nixpkgs' Wayland wrapper passes --enable-features=WaylandWindowDecorations
    # before these, so that feature is repeated here. A host adds its own with
    # mountainous.ungoogledChromium.extraFeatures, never with extraFlags.
    "--enable-features=WaylandWindowDecorations,OverlayScrollbar:mode/overlay"
  ];
  # The same switches with a host's features in the last one.
  flagsWith =
    lib: features: lib.init flags ++ [ (lib.concatStringsSep "," ([ (lib.last flags) ] ++ features)) ];

  policies = {
    # Keep cookies and site data across restarts. ungoogled 153 clears them
    # only with its clear-data-on-exit flag (off); this also stops a
    # "session only" default.
    DefaultCookiesSetting = 1;
    # ungoogled defaults to disable_non_proxied_udp, which leaves calls only
    # TCP relays. This keeps UDP on the default route and hides local
    # addresses, so Teams and Meet calls work.
    WebRtcIPHandling = "default_public_interface_only";
    # Spelling from the dictionary file declared below. ungoogled cannot
    # download one, and the enhanced (Google) service stays off.
    SpellcheckEnabled = true;
    SpellcheckLanguage = [ "en-US" ];
    SpellCheckServiceEnabled = false;
    MetricsReportingEnabled = false;
    SearchSuggestEnabled = false;
  };
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      c = self.nixosConfigurations.asama.config;
      browser = c.mountainous.ungoogledChromium.package;
      # Only the text: the CRX it names is an aarch64 path.
      seed = builtins.fromJSON (builtins.unsafeDiscardStringContext c.mountainous.ungoogledChromium.seedJson);
      # The launcher entries and icons of app windows, on each device.
      webAppPackages =
        host:
        lib.filter (lib.hasPrefix "webapp-") (
          map lib.getName self.nixosConfigurations.${host}.config.environment.systemPackages
        );
      managed = builtins.fromJSON c.environment.etc."chromium/policies/managed/extra.json".text;
    in
    {
      checks.ungoogled-chromium =
        assert lib.assertMsg (browser.pname == "ungoogled-chromium") "asama: the browser is not ungoogled-chromium";
        assert lib.assertMsg (lib.all (
          flag: lib.hasInfix flag browser.buildCommand
        ) flags) "asama: a browser launch switch is missing";
        # The desktop layer's browser and web-app launchers pass a CDP port.
        assert lib.assertMsg (
          !lib.hasInfix "remote-debugging" browser.buildCommand
        ) "asama: the browser passes a remote-debugging switch";
        assert lib.assertMsg (!(c.mountainous ? browser)) "asama: the desktop browser layer (CDP) is back";
        assert lib.assertMsg (managed == policies) "asama: the managed policies differ";
        assert lib.assertMsg (lib.elem "/share/chromium" c.environment.pathsToLink) "asama: the seed is not linked";
        assert lib.assertMsg (
          seed.external_version == webStore.version && lib.hasSuffix "-chromium-web-store-${webStore.version}.crx" seed.external_crx
        ) "asama: the seed descriptor does not name the pinned CRX";
        assert lib.assertMsg (lib.all (
          host: lib.sort lib.lessThan (webAppPackages host) == [ "webapp-youtube.desktop" "webapp-youtube.svg" ]
        ) [ "asama" "daisen" ]) "asama or daisen: YouTube must be the only app window";
        pkgs.runCommand "ungoogled-chromium"
          {
            nativeBuildInputs = [ pkgs.python3 ];
            CRX = inputs.chromium-web-store-crx;
            EXPECTED_ID = webStore.id;
            EXPECTED_VERSION = webStore.version;
          }
          ''
            python3 ${./_tests/test_crx_seed.py}
            touch "$out"
          '';
    };

  nixos.modules.ungoogled-chromium =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      browser = pkgs.ungoogled-chromium.override {
        commandLineArgs = lib.concatStringsSep " " (
          flagsWith lib config.mountainous.ungoogledChromium.extraFeatures
          ++ config.mountainous.ungoogledChromium.extraFlags
        );
      };

      # Chromium's external extension descriptor (the ungoogled FAQ,
      # "Installing the CRX file", option 4). nixpkgs moves Chromium's
      # /usr/share/chromium/extensions to /run/current-system/sw. ungoogled
      # removes the extension update check, so the descriptor names a local
      # CRX; an update URL would never be fetched. Chromium installs it once
      # and keeps a newer installed version. Uninstalling it in the browser
      # is final for that profile.
      crx = pkgs.runCommand "chromium-web-store-${webStore.version}.crx" { } ''
        cp ${inputs.chromium-web-store-crx} "$out"
      '';
      seedJson = builtins.toJSON {
        external_crx = "${crx}";
        external_version = webStore.version;
      };
      seed = pkgs.writeTextDir "share/chromium/extensions/${webStore.id}.json" seedJson;

      # Dark Reader, seeded the same way (Simon, 2026-12-14). The pinned CRX
      # only matters for the first install: chromium-web-store offers its
      # updates from the Web Store, so this pin never needs a bump. The URL
      # is the one the Web Store's update check names for this version.
      darkReader = rec {
        id = "eimadpbcbfnmbkopoojfekhnkhdbieeh";
        version = "4.9.135";
        crx = pkgs.fetchurl {
          name = "dark-reader-${version}.crx";
          url = "https://clients2.googleusercontent.com/crx/blobs/AVFY1MM0PfGje1oP21iKLPlnNjs97oSf5SiBgCPQy4gBky4anfviPmGbnVTF7rzR205ZKM92JoQOgq25UmJakOSf32RaBBmdEIAJNQmWtoPOHFRqo7uML_UEBqTKpiLtA9wAxlKa5VPTh6sw9XoKdCFJFOCcq1HoubWB/EIMADPBCBFNMBKOPOOJFEKHNKHDBIEEH_4_9_135_0.crx";
          sha256 = "0b7857ae92fd3aeab4292bb755aa0f108de6b68bc12f18d0c87fe757cdd40a9d";
        };
      };
      darkReaderSeed = pkgs.writeTextDir "share/chromium/extensions/${darkReader.id}.json" (
        builtins.toJSON {
          external_crx = "${darkReader.crx}";
          external_version = darkReader.version;
        }
      );

      # App windows open in the running browser, so they share its profile
      # and sign-ins.
      web-app = pkgs.writeShellApplication {
        name = "web-app";
        text = ''
          # usage: web-app <url> [extra chromium args...]
          url="''${1:?url required}"
          shift
          exec ${browser}/bin/chromium --app="$url" "$@"
        '';
      };

      # Playwright MCP in extension mode, for agents on other hosts over SSH
      # stdio (docs/asama.md). It must run here: it opens the extension's
      # connect page with this browser, and the extension reaches it on
      # localhost. @latest follows the extension, which Simon updates in the
      # browser.
      browser-mcp = pkgs.writeShellApplication {
        name = "browser-mcp";
        runtimeInputs = [
          pkgs.nodejs
          pkgs.systemd
        ];
        text = ''
          # Over SSH there is no session environment. Take Denial's from the
          # user manager, so the browser can start if it is not running.
          if [ -z "''${WAYLAND_DISPLAY:-}" ]; then
            while IFS='=' read -r name value; do
              case "$name" in
                WAYLAND_DISPLAY | DISPLAY | NIXOS_OZONE_WL | XDG_CURRENT_DESKTOP | XDG_SESSION_TYPE)
                  export "$name=$value"
                  ;;
              esac
            done < <(systemctl --user show-environment)
          fi
          # The extension's token skips the approval page. It belongs to the
          # profile, so it stays in this home and out of git.
          token="''${XDG_CONFIG_HOME:-$HOME/.config}/playwright-mcp/extension-token"
          if [ -z "''${PLAYWRIGHT_MCP_EXTENSION_TOKEN:-}" ] && [ -r "$token" ]; then
            PLAYWRIGHT_MCP_EXTENSION_TOKEN=$(<"$token")
            export PLAYWRIGHT_MCP_EXTENSION_TOKEN
          fi
          exec npx --yes @playwright/mcp@latest --extension \
            --executable-path ${browser}/bin/chromium "$@"
        '';
      };

      dictionary = pkgs.hunspellDictsChromium.en_US;
    in
    {
      options.mountainous.ungoogledChromium = {
        package = lib.mkOption {
          type = lib.types.package;
          readOnly = true;
          internal = true;
          default = browser;
          description = "The wrapped browser, for checks.ungoogled-chromium.";
        };
        extraFlags = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "More launch switches for this host. Pages cannot see them.";
        };
        extraFeatures = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "AcceleratedVideoDecoder" ];
          description = ''
            Chromium features to turn on for this host. They go into the one
            --enable-features, because Chromium keeps only the last such switch.
          '';
        };
        seedJson = lib.mkOption {
          type = lib.types.str;
          readOnly = true;
          internal = true;
          default = seedJson;
          description = "The external extension descriptor, for checks.ungoogled-chromium.";
        };
        webApps = lib.mkOption {
          type = lib.types.attrsOf (lib.types.attrsOf lib.types.str);
          default = {
            youtube = {
              name = "YouTube";
              url = "https://www.youtube.com";
              host = "www.youtube.com";
              letter = "Y";
              tint = "#ff0000";
            };
          };
          description = ''
            The app windows in the launcher. A host that sets this replaces the
            list. Fields: name, url, host (exactly the URL's host), letter, tint.
          '';
        };
      };

      config = {
        environment.systemPackages = [
          browser
          seed
          darkReaderSeed
          web-app
          browser-mcp
        ]
        ++ import ./_lib/web-apps.nix {
          inherit pkgs;
          launcher = "${web-app}/bin/web-app";
          apps = config.mountainous.ungoogledChromium.webApps;
        };
        environment.pathsToLink = [ "/share/chromium" ];

        # Only the policy files: the browser comes from systemPackages.
        programs.chromium = {
          enable = true;
          extraOpts = policies;
        };

        # Chromium reads spelling dictionaries from the profile only.
        hjem.users.simon.files.".config/chromium/Dictionaries/${dictionary.dictFileName}".source =
          dictionary;
      };
    };
}

# Web apps: Chromium in --app mode, tiled as windows without browser chrome.
# See docs/decisions/web-apps.md for Wayland flags, single-profile architecture, and CDP flags.
#
# A web app is declared here and never installed through Chromium's own
# Install button. The two paths draw different window frames: --app=<url>
# produces a frameless window, while a Chromium-installed PWA (--app-id=<id>)
# always draws Chromium's own client-side title bar. That choice is upstream
# and there is no flag for it. See docs/decisions/web-apps.md.
{
  nixos.modules.desktop =
    { pkgs, ... }:
    let
      # Kept in one place: modules/desktop/browser/browser.nix reads DevToolsActivePort from
      # this directory, and the path is baked into both sides.
      profileDir = "$HOME/.local/share/mountainous/browser";

      web-app = pkgs.writeShellApplication {
        name = "web-app";
        runtimeInputs = [ pkgs.chromium ];
        text = ''
          # usage: web-app <url> [extra chromium args...]
          url="''${1:?url required}"
          shift || true

          profile="${profileDir}"
          mkdir -p "$profile"

          exec chromium \
            --app="$url" \
            --ozone-platform=wayland \
            --user-data-dir="$profile" \
            --remote-debugging-port=0 \
            --no-first-run \
            --no-default-browser-check \
            --enable-features=TurnOffStreamingMediaCachingOnBattery,QuickIntensiveWakeUpThrottlingAfterLoading \
            "$@"
        '';
      };
    in
    {
      # One launcher entry and icon per app in web-apps.json (modules/desktop/browser/_lib/web-apps.nix).
      # The desktop icon themes read that list too: modules/desktop/art/_lib/desktop-art.nix
      # draws each app a lettermark per theme.
      environment.systemPackages = [
        pkgs.chromium
        web-app
      ]
      ++ import ./_lib/web-apps.nix {
        inherit pkgs;
        launcher = "${web-app}/bin/web-app";
        apps = builtins.fromJSON (builtins.readFile ./web-apps.json);
      };

      # Correct for anything launched after a fresh login, and harmless for
      # the app entries above, which no longer depend on it.
      environment.sessionVariables.NIXOS_OZONE_WL = "1";
    };
}

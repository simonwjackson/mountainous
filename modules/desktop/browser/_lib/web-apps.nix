# Launcher entries and lettermark icons for the declared web apps: Chromium
# --app windows, which have no tab strip, address bar or title bar.
#
# The caller gives the apps and the launcher, a command that takes the app's
# URL. The browser, its profile and its flags stay with the layer that owns
# them: modules/desktop/browser/web-apps.nix on the desktop, with the apps of
# web-apps.json, and modules/desktop/browser/ungoogled-chromium.nix on asama and daisen,
# with its own list. Returns the packages to add to environment.systemPackages.
#
# `apps`: by ID, each with name, url, host, letter and tint. `host` must match
# the URL's host exactly, because Chromium builds the window class from it.
{
  pkgs,
  launcher,
  apps,
}:
let
  # An entry with no Icon= makes every icon lookup fail, and the dock logs
  # the failure on each frame it repaints. The site's own favicon needs a
  # download, which a Nix build cannot do without a pinned hash, so each
  # app gets a drawn lettermark instead. It is offline, reproducible, and
  # distinct per app.
  mkWebAppIcon =
    id: app:
    pkgs.writeTextDir "share/icons/hicolor/scalable/apps/webapp-${id}.svg" ''
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64" width="64" height="64">
        <rect width="64" height="64" rx="14" fill="${app.tint}"/>
        <text x="32" y="45" text-anchor="middle" fill="#ffffff"
              font-family="monospace" font-size="38" font-weight="bold">${app.letter}</text>
      </svg>
    '';

  mkWebApp =
    id: app:
    pkgs.makeDesktopItem {
      name = "webapp-${id}";
      desktopName = app.name;
      comment = "${app.name}, as an app window";
      categories = [ "Network" ];
      exec = "${launcher} ${app.url}";
      icon = "webapp-${id}";
      # Observed on hiyori, not guessed:
      #   https://www.reddit.com    -> chrome-www.reddit.com__-Default
      #   https://music.youtube.com -> chrome-music.youtube.com__-Default
      #
      # The dock reads this field to turn a window class into an icon
      # name, so it must stay exact.
      startupWMClass = "chrome-${app.host}__-Default";
    };
in
pkgs.lib.mapAttrsToList mkWebApp apps ++ pkgs.lib.mapAttrsToList mkWebAppIcon apps

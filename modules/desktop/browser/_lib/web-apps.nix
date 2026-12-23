# Launcher entries and lettermark icons for the declared web apps: Chromium
# --app windows, which have no tab strip, address bar or title bar.
# modules/desktop/browser/web-apps.json lists the apps; the desktop icon themes read it too
# (modules/desktop/art/_lib/desktop-art.nix draws each a lettermark per theme).
#
# The caller gives the launcher: a command that takes the app's URL. The
# browser, its profile and its flags stay with the layer that owns them
# (modules/desktop/browser/web-apps.nix on the desktop, modules/desktop/browser/ungoogled-chromium.nix on
# asama). Returns the packages to add to environment.systemPackages.
# `extraApps` adds a host's own apps (same fields as web-apps.json) to the
# shared list.
{
  pkgs,
  launcher,
  extraApps ? { },
}:
let
  # `host` must match the URL's host exactly, because Chromium builds the
  # window class from it.
  webApps = builtins.fromJSON (builtins.readFile ../web-apps.json) // extraApps;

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
pkgs.lib.mapAttrsToList mkWebApp webApps ++ pkgs.lib.mapAttrsToList mkWebAppIcon webApps

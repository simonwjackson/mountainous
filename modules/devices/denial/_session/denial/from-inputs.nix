# Denial built from the flake inputs, for every Denial device: asama
# and the Galaxy tablets (device.nix).
#
# fromSource builds deniald, denial-portal, the shell, Settings and the
# Polkit agent from the integration forks (denial-source,
# denial-apps-source, denial-keyring-apps); without it, they are the unmodified
# Arch release (package.nix). The shell and its plugins build from source
# either way.
{
  pkgs,
  inputs,
  fromSource,
  keyringApps ? null,
  # The device has nixos-nx809j's fan mode service (asama): the shell takes
  # Silent mode's tile and status-bar mark. It needs ShellStatusMark,
  # which no Denial release has yet, so it needs fromSource.
  fanMode ? false,
  # The device runs denial-dark-mode (denial-plugins' nixosModules.dark-mode,
  # ./dark-mode.nix): the shell takes Dark mode's tile and Settings page,
  # whose schedule that service keeps.
  darkMode ? false,
  # The device runs tailscaled with simon as its operator (asama,
  # ../network.nix): the shell takes the Tailscale tile, whose hold panel
  # picks the exit node. The panel needs ShellQuickTileDetail, the fork's
  # local/quick-tile-detail, so it needs fromSource.
  tailscale ? false,
  # The shell takes the AI quota tile and its Settings page (asama). They
  # need what only denial-quota-source has yet.
  quotaTile ? false,
}:
assert fanMode -> fromSource;
assert tailscale -> fromSource;
assert quotaTile -> fromSource;
let
  # Simon's theme, Acceptance: the shell's plugin and denial-look's slot
  # (acceptance.nix). Only from source: ShellThemeContribution and the
  # slot are the forks' theme layer, in no Denial release.
  acceptance = import ./acceptance.nix inputs.acceptance;
  gpui = import ./gpui.nix inputs;
in
pkgs.callPackage ./package.nix {
  denialSource = if fromSource then inputs.denial-source else null;
  # The shell, deniald and Settings, ahead for AI quota, on every device
  # alike (checks.denial-versions), also where the quota plugin is off.
  aheadSource = if fromSource then inputs.denial-quota-source else null;
  aheadSettings = if fromSource && keyringApps != null then inputs.denial-quota-apps else null;
  # The shell and Settings from source as well (shell.nix, settings.nix).
  pluginManagerArchive = inputs.denial-arch-plugin-manager;
  taskbarSource = inputs.denial-plugins-source;
  # From github.com/simonwjackson/denial-plugins (docs/asama.md): Caffeine,
  # a quick-settings tile that keeps the display awake, with a Settings
  # page; Silent mode, a tile and a status-bar mark for the fan mode
  # (nixos-nx809j fan-mode.nix). Silent mode needs ShellStatusMark
  # (upstream main since #474, in denial-source), so it joins only with it.
  # Dark mode, a tile that switches the look, and its schedule's page.
  # Tailscale, a tile that connects and disconnects the tailnet, with a
  # hold panel for the exit node.
  localPlugins = [
    inputs.simon-denial-plugins.lib.localPlugins.caffeine
  ]
  ++ pkgs.lib.optional fanMode inputs.simon-denial-plugins.lib.localPlugins.silent_mode
  ++ pkgs.lib.optional darkMode inputs.simon-denial-plugins.lib.localPlugins.dark_mode
  ++ pkgs.lib.optional tailscale inputs.simon-denial-plugins.lib.localPlugins.tailscale
  ++ pkgs.lib.optional fromSource acceptance.plugin
  ++ pkgs.lib.optional quotaTile {
    name = "denial_quota";
    src = inputs.denial-quota-source + "/plugins/denial_quota";
    provides = [
      {
        contract = "package:denial_flutter_sdk/dashboard.dart#ShellQuickTile";
        count = 1;
      }
      {
        contract = "package:denial_flutter_sdk/plugin_settings.dart#ShellSettingsPage";
        count = 1;
      }
    ];
    quickTiles = [ "QuotaTile()" ];
    settingsPages = [ "QuotaSettingsPage()" ];
  };
  themeApps = if fromSource then acceptance.apps else (src: drv: drv);
  dartSdk = inputs.denial-dart-sdk;
  denialAppsSource = if fromSource then inputs.denial-apps-source else null;
  # The Polkit agent and its dialogs, the file chooser among them
  # (polkit.nix), with denial-portal from denial-source (portal.nix).
  inherit keyringApps;
  polkitSource =
    if !fromSource then null else if keyringApps != null then keyringApps else inputs.denial-apps-source;
  gpuiSource = gpui.apps.source;
  lockedGpuiSource = gpui.locked;
  archives = [
    inputs.denial-arch-denial
    inputs.denial-arch-engine
    inputs.denial-arch-plugin-manager
  ];
}

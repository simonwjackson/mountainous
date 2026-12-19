# Denial built from the flake inputs, for every Denial device: asama
# (../denial.nix) and the Galaxy Tab S6 (lib/tabs6/denial.nix).
#
# fromSource builds deniald, the shell and Settings from the integration
# fork (denial-source, denial-apps-source); without it, deniald and Settings
# are the unmodified Arch release (package.nix). The shell and its plugins
# build from source either way.
{
  pkgs,
  inputs,
  fromSource,
  # The device has nixos-nx809j's fan mode service (asama): the shell takes
  # Silent mode's tile and status-bar mark. It needs the fork's
  # ShellStatusIndicator, so it needs fromSource.
  fanMode ? false,
}:
assert fanMode -> fromSource;
pkgs.callPackage ./package.nix {
  denialSource = if fromSource then inputs.denial-source else null;
  # The shell and Settings from source as well (shell.nix, settings.nix).
  pluginManagerArchive = inputs.denial-arch-plugin-manager;
  taskbarSource = inputs.denial-plugins-source;
  # From github.com/simonwjackson/denial-plugins (docs/asama.md): Caffeine,
  # a quick-settings tile that keeps the display awake, with a Settings
  # page; Silent mode, a tile and a status-bar mark for the fan mode
  # (nixos-nx809j fan-mode.nix). Silent mode needs ShellStatusIndicator,
  # which only the fork has (denial-source), so it joins only with it.
  localPlugins = [
    inputs.simon-denial-plugins.lib.localPlugins.caffeine
  ]
  ++ pkgs.lib.optional fanMode inputs.simon-denial-plugins.lib.localPlugins.silent_mode;
  dartSdk = inputs.denial-dart-sdk;
  denialAppsSource = if fromSource then inputs.denial-apps-source else null;
  gpuiSource = inputs.gpui-source;
  archives = [
    inputs.denial-arch-denial
    inputs.denial-arch-engine
    inputs.denial-arch-plugin-manager
  ];
}

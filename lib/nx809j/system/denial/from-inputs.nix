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
}:
pkgs.callPackage ./package.nix {
  denialSource = if fromSource then inputs.denial-source else null;
  # The shell and Settings from source as well (shell.nix, settings.nix).
  pluginManagerArchive = inputs.denial-arch-plugin-manager;
  taskbarSource = inputs.denial-plugins-source;
  # Caffeine, a quick-settings tile that keeps the display awake
  # (plugins/caffeine, docs/asama.md).
  localPlugins = [
    {
      name = "caffeine";
      src = ./plugins/caffeine;
      quickTiles = [ "CaffeineTile()" ];
    }
  ];
  dartSdk = inputs.denial-dart-sdk;
  denialAppsSource = if fromSource then inputs.denial-apps-source else null;
  gpuiSource = inputs.gpui-source;
  archives = [
    inputs.denial-arch-denial
    inputs.denial-arch-engine
    inputs.denial-arch-plugin-manager
  ];
}

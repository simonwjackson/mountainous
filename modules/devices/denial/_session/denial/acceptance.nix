# Simon's theme, Acceptance (github.com/simonwjackson/acceptance), compiled
# into Denial. The integration forks keep only the theming capability; the
# theme's values live in that repository. `appearance.theme:
# design-language` picks it, in the shell and in the apps.
#
# - plugin: the shell's theme, a Denial plugin package that provides
#   ShellThemeContribution, in the shape shell.nix takes in localPlugins.
# - apps SRC DRV: DRV, a package built from the denial-apps source SRC
#   (Settings, the Polkit agent, Calls, Clip, Markup, Tasks), with
#   Acceptance in denial-look's src/contributed.rs, the slot
#   recompithecus/nutus leaves empty. The copy happens after unpacking, so
#   the Cargo lock is still read from the flake input (no import from
#   derivation). A source without the slot (one from before the theme
#   moved, which still carries it) gives DRV unchanged.
acceptance:
let
  slot = "libraries/denial-look/src/contributed.rs";
in
{
  plugin = acceptance.lib.localPlugins.acceptance;

  apps =
    src: drv:
    if !(builtins.pathExists "${src}/${slot}") then
      drv
    else
      drv.overrideAttrs (old: {
        postPatch = (old.postPatch or "") + ''
          for slot in $(find "$NIX_BUILD_TOP" -path '*/denial-apps/${slot}' -not -path '*/cargo-vendor-dir/*'); do
            chmod u+w "$slot"
            cp ${acceptance.lib.denialLookThemes} "$slot"
            echo "Acceptance in $slot"
          done
        '';
      });
}

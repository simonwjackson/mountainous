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
  # Only newer Nutus tags require the extra field. Inherit the app default
  # until Acceptance defines its own, without changing its text ratio.
  themeFor = src:
    let
      theme = acceptance.lib.denialLookThemes;
      api = builtins.readFile "${src}/libraries/denial-look/src/theme.rs";
      contents = builtins.readFile theme;
    in
    if builtins.match ".*pub picture_mark: PictureMark,.*" api != null
      && builtins.match ".*picture_mark:.*" contents == null then
      builtins.toFile "contributed.rs" (builtins.replaceStrings
        [ "pub const THEME: Theme = Theme {" ]
        [ "pub const THEME: Theme = Theme { picture_mark: crate::theme::DENIAL.picture_mark," ]
        contents)
    else theme;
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
            cp ${themeFor src} "$slot"
            echo "Acceptance in $slot"
          done
        '';
      });
}

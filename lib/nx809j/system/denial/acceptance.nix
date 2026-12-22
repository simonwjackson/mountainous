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
  # Newer Nutus tags require an explicit ratio. Keep the old conversion
  # (ratio 1) until Acceptance and all app pins use the same API.
  themeFor = src:
    let
      theme = acceptance.lib.denialLookThemes;
      api = builtins.readFile "${src}/libraries/denial-look/src/theme.rs";
      needsRatio = builtins.match ".*pub app_text_ratio: f32,.*" api != null;
      # Use Denial's built-in default for the field introduced after Markup's pin.
      mark = if builtins.match ".*pub picture_mark: PictureMark,.*" api != null then
        "picture_mark: crate::theme::DENIAL.picture_mark," else "";
    in
    if !needsRatio then theme else builtins.toFile "contributed.rs" (builtins.replaceStrings
      [ "pub const THEME: Theme = Theme {" "crate::theme::shell_length(" "crate::theme::as_shell_length(" ]
      [ ''
        const fn to_units(lp: f32) -> f32 { crate::theme::shell_length(lp, 1.0) }
        #[cfg(test)]
        const fn to_shell(units: f32) -> f32 { crate::theme::as_shell_length(units, 1.0) }
        pub const THEME: Theme = Theme {
            app_text_ratio: 1.0,${mark}'' "to_units(" "to_shell(" ]
      (builtins.readFile theme));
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

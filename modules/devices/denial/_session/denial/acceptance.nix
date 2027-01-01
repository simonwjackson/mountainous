# Simon's theme, Acceptance (github.com/simonwjackson/acceptance), compiled
# into Denial. The integration forks keep only the theming capability; the
# theme's values live in that repository. `appearance.theme:
# design-language` picks it, in the shell and in the apps.
#
# - plugin: the shell's theme, a Denial plugin package that provides
#   ShellThemeContribution, in the shape shell.nix takes in localPlugins.
# - package PKGS: the theme as data, share/denial/themes/design-language. A
#   shell or app that reads theme packages takes it before what is compiled
#   in; a folder of that name in ~/.local/share/denial/themes comes first.
# - apps SRC DRV: DRV, a package built from the denial-apps source SRC
#   (Settings, the Polkit agent, Phone, Clip, Markup, Tasks), with
#   Acceptance in denial-look's src/contributed.rs, the slot
#   recompithecus/nutus leaves empty. The copy happens after unpacking, so
#   the Cargo lock is still read from the flake input (no import from
#   derivation). A source without the slot (one from before the theme
#   moved, which still carries it) gives DRV unchanged.
acceptance:
let
  slot = "libraries/denial-look/src/contributed.rs";
  # Newer Nutus tags ask for fields that Acceptance does not define yet. It
  # inherits the app's defaults for them. Where the tag takes the gutter for
  # each input, it gets the whole unit instead of the unit's touch part.
  themeFor =
    src:
    let
      theme = acceptance.lib.denialLookThemes;
      api = builtins.readFile "${src}/libraries/denial-look/src/theme.rs";
      contents = builtins.readFile theme;
      has = text: part: builtins.length (builtins.split part text) > 1;
      missing = builtins.filter (f: has api "    pub ${f.name}: ${f.type}," && !(has contents "${f.name}: ")) [
        {
          name = "picture_mark";
          type = "PictureMark";
        }
        {
          name = "components";
          type = "Components";
        }
        {
          name = "parts";
          type = "Parts";
        }
      ];
      fields = builtins.concatStringsSep "" (
        map (f: " ${f.name}: crate::theme::DENIAL.${f.name},") missing
      );
      gutter = has api "    pub gutter: Metric," && has contents "gutter: UNIT.touch,";
      # The other way round: fields Acceptance sets that this source has not. rustc
      # would say so only after the crates before it have compiled.
      unknown = builtins.filter (f: has contents "\n    ${f}: " && !(has api "    pub ${f}: ")) [
        "picture_mark"
        "components"
        "parts"
      ];
    in
    if unknown != [ ] then
      throw "Acceptance sets ${builtins.concatStringsSep ", " unknown}, which this denial-apps source lacks: merge nutus local/theme-look (components, parts) and local/file-chooser (picture_mark)"
    else if missing == [ ] && !gutter then
      theme
    else
      builtins.toFile "contributed.rs" (
        builtins.replaceStrings
          [
            "pub const THEME: Theme = Theme {"
            (if gutter then "gutter: UNIT.touch," else "\n\nno gutter to change\n\n")
          ]
          [
            "pub const THEME: Theme = Theme {${fields}"
            "gutter: UNIT,"
          ]
          contents
      );
in
{
  plugin = acceptance.lib.localPlugins.acceptance;

  package =
    pkgs:
    pkgs.runCommand "acceptance-theme" { } ''
      mkdir -p $out/share/denial/themes
      cp -r ${acceptance.lib.themePackages.design-language} $out/share/denial/themes/design-language
      test -s $out/share/denial/themes/design-language/theme.json
    '';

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

# Denial's Flutter shell (dart_shell) compiled ahead of time for aarch64 from
# a Denial source tree: lib/libapp.so and data/flutter_assets, laid out as the
# Arch package installs them under lib/denial/flutter.
#
# The compiler is upstream's release plugin build kit (shell-toolchain.nix):
# the same Flutter tool, gen_snapshot and patched SDK the Arch release shell
# and every plugin composition are built with, so the snapshot matches the
# Arch package's libflutter_engine.so. The flags are upstream's
# (tools/denial-pc build_bundle, nix/dart-shell.nix).
#
# Pub runs offline. Hosted packages come from the source's
# nix/dart_shell-pubspec-lock.json (Denial's JSON copy of
# dart_shell/pubspec.lock), each fetched by the content hash the lock
# records. The lock's one Git package, the denial_taskbar dev dependency,
# becomes a path dependency on denial-plugins-source, as upstream's
# nix/package.nix does.
#
# localPlugins are Denial plugins from this flake, compiled into the shell.
# Asama cannot apply a plugin composition at run time: package.nix marks
# this shell with the fork's source revision, and deniald turns away any
# composition built from the release kit. So each plugin joins dart_shell
# here instead, as Plugin Manager would: a path dependency on
# plugins/<name>, with its pubspec.lock entry, and its contributions passed
# to ReferenceDesktop in lib/main.dart. A plugin may use only hosted
# packages that dart_shell/pubspec.lock already holds, since Pub runs
# offline against that lock.
{
  lib,
  stdenvNoCC,
  fetchurl,
  runCommand,
  yq-go,
  jq,
  which,
  toolchain,
  denialSource,
  # denialwm/denial-plugins at the commit the lock names for denial_taskbar.
  taskbarSource,
  # [{ name; src; provides; quickTiles = [ "SomeTile()" ]; settingsPages; … }]:
  # the package name, its source, the contracts its pubspec provides, and
  # under each ReferenceDesktop argument (contracts below) the const
  # constructor calls of its providers, from package:<name>/<name>.dart.
  # simonwjackson/denial-plugins' lib.localPlugins gives this shape.
  localPlugins ? [ ],
}:
let
  pluginNames = map (plugin: plugin.name) localPlugins;
  root = toString denialSource;
  sdk = "${root}/packages/denial_flutter_sdk/lib";
  shade = "${root}/plugins/denial_desktop/lib/src/widgets/shade";
  has = text: file: builtins.pathExists file && lib.hasInfix text (builtins.readFile file);
  # The shade draws tiles of this kind: one of its files names it.
  shadeDraws =
    kind: lib.any (name: has kind "${shade}/${name}") (lib.attrNames (builtins.readDir shade));
  # What these plugins need from the fork's branches, in no Denial release.
  # An integration leaves a branch out when it conflicts, and the shell would
  # then fail to compile, or draw Power as a plain tile that does nothing.
  pluginNeeds = {
    "local/quick-tile-range" = {
      plugins = [ "power" ];
      met =
        has "abstract interface class ShellQuickTileRange" "${sdk}/dashboard.dart"
        && shadeDraws "ShellQuickTileRange";
    };
    "local/quick-tile-detail" = {
      plugins = [
        "builds"
        "tailscale"
      ];
      met =
        has "mixin ShellQuickTileDetail" "${sdk}/quick_tile_detail.dart"
        && shadeDraws "ShellQuickTileDetail";
    };
    "local/quick-tile-status" = {
      plugins = [ "builds" ];
      met = has "class QuickTileStatus" "${sdk}/dashboard.dart" && shadeDraws "state.status";
    };
    "local/quick-tile-tint" = {
      plugins = [ "builds" ];
      met = has "enum QuickTileTint" "${sdk}/dashboard.dart" && shadeDraws "state.tint";
    };
    "local/live-settings-page" = {
      plugins = [
        "builds"
        "tailscale"
      ];
      met = has "abstract interface class ShellLiveSettingsPage" "${sdk}/live_settings_page.dart";
    };
    "local/live-option-rows" = {
      plugins = [ "builds" ];
      met = has "class SettingsChoice" "${sdk}/src/settings/settings_live_rows.dart";
    };
    # Acceptance sets every token these add, so without them it does not compile.
    "local/theme-files" = {
      plugins = [ "acceptance" ];
      met =
        has "abstract final class ShellThemeFile" "${sdk}/src/theme/shell_theme_file.dart"
        && has "class ShellClosingTokens" "${sdk}/src/theme/shell_closing_tokens.dart"
        && has "class ShellRecentsTokens" "${sdk}/src/theme/shell_recents_tokens.dart";
    };
    "local/top-bar-line" = {
      plugins = [ "acceptance" ];
      met =
        has "class ShellTopBarTokens" "${sdk}/src/theme/shell_top_bar_tokens.dart"
        && has "final bool themeCorners;" "${sdk}/src/theme/shell_notification_tokens.dart";
    };
  };
  missingBranches = lib.attrNames (
    lib.filterAttrs (
      _: need: !need.met && lib.any (plugin: lib.elem plugin pluginNames) need.plugins
    ) pluginNeeds
  );
  lockJson = "${root}/nix/dart_shell-pubspec-lock.json";
  pubspecLock = lib.importJSON lockJson;
  packages = pubspecLock.packages;
  taskbar = packages.denial_taskbar;
  # Only what the shell and its path dependencies read, so a compositor or
  # documentation change in the source does not recompile the shell.
  included = [
    "dart_shell"
    "packages/denial_sdk"
    "packages/denial_flutter_sdk"
    "plugins"
    "protocol/generated/dart"
  ];
  source = builtins.path {
    name = "denial-shell-source";
    path = denialSource;
    filter =
      path: type:
      let
        relative = lib.removePrefix "${root}/" (toString path);
        within = prefix: relative == prefix || lib.hasPrefix "${prefix}/" relative;
        leadsTo = prefix: lib.hasPrefix "${relative}/" prefix;
      in
      !(builtins.elem (baseNameOf relative) [
        ".dart_tool"
        "build"
      ])
      && lib.any (prefix: within prefix || (type == "directory" && leadsTo prefix)) included;
  };
  hosted = lib.filterAttrs (_: package: package.source == "hosted") packages;
  # The ReferenceDesktop arguments a plugin can fill, each with the SDK
  # contract its providers implement, as pubspec.yaml names it (the table
  # of simonwjackson/denial-plugins nix/contracts.nix).
  contracts = {
    surfaces = "package:denial_flutter_sdk/surfaces.dart#ShellSurface";
    workAreas = "package:denial_flutter_sdk/surfaces.dart#ShellWorkArea";
    actions = "package:denial_flutter_sdk/actions.dart#ShellAction";
    launcherSources = "package:denial_flutter_sdk/launcher.dart#ShellLauncherSource";
    dashboardCards = "package:denial_flutter_sdk/dashboard.dart#ShellDashboardCard";
    quickTiles = "package:denial_flutter_sdk/dashboard.dart#ShellQuickTile";
    lockWidgets = "package:denial_flutter_sdk/lock_screen.dart#ShellLockWidget";
    # denialwm/denial main since 6e786221 (#474); not in a Denial release yet.
    statusMarks = "package:denial_flutter_sdk/status_bar.dart#ShellStatusMark";
    settingsPages = "package:denial_flutter_sdk/plugin_settings.dart#ShellSettingsPage";
    windowRules = "package:denial_flutter_sdk/window_rules.dart#ShellWindowRules";
    # The forks' theme layer (recompithecus/denial local/theme-layer); not
    # upstream yet. Acceptance (acceptance.nix) provides one.
    themes = "package:denial_flutter_sdk/themes.dart#ShellThemeContribution";
  };
  # Every plugin's calls for each argument, in localPlugins order.
  contributions = lib.filterAttrs (_: calls: calls != [ ]) (
    lib.mapAttrs (kind: _: lib.concatMap (plugin: plugin.${kind} or [ ]) localPlugins) contracts
  );
  # A plugin names only arguments of this table, and each contract its
  # pubspec provides comes with as many calls as it says.
  known =
    plugin:
    lib.all (attr: contracts ? ${attr}) (
      lib.attrNames (
        removeAttrs plugin [
          "name"
          "src"
          "provides"
        ]
      )
    );
  provided =
    plugin:
    lib.all (
      provide:
      lib.any (
        kind: contracts.${kind} == provide.contract && lib.length (plugin.${kind} or [ ]) == provide.count
      ) (lib.attrNames contracts)
    ) (plugin.provides or [ ]);
  # The calls join the argument's list when main.dart has one, else a new
  # argument. Fails when upstream's main.dart changes shape: then compose
  # by hand.
  addContributions =
    kind: calls:
    let
      joined = lib.concatStringsSep ", " calls;
    in
    assert lib.assertMsg (
      builtins.match "[A-Za-z0-9_.(), ]*" joined != null
    ) "localPlugins: ${kind} must be const constructor calls: ${joined}";
    ''
      if grep -qF '${kind}: [' dart_shell/lib/main.dart; then
        sed -i -E 's/(${kind}: \[[^]]*)\]/\1, ${joined}]/' dart_shell/lib/main.dart
      else
        substituteInPlace dart_shell/lib/main.dart --replace-fail \
          'petShadows: ContactShadows(),' \
          'petShadows: ContactShadows(), ${kind}: [${joined}],'
      fi
      grep -qF '${joined}]' dart_shell/lib/main.dart
    '';
  addLocalPlugin = plugin: ''
    cp -R ${plugin.src} plugins/${plugin.name}
    chmod -R u+w plugins/${plugin.name}
    yq -i '.dependencies.${plugin.name} = {"path": "../plugins/${plugin.name}"}' \
      dart_shell/pubspec.yaml
    yq -i '.packages.${plugin.name} = {"dependency": "direct main",
      "description": {"path": "../plugins/${plugin.name}", "relative": true},
      "source": "path", "version": "0.0.0"}' \
      dart_shell/pubspec.lock
    sed -i "1i import 'package:${plugin.name}/${plugin.name}.dart';" \
      dart_shell/lib/main.dart
  '';
  # Each plugin's library is in the snapshot.
  checkLocalPlugin = plugin: ''
    grep -qaF "package:${plugin.name}/${plugin.name}.dart" "$out/lib/libapp.so"
  '';
  # An exception to AGENTS.md's "take external sources as flake inputs, do
  # not use fetchurl", agreed in review (2026-12-02): each package's version
  # and hash come from the lock file inside the Denial source, so they move
  # with the denial-source input, which is that rule's intent. One flake
  # input per package (79 at v0.6.12) would duplicate the lock.
  archive =
    name: package:
    assert lib.assertMsg (
      package.description.url == "https://pub.dev"
    ) "${name}: only pub.dev packages are supported";
    fetchurl {
      name = "pub-${name}-${package.version}.tar.gz";
      url = "https://pub.dev/packages/${package.description.name}/versions/${package.version}.tar.gz";
      sha256 = package.description.sha256;
    };
  # A Pub cache with every locked hosted package, and the content hash Pub
  # checks it against.
  pubCache = runCommand "denial-shell-pub-cache" { } (
    ''
      mkdir -p "$out/hosted/pub.dev" "$out/hosted-hashes/pub.dev"
    ''
    + lib.concatStrings (
      lib.mapAttrsToList (name: package: ''
        mkdir "$out/hosted/pub.dev/${name}-${package.version}"
        tar -xzf ${archive name package} -C "$out/hosted/pub.dev/${name}-${package.version}"
        printf '%s' ${package.description.sha256} \
          >"$out/hosted-hashes/pub.dev/${name}-${package.version}.sha256"
      '') hosted
    )
  );
  # The shell's source with its plugins: the taskbar as the dev dependency
  # the lock names, and localPlugins composed into main.dart.
  patchSource =
    ''
      cp -R ${taskbarSource}/${taskbar.description.path} plugins/denial_taskbar
      chmod -R u+w plugins/denial_taskbar
      yq -i '.dev_dependencies.denial_taskbar = {"path": "../plugins/denial_taskbar"}' \
        dart_shell/pubspec.yaml
      yq -i '.packages.denial_taskbar.source = "path" |
        .packages.denial_taskbar.description = {"path": "../plugins/denial_taskbar", "relative": true}' \
        dart_shell/pubspec.lock
    ''
    + lib.concatMapStrings addLocalPlugin localPlugins
    + lib.concatStrings (lib.mapAttrsToList addContributions contributions);
in
assert lib.assertMsg (pubspecLock.source_sha256 == builtins.hashFile "sha256" "${root}/dart_shell/pubspec.lock") ''
  dart_shell/pubspec.lock changed without nix/dart_shell-pubspec-lock.json;
  run `tools/denial-nix refresh-pub-locks` in the Denial source.
'';
assert lib.assertMsg (
  lib.all (package: builtins.elem package.source [ "hosted" "path" "sdk" ]) (
    lib.attrValues (removeAttrs packages [ "denial_taskbar" ])
  )
) "dart_shell/pubspec.lock has a Git package other than denial_taskbar";
assert lib.assertMsg (lib.all (plugin: !(packages ? ${plugin.name})) localPlugins
) "a local plugin's name is already a package in dart_shell/pubspec.lock";
assert lib.assertMsg (lib.all known localPlugins
) "a local plugin names a ReferenceDesktop argument shell.nix does not know";
assert lib.assertMsg (lib.all provided localPlugins
) "a local plugin's provides do not match its calls (each contract, its count)";
assert lib.assertMsg (
  taskbar.source == "git" && (taskbarSource.rev or taskbar.description.resolved-ref) == taskbar.description.resolved-ref
) "denial-plugins-source must be the commit dart_shell/pubspec.lock names for denial_taskbar";
assert lib.assertMsg (missingBranches == [ ]) ''
  the Denial source lacks ${toString missingBranches}, which this shell's plugins need;
  take an integration of recompithecus/denial that includes them.
'';
stdenvNoCC.mkDerivation {
  pname = "denial-shell";
  version = denialSource.shortRev or "source";
  src = source;
  # The Flutter tool runs which on start.
  nativeBuildInputs = [
    yq-go
    which
  ];
  dontConfigure = true;
  dontStrip = true;
  dontPatchELF = true;
  postPatch = patchSource;
  buildPhase = ''
    runHook preBuild
    export HOME="$TMPDIR/home"
    mkdir -p "$HOME"
    export FLUTTER_SUPPRESS_ANALYTICS=true DART_SUPPRESS_ANALYTICS=true
    # The Flutter tool writes its lock and stamps beside itself.
    cp -R ${toolchain}/kit "$TMPDIR/kit"
    chmod -R u+w "$TMPDIR/kit"
    # The copy's Dart links, as the plugin manager makes them after copying.
    ln -sfn ${toolchain}/dart-sdk "$TMPDIR/kit/flutter/bin/cache/dart-sdk"
    ln -sfn ${toolchain}/dart-sdk "$TMPDIR/kit/engine/out/denial_linux_arm64_release/dart-sdk"
    flutter="$TMPDIR/kit/flutter/bin/flutter"
    export PUB_CACHE="$TMPDIR/pub-cache"
    cp -R ${pubCache} "$PUB_CACHE"
    chmod -R u+w "$PUB_CACHE"

    cd dart_shell
    "$flutter" --suppress-analytics pub get --offline --enforce-lockfile
    "$flutter" --suppress-analytics assemble \
      --resource-pool-size="$NIX_BUILD_CORES" \
      --output="$TMPDIR/assembly" \
      -dTargetFile=lib/main.dart \
      -dBuildMode=release \
      -dTargetPlatform=linux-arm64 \
      -dDartObfuscation=false \
      -dTrackWidgetCreation=true \
      -dTreeShakeIcons=true \
      release_bundle_linux-arm64_assets
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    install -Dm755 "$TMPDIR/assembly/lib/libapp.so" "$out/lib/libapp.so"
    mkdir -p "$out/data"
    cp -R "$TMPDIR/assembly/flutter_assets" "$out/data/flutter_assets"
    runHook postInstall
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    test -f "$out/data/flutter_assets/AssetManifest.bin"
    test ! -e "$out/data/flutter_assets/kernel_blob.bin"
    # The snapshot names its VM: the engine's gen_snapshot hash, product
    # mode, arm64.
    grep -qaF "product no-asan" "$out/lib/libapp.so"
    grep -qaF " arm64 linux " "$out/lib/libapp.so"
    grep -qaF "package:denial_dart_shell/main.dart" "$out/lib/libapp.so"
    ${lib.concatMapStrings checkLocalPlugin localPlugins}
    runHook postInstallCheck
  '';
  passthru = {
    inherit
      pluginNames
      toolchain
      pubCache
      source
      ;
  };
  meta = {
    description = "Denial's Flutter shell, AOT-compiled for aarch64 with the release plugin build kit";
    homepage = "https://github.com/denialwm/denial";
    license = lib.licenses.gpl3Plus;
    platforms = [ "aarch64-linux" ];
  };
}

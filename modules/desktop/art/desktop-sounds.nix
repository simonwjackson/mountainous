# Original sound assets and the semantic playback contract. No real audio in tests.
{ inputs, ... }:
{
  # Assets, not the Quickshell sound player. Mobile sessions can consume
  # the same banks and Qt Quick kit without starting Quickshell.
  nixos.modules.desktop-shared = {
    system.build.desktopSoundBanks = ../shell/quickshell/themes;
    system.build.hensouKit = inputs.hensou.packages.x86_64-linux.hensou-qml;
  };
  nixos.modules.desktop = { pkgs, ... }: {
    systemd.user.services.quickshell.environment.QML_IMPORT_PATH =
      "${pkgs.qt6.qtmultimedia}/lib/qt-6/qml";
  };
  perSystem = { pkgs, config, ... }: {
    checks.desktop-sounds =
      pkgs.runCommand "desktop-sounds"
        {
          nativeBuildInputs = [
            pkgs.nodejs
            pkgs.python3
            pkgs.qt6.qtdeclarative
            pkgs.quickshell
            pkgs.labwc
            pkgs.grim
            pkgs.wlr-randr
            pkgs.pulseaudio
          ];
          QUICKSHELL = "${pkgs.quickshell}/bin/qs";
          LABWC = "${pkgs.labwc}/bin/labwc";
          FONTCONFIG_FILE = pkgs.makeFontsConf {
            fontDirectories = [
              config.packages.chicagoflf
              config.packages.w95fa-grid
            ];
          };
          QML2_IMPORT_PATH = "${
            inputs.hensou.packages.${pkgs.stdenv.hostPlatform.system}.hensou-qml
          }/lib/qt-6/qml:${pkgs.qt6.qtwebsockets}/lib/qt-6/qml";
          QML = "${pkgs.qt6.qtdeclarative}/bin/qml";
          QML_IMPORT_PATH = "${pkgs.qt6.qtdeclarative}/lib/qt-6/qml:${pkgs.qt6.qtmultimedia}/lib/qt-6/qml";
        }
        ''
          export HOME="$TMPDIR/home" XDG_CACHE_HOME="$TMPDIR/cache"
          mkdir -p "$HOME" "$out"
          export EVIDENCE_DIR="$out"
          bash ${../shell/quickshell/notification-schema-js.sh} ${../../monitoring/notifications/_packages/notify-sync/schema/ui-socket.v1.json} > notification-schema.js
          node ${../shell/quickshell/theme-dev/sound-picker.test.js} ${../shell/quickshell} ${config.packages.desktop-theme}/bin/desktop-theme "$PWD/notification-schema.js"
          node ${../shell/quickshell/theme-dev/sound-bank.test.js} ${../shell/quickshell}
          node ${../shell/quickshell/theme-dev/sounds.test.js} ${../shell/quickshell}
          node ${../shell/quickshell/MenuState.test.js} ${../shell/quickshell/MenuState.qml}
          python3 ${./desktop-sounds/generate.py} generated
          diff -r generated/platinum/sounds ${../shell/quickshell/themes/platinum/sounds}
          diff -r generated/memphis/sounds ${../shell/quickshell/themes/memphis/sounds}
          qmllint -I ${pkgs.qt6.qtdeclarative}/lib/qt-6/qml -I ${pkgs.qt6.qtmultimedia}/lib/qt-6/qml ${../shell/quickshell}/ThemeSoundPlayer.qml ${../shell/quickshell}/ThemeSoundBank.qml
          touch $out/passed
        '';
  };
}

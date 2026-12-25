# Maps and turn-by-turn driving directions on a Linux phone: the `maps` layer.
# Asama takes it (modules/hosts/asama.nix).
#
#   - Wayfare: maps, search and turn-by-turn guidance on the phone alone. It
#     starts its own Valhalla with the roads of its Colorado pack, so it needs
#     no network and no fleet server.
#   - Pure Maps (github.com/rinigus/pure-maps): the map, place search, routes
#     and spoken turn-by-turn guidance. It reads the position from GeoClue
#     through Qt Positioning.
#   - OSM Scout Server (github.com/rinigus/osmscout-server): tiles, search and
#     Valhalla routing on the phone itself, from regions downloaded in its own
#     app, so guidance works with no signal. A user socket on 127.0.0.1:8553
#     starts it when Pure Maps first asks.
#
# Pure Maps starts in its "offline" profile, where OSM Scout Server provides
# everything. Its "online" and "mixed" profiles route with Unzen's Valhalla
# (modules/navigation/valhalla.nix) through the router `unzen`, made here from Pure
# Maps' Stadia Maps router: Stadia Maps serves the Valhalla API, so only the
# URL changes. Valhalla answers on the tailnet only, so that router needs the
# phone on the tailnet. The substitutions fail the build when Pure Maps
# changes the lines they edit.
#
# nixpkgs builds Pure Maps' qtcontrols flavour. Its Kirigami flavour, the one
# made for phones, needs Qt 5 Kirigami, which this nixpkgs no longer has.
{ inputs, self, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      # Every tailnet name any fleet host serves.
      fleetNames = lib.concatLists (
        lib.mapAttrsToList (
          _: system: lib.attrNames (system.config.mountainous.tailnetNames or { })
        ) self.nixosConfigurations
      );
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system:
          let
            cfg = system.config.mountainous.features.maps or null;
            want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
            app = inputs.wayfare.packages.${system.pkgs.stdenv.hostPlatform.system}.default;
            name = builtins.match "https://([a-z0-9-]+)\\.[a-z0-9.-]+" cfg.valhallaUrl;
          in
          lib.optionals (cfg != null) (
            want (lib.any (p: p.outPath == app.outPath) system.config.environment.systemPackages) "Wayfare is missing from the system profile"
            ++ want (!(system.config.environment.sessionVariables ? MAPS_VALHALLA_URL)) "Wayfare must not depend on a server: it brings its own router"
            ++ want (name != null) "valhallaUrl is not an exact https origin"
            ++ want (name != null && lib.elem (lib.head name) fleetNames) "no fleet host serves the tailnet name in valhallaUrl"
          )
        ) self.nixosConfigurations
      );
    in
    {
      checks.maps =
        if problems == [ ] then
          pkgs.runCommand "maps" { } "touch $out"
        else
          throw "maps:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.maps =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.features.maps;
      osmscoutPort = 8553;

      unzenRouter = builtins.toJSON {
        attribution = {
          "Valhalla" = "https://github.com/valhalla/valhalla";
          "© OpenStreetMap" = "https://www.openstreetmap.org/copyright";
        };
        _description = "Routing by Valhalla on Unzen, over the tailnet";
        _modes = [
          "car"
          "bicycle"
          "foot"
        ];
        name = "Unzen (Valhalla)";
        source = cfg.valhallaUrl;
        profiles = [
          "mixed"
          "online"
        ];
      };

      # Upstream commit 3cd99385 ("Add support for Valhalla 3.6 and 3.8"):
      # the configuration templates for those versions, and the file that
      # picks one. Without them the server reads 3.4's template and aborts
      # at start ("No such node (loki.service_defaults.mvt_min_zoom_road_class)").
      osmscout-server = pkgs.osmscout-server.overrideAttrs (old: {
        postPatch = (old.postPatch or "") + ''
          cp ${upstream}/data/valhalla.json-3.6.3 ${upstream}/data/valhalla.json-3.8.3 data/
          cp ${upstream}/server/src/valhallamaster.cpp server/src/
        '';
        # The map manager runs bunzip2 and tar by name (filedownloader.cpp,
        # mapmanagerfeature_packtaskworker.cpp). A user unit's PATH has
        # neither, so every download failed.
        qtWrapperArgs = (old.qtWrapperArgs or [ ]) ++ [
          "--prefix"
          "PATH"
          ":"
          (lib.makeBinPath [
            pkgs.bzip2
            pkgs.gnutar
          ])
        ];
      });
      upstream = inputs.osmscout-server-valhalla38;

      pure-maps = pkgs.pure-maps.overrideAttrs (old: {
        # Qt Wayland, so the map draws as a native Wayland client. The QML
        # imports nixpkgs leaves out: without QtGraphicalEffects the window
        # stays blank; QtMultimedia plays the voice prompts; QtQuick.Dialogs
        # comes from qtquickcontrols.
        buildInputs = old.buildInputs ++ [
          pkgs.libsForQt5.qtwayland
          pkgs.libsForQt5.qtgraphicaleffects
          pkgs.libsForQt5.qtmultimedia
          pkgs.libsForQt5.qtquickcontrols
        ];
        postPatch = (old.postPatch or "") + ''
          cp routers/stadiamaps.py routers/unzen.py
          substituteInPlace routers/unzen.py \
            --replace-fail 'Routing using Valhalla at Stadia Maps.' 'Routing using the fleet Valhalla on Unzen.' \
            --replace-fail 'URL = "https://api.stadiamaps.com/route/v1?api_key=" + poor.key.get("STADIAMAPS_KEY")' \
                           'URL = "${cfg.valhallaUrl}/route"' \
            --replace-fail 'URL_OPT = "https://api.stadiamaps.com/optimized_route/v1?api_key=" + poor.key.get("STADIAMAPS_KEY")' \
                           'URL_OPT = "${cfg.valhallaUrl}/optimized_route"' \
            --replace-fail 'poor.conf.routers.stadiamaps' 'poor.conf.routers.unzen'
          cp routers/stadiamaps_settings.qml routers/unzen_settings.qml
          substituteInPlace routers/unzen_settings.qml \
            --replace-fail 'router: "stadiamaps"' 'router: "unzen"'
          cp ${pkgs.writeText "unzen.json" unzenRouter} routers/unzen.json
        '';
        # First start: everything from OSM Scout Server; online routes from Unzen.
        cmakeFlags = old.cmakeFlags ++ [
          "-DDEFAULT_PROFILE=offline"
          "-DDEFAULT_ROUTER=unzen"
        ];
        qtWrapperArgs = (old.qtWrapperArgs or [ ]) ++ [
          "--set-default"
          "QT_QPA_PLATFORM"
          "wayland;xcb"
          # The voice: Pure Maps runs the first TTS engine it finds on PATH.
          "--prefix"
          "PATH"
          ":"
          (lib.makeBinPath [ pkgs.mimic ])
          # QtMultimedia plays the prompts' WAV files through GStreamer. The
          # system path replaces GStreamer's own, so it names the core
          # elements too.
          "--prefix"
          "GST_PLUGIN_SYSTEM_PATH_1_0"
          ":"
          (lib.makeSearchPathOutput "lib" "lib/gstreamer-1.0" [
            pkgs.gst_all_1.gstreamer
            pkgs.gst_all_1.gst-plugins-base
            pkgs.gst_all_1.gst-plugins-good
          ])
        ];
      });
    in
    {
      options.mountainous.features.maps = {
        valhallaUrl = lib.mkOption {
          type = lib.types.str;
          default = "https://valhalla.hummingbird-lake.ts.net";
          description = "Origin of the fleet Valhalla used by Pure Maps, without a trailing slash.";
        };
        package = lib.mkOption {
          type = lib.types.package;
          readOnly = true;
          default = pure-maps;
          description = "Pure Maps with the `unzen` router.";
        };
      };

      config = {
        environment.systemPackages = [
          inputs.wayfare.packages.${pkgs.stdenv.hostPlatform.system}.default
          cfg.package
          osmscout-server
        ];

        # The socket OSM Scout Server's own settings would write to
        # ~/.config/systemd/user, declared here instead. Leave its "automatic
        # activation" setting off, or it writes a second copy.
        # Only simon's manager listens: every user manager reads
        # /etc/systemd/user, and Korri's lingering korri manager starts first
        # and took 127.0.0.1:8553, so simon's socket failed.
        systemd.user.sockets.osmscout-server = {
          description = "OSM Scout Server socket";
          unitConfig.ConditionUser = "simon";
          wantedBy = [ "sockets.target" ];
          listenStreams = [ "127.0.0.1:${toString osmscoutPort}" ];
          socketConfig = {
            TriggerLimitIntervalSec = "60s";
            # One start in 60 s left the socket down for good after a second one.
            TriggerLimitBurst = 5;
          };
        };
        systemd.user.services.osmscout-server = {
          description = "OSM Scout Server";
          unitConfig.ConditionUser = "simon";
          serviceConfig.ExecStart = "${osmscout-server}/bin/osmscout-server --systemd --quiet";
        };
      };
    };
}

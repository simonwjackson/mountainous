# The Matrix router: one loopback front for the Matrix tailnet name, so a
# bridge's provisioning API shares the homeserver's URL.
#
#   https://matrix.<tailnet>/_sennit/bridges/<name>/...  that bridge's /_matrix/provision/...
#   https://matrix.<tailnet>/_<app>/...                  that app's own program, path unchanged
#   https://matrix.<tailnet>/_matrix/client/v1/media/download/...  with a Range:
#                                                        what sends the rest of a file
#   https://matrix.<tailnet>/...                         Synapse
#
# A tailnet name has one backend, so the name points at this router (Caddy,
# 127.0.0.1 only), not at Synapse. Each bridge adds one entry to
# mountainous.features.matrix.bridges: its route here and its key in
# `com.bostrot.sennit.bridges` of /.well-known/matrix/client, which is how
# the Sennit client finds the provisioning API and signs in with no URL typed.
# The key is the bridge's network id as Sennit reads it (gvoice, telegram,
# whatsapp...); Sennit adds /v3/... to the URL and sends the user's Matrix
# token, which the bridge checks with Synapse (provisioning.allow_matrix_auth).
#
# A bridge whose provisioning is null (a legacy, pre-bridgev2 bridge such as
# mautrix-discord: its API is /v1 and takes no Matrix token) has neither: the
# router sends its path to Synapse, and Sennit signs in through its bot.
#
# A program that serves a client next to the homeserver, such as
# modules/matrix/whomever-proxy.nix, adds itself to mountainous.features.matrix.apps.
{ self, ... }:
let
  tailnet = "hummingbird-lake.ts.net";
  wellKnownKey = "com.bostrot.sennit.bridges";
  prefix = name: "/_sennit/bridges/${name}";
  # The bridges with a provisioning API to publish.
  published =
    bridges:
    builtins.removeAttrs bridges (
      builtins.filter (name: bridges.${name}.provisioning == null) (builtins.attrNames bridges)
    );

  # The Caddyfile, from the Synapse URL, the router port and the bridges.
  caddyfile =
    {
      lib,
      port,
      synapse,
      bridges,
      apps,
      rest,
    }:
    let
      app = name: backend: ''
        	handle /_${name}/* {
        		reverse_proxy ${lib.removePrefix "http://" backend}
        	}
      '';
      route = name: bridge: ''
        	handle_path ${prefix name}/* {
        		rewrite * /_matrix/provision{uri}
        		reverse_proxy ${lib.removePrefix "http://" bridge.provisioning}
        	}
      '';
      # Synapse stays behind it: without that program a download starts over.
      # A program that hangs has 20 s for the head of its answer; the phone gives
      # up after 30 s. Then Synapse gets the one second try.
      parts = lib.optionalString (rest != null) ''
        	@rest {
        		path /_matrix/client/v1/media/download/*
        		header Range *
        	}
        	handle @rest {
        		reverse_proxy ${lib.removePrefix "http://" rest} ${lib.removePrefix "http://" synapse} {
        			lb_policy first
        			lb_retries 1
        			fail_duration 10s
        			transport http {
        				response_header_timeout 20s
        			}
        		}
        	}
      '';
    in
    ''
      {
      	admin off
      	auto_https off
      	persist_config off
      	servers {
      		trusted_proxies static 127.0.0.1/32 ::1/128
      	}
      }

      http://:${toString port} {
      	bind 127.0.0.1
      ${lib.concatStrings (lib.mapAttrsToList route bridges)}${lib.concatStrings (lib.mapAttrsToList app apps)}${parts}	handle {
      		reverse_proxy ${lib.removePrefix "http://" synapse}
      	}
      }
    '';
in
{
  # Runs each Matrix host's own router in the build sandbox, in front of two
  # stand-in backends on the real ports, and asks it where a request goes.
  perSystem =
    { pkgs, lib, ... }:
    let
      hosts = lib.filterAttrs (
        _: system: system.config.services.matrix-synapse.enable
      ) self.nixosConfigurations;
      port = url: lib.toInt (lib.last (lib.splitString ":" url));
      test =
        host: system:
        let
          c = system.config;
          cfg = c.mountainous.features.matrix;
          synapse = "http://127.0.0.1:${toString cfg.port}";
          bridges = published cfg.bridges;
          file = pkgs.writeText "${host}-Caddyfile" (caddyfile {
            inherit lib synapse bridges;
            inherit (cfg) apps rest;
            port = cfg.routerPort;
          });
          router = "http://127.0.0.1:${toString cfg.routerPort}";
          expectWith = header: path: want: ''
            got=$(curl -fsS -m 28 -H '${header}' '${router}${path}') || true
            [ "$got" = '${want}' ] || { echo "${host}: ${path} (${header}) reached '$got', want '${want}'"; exit 1; }
          '';
          expect = expectWith "Accept: */*";
          # The rest of a file: only with a Range, and Synapse when nobody else is there.
          file1 = "/_matrix/client/v1/media/download/x/y";
          sender = lib.findFirst (name: cfg.apps.${name} == cfg.rest) null (lib.attrNames cfg.apps);
          restCases = lib.optionalString (sender != null) ''
            ${expect file1 "synapse ${file1}"}
            ${expectWith "Range: bytes=5-" file1 "${sender} ${file1}"}
            ${expectWith "Range: bytes=5-" "/_matrix/client/versions" "synapse /_matrix/client/versions"}
            # It hangs: it takes the connection and says nothing. Synapse answers
            # before the phone gives up, and at once when no Range is asked for.
            kill -STOP $pid_${sender}
            ${expectWith "Range: bytes=5-" file1 "synapse ${file1}"}
            SECONDS=0
            ${expect file1 "synapse ${file1}"}
            [ $SECONDS -lt 5 ] || { echo "${host}: a program that hangs held up normal media"; exit 1; }
            # It is back, and gets them again once fail_duration is over.
            kill -CONT $pid_${sender}
            sleep 11
            ${expectWith "Range: bytes=5-" file1 "${sender} ${file1}"}
            # It is gone.
            kill $pid_${sender}
            wait $pid_${sender} 2>/dev/null || true
            ${expectWith "Range: bytes=5-" file1 "synapse ${file1}"}
          '';
          # Sennit starts from the client well-known, as evaluated for the
          # host: each listed URL, on this router, reaches that bridge.
          base = "https://${cfg.tailnetName}.${tailnet}";
          wellKnown =
            c.services.matrix-synapse.settings.extra_well_known_client_content.${wellKnownKey} or { };
          listed = lib.attrNames wellKnown;
          routed = lib.attrNames bridges;
          path =
            name: url:
            if lib.hasPrefix base url then
              lib.removePrefix base url
            else
              throw "matrix-router: ${host} lists ${name} in the well-known at ${url}, not under ${base}";
          bridgeCases =
            if listed != routed then
              throw "matrix-router: ${host}'s well-known lists [${toString listed}] but the router serves [${toString routed}]"
            else
              lib.concatStrings (
                lib.mapAttrsToList (name: url: ''
                  ${expect "${path name url}/v3/whoami?user_id=%40simon%3Ax" "${name} /_matrix/provision/v3/whoami?user_id=%40simon%3Ax"}
                  ${expect "${path name url}/v3/login/flows" "${name} /_matrix/provision/v3/login/flows"}
                '') wellKnown
              )
              # A bridge with no provisioning to publish is not routed.
              + lib.concatMapStrings (name: ''
                ${expect "${prefix name}/v1/ping" "synapse ${prefix name}/v1/ping"}
              '') (lib.attrNames (removeAttrs cfg.bridges routed));
          appCases = lib.concatMapStrings (name: ''
            ${expect "/_${name}/v1/x?y=z" "${name} /_${name}/v1/x?y=z"}
          '') (lib.attrNames cfg.apps);
          backends = lib.concatStrings (
            lib.mapAttrsToList (name: bridge: ''
              python3 ${echo} ${name} ${toString (port bridge.provisioning)} &
            '') bridges
            ++ lib.mapAttrsToList (name: backend: ''
              python3 ${echo} ${name} ${toString (port backend)} &
              pid_${name}=$!
            '') cfg.apps
          );
        in
        ''
          caddy validate --adapter caddyfile --config ${file}
          python3 ${echo} synapse ${toString cfg.port} &
          ${backends}
          HOME=$TMPDIR caddy run --adapter caddyfile --config ${file} &
          for _ in $(seq 100); do
            curl -fsS -o /dev/null ${router}/ready 2>/dev/null && break
            sleep 0.1
          done
          ${expect "/_matrix/client/versions" "synapse /_matrix/client/versions"}
          ${expect "/.well-known/matrix/client" "synapse /.well-known/matrix/client"}
          ${expect "/_sennit/bridges/nothing/v3/whoami" "synapse /_sennit/bridges/nothing/v3/whoami"}
          ${bridgeCases}
          ${appCases}
          ${restCases}
          kill $(jobs -p)
          wait 2>/dev/null || true
        '';
      # Answers every request with its own name and the path it was asked for.
      echo = pkgs.writeText "echo.py" ''
        import sys
        from http.server import BaseHTTPRequestHandler, HTTPServer

        name, port = sys.argv[1], int(sys.argv[2])

        class H(BaseHTTPRequestHandler):
            def do_GET(self):
                body = f"{name} {self.path}".encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *a):
                pass

        HTTPServer(("127.0.0.1", port), H).serve_forever()
      '';
    in
    {
      checks.matrix-router =
        pkgs.runCommand "matrix-router"
          {
            nativeBuildInputs = [
              pkgs.caddy
              pkgs.curl
              pkgs.python3
            ];
          }
          ''
            ${lib.concatStrings (lib.mapAttrsToList test hosts)}
            touch $out
          '';
    };

  nixos.modules.matrix =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.features.matrix;
      base = "https://${cfg.tailnetName}.${tailnet}";
      router = "http://127.0.0.1:${toString cfg.routerPort}";
      bridges = published cfg.bridges;
      file = pkgs.writeText "matrix-router-Caddyfile" (caddyfile {
        inherit lib bridges;
        inherit (cfg) apps rest;
        synapse = "http://127.0.0.1:${toString cfg.port}";
        port = cfg.routerPort;
      });
    in
    {
      options.mountainous.features.matrix = {
        routerPort = lib.mkOption {
          type = lib.types.port;
          default = 8009;
          description = "Loopback port of the router that the Matrix tailnet name points at.";
        };
        rest = lib.mkOption {
          default = null;
          example = "http://127.0.0.1:8010";
          description = "Program that sends the rest of a file of Synapse, for a download that stopped. It gets the requests for media with a Range.";
          type = lib.types.nullOr (lib.types.strMatching "http://127\\.0\\.0\\.1:[0-9]+");
        };
        apps = lib.mkOption {
          default = { };
          example.whomever = "http://127.0.0.1:8010";
          description = "Programs that serve a client under the homeserver's URL: https://<matrix>/_<name>/ goes to this loopback address, path unchanged.";
          type = lib.types.attrsOf (lib.types.strMatching "http://127\\.0\\.0\\.1:[0-9]+");
        };
        bridges = lib.mkOption {
          default = { };
          description = ''
            Bridges whose provisioning API the router serves at
            https://<matrix>/_sennit/bridges/<name>/ and the client
            well-known lists under com.bostrot.sennit.bridges. The name is
            the network id Sennit reads (gvoice, telegram, whatsapp...).
            A bridge with provisioning = null is in neither.
          '';
          type = lib.types.attrsOf (
            lib.types.submodule {
              options.provisioning = lib.mkOption {
                type = lib.types.nullOr (lib.types.strMatching "http://127\\.0\\.0\\.1:[0-9]+");
                example = "http://127.0.0.1:29338";
                description = "Loopback address of the bridge's HTTP listener, which serves /_matrix/provision; null for a bridge Sennit reaches only through its bot.";
              };
              # For modules/matrix/matrix-bridge-watch.nix; the router does not use them.
              options.title = lib.mkOption {
                type = lib.types.str;
                example = "Google Voice";
                description = "The network's name for people.";
              };
              options.listener = lib.mkOption {
                type = lib.types.strMatching "http://127\\.0\\.0\\.1:[0-9]+";
                example = "http://127.0.0.1:29334";
                description = "Loopback address of the bridge's HTTP listener, also when it is not published.";
              };
            }
          );
        };
      };

      config = {
        services.matrix-synapse.settings.extra_well_known_client_content = lib.mkIf (bridges != { }) {
          ${wellKnownKey} = lib.mapAttrs (name: _: "${base}${prefix name}") bridges;
        };

        systemd.services.matrix-router = {
          description = "Matrix router: Synapse and the bridges' provisioning APIs on one URL";
          wantedBy = [ "multi-user.target" ];
          after = [ "network.target" ];
          restartTriggers = [ file ];
          environment = {
            HOME = "/run/matrix-router";
            XDG_CONFIG_HOME = "/run/matrix-router";
            XDG_DATA_HOME = "/run/matrix-router";
          };
          serviceConfig = {
            ExecStart = "${lib.getExe pkgs.caddy} run --adapter caddyfile --config ${file}";
            DynamicUser = true;
            RuntimeDirectory = "matrix-router";
            Restart = "on-failure";
            RestartSec = "5s";
            # OpenClaw comes first on Yari, as for Synapse.
            CPUWeight = lib.mkDefault 50;
            IOWeight = lib.mkDefault 50;
            MemoryHigh = lib.mkDefault "192M";
            MemoryMax = lib.mkDefault "256M";
            CapabilityBoundingSet = "";
            NoNewPrivileges = true;
            PrivateDevices = true;
            PrivateTmp = true;
            ProtectHome = true;
            ProtectSystem = "strict";
            ProtectKernelTunables = true;
            ProtectKernelModules = true;
            ProtectControlGroups = true;
            RestrictAddressFamilies = [
              "AF_INET"
              "AF_INET6"
              "AF_UNIX"
            ];
            SystemCallArchitectures = "native";
          };
        };

        mountainous.tailnetNames.${cfg.tailnetName} = {
          description = "Matrix client API tailnet proxy";
          backend = router;
          after = [
            "matrix-router.service"
            "matrix-synapse.service"
          ];
        };
      };
    };
}

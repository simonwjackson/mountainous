# Desktop read-only Beszel data access. Quickshell never receives the token,
# only its runtime path; the helper owns authentication and transport.
let
  beszelStatus =
    pkgs:
    pkgs.writeShellApplication {
      name = "beszel-status";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.curl
        pkgs.jq
      ];
      text = builtins.readFile ../../desktop/shell/quickshell/beszel-status.sh;
    };
in
{
  perSystem =
    { pkgs, ... }:
    {
      checks.beszel-model = pkgs.runCommand "beszel-model" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
        node ${../../desktop/shell/quickshell/beszel-model.test.js} ${../../desktop/shell/quickshell/beszel-model.js}
        touch $out
      '';
      # The Fleet view's layout levels and the glance space's layout, zoom
      # motion and widget registry, from the same files QML loads.
      checks.fleet-glance-model = pkgs.runCommand "fleet-glance-model" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
        node ${../../desktop/shell/quickshell/fleet-plan.test.js} ${../../desktop/shell/quickshell/fleet-plan.js}
        node ${../../desktop/shell/quickshell/glance-plan.test.js} ${../../desktop/shell/quickshell/glance-plan.js} ${../../desktop/shell/quickshell/glance-registry.js}
        touch $out
      '';
      checks.beszel-status =
        pkgs.runCommand "beszel-status-test"
          {
            nativeBuildInputs = [
              pkgs.nodejs
              pkgs.bash
              pkgs.jq
              (beszelStatus pkgs)
            ];
          }
          ''
            node ${../../desktop/shell/quickshell/beszel-status.test.js} ${../../desktop/shell/quickshell/beszel-status.sh}
            test "$(BESZEL_MCP_TOKEN_FILE="$TMPDIR/missing-token" beszel-status)" = unavailable
            touch $out
          '';
    };

  nixos.modules.desktop =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      tokenFile = ../../../secrets/desktop + "/${config.networking.hostName}.yaml";
      hasToken = builtins.pathExists tokenFile;
    in
    {
      environment.systemPackages = [ (beszelStatus pkgs) ];
      sops.secrets = lib.optionalAttrs hasToken {
        beszel-mcp-token = {
          sopsFile = tokenFile;
          owner = "simon";
          mode = "0400";
        };
      };
      systemd.user.services.quickshell.environment = lib.optionalAttrs hasToken {
        BESZEL_MCP_TOKEN_FILE = config.sops.secrets.beszel-mcp-token.path;
      };
    };
}

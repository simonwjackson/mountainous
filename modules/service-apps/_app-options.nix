{ lib }:
lib.types.submodule (
  { name, config, ... }:
  {
    options = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          false switches the app off on this host and loses nothing: no units,
          secrets, tailnet node, deploy profile or nightly update, but the
          account, /var/lib/<name> and its mount stay. The signed profile under
          /nix/var/nix/profiles/apps stays too, so true starts the same version.
        '';
      };
      rollbackCanary = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Allow destructive rollback probes only for isolated, data-free test instances.";
      };
      input = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = if config.package == null then name else null;
        description = "Tracked flake input for an automatically updated service; mutually exclusive with package.";
      };
      package = lib.mkOption {
        type = lib.types.nullOr (lib.types.functionTo lib.types.package);
        default = null;
        description = "system -> derivation for in-repository apps. No appUpdates entry is created.";
      };
      schedule = lib.mkOption {
        type = lib.types.str;
        default = "*-*-* 04:00:00 UTC";
      };
      ytDlpSchedule = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional nightly refresh of mutable yt-dlp, independent of the app input.";
      };
      scheduledCommands = lib.mkOption {
        default = { };
        description = "Profile-owned periodic commands, gated until their migration is accepted.";
        type =
          let
            appName = name;
          in
          lib.types.attrsOf (
            lib.types.submodule (
              { name, ... }:
              {
                options = {
                  binary = lib.mkOption {
                    type = lib.types.strMatching "[a-zA-Z0-9_-]+";
                    default = "${appName}-${name}";
                  };
                  args = lib.mkOption {
                    type = lib.types.listOf lib.types.str;
                    default = [ ];
                  };
                  onCalendar = lib.mkOption { type = lib.types.str; };
                  onBootSec = lib.mkOption {
                    type = lib.types.nullOr lib.types.str;
                    default = null;
                  };
                  timeoutSec = lib.mkOption {
                    type = lib.types.str;
                    default = "5min";
                  };
                  gateFile = lib.mkOption {
                    type = lib.types.str;
                    readOnly = true;
                    default = "/var/lib/${appName}/enabled-${name}";
                  };
                };
              }
            )
          );
      };
      port = lib.mkOption { type = lib.types.port; };
      server = lib.mkOption {
        type = lib.types.strMatching "[a-zA-Z0-9_-]+";
        default = "${name}-server";
      };
      serverArgs = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "--data-dir"
          "/var/lib/${name}/data"
        ];
        description = "Arguments after the enforced loopback host/port for paired apps; complete argv when sidecar is null. Use absolute runtime paths.";
      };
      tailnet = lib.mkOption {
        type = lib.types.str;
        default = "hummingbird-lake.ts.net";
      };
      sidecar = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "[a-zA-Z0-9_-]+");
        default = "${name}-tsnet";
        description = "Dedicated sidecar binary, or null when the server owns its tailnet node.";
      };
      unitNames = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        readOnly = true;
        default = [ "${name}.service" ] ++ lib.optional (config.sidecar != null) "${name}-tsnet.service";
        description = "All units controlled and checked by this app's activation contract.";
      };
      sidecarArgs = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "--name"
          name
          "--expected-fqdn"
          "${name}.${config.tailnet}"
          "--upstream"
          "http://127.0.0.1:${toString config.port}"
          "--state"
          "/var/lib/${name}/state/tsnet"
        ];
        description = "Complete sidecar arguments, including its loopback upstream and persistent state path.";
      };
      environment = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = { };
      };
      readOnlyBinds = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Runtime source:destination file binds for applications with fixed credential paths.";
      };
      secrets = lib.mkOption {
        default = { };
        description = "SOPS secret names mapped to paths relative to the service home.";
        type = lib.types.attrsOf lib.types.str;
      };
      smokeCommand = lib.mkOption {
        type = lib.types.lines;
        default = "true";
        description = "Non-root on-host readiness check. Must return promptly; never embed credentials.";
      };
      checkCommand = lib.mkOption {
        type = lib.types.lines;
        default = "true";
        description = "Sandboxed build smoke check; APP_PACKAGE and APP_VERSION describe the candidate. No network or secrets.";
      };
      activationTimeout = lib.mkOption {
        type = lib.types.ints.between 5 240;
        default = 60;
      };
    };
  }
)

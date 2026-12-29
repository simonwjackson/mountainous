# Per-app state, credentials, units and the command set available to deploy-rs.
{
  apps,
  config,
  lib,
  pkgs,
  inputs,
}:
let
  state = name: "/var/lib/${name}";
  profile = name: "/nix/var/nix/profiles/apps/${name}";
  account = name: _: {
    isSystemUser = true;
    group = name;
    home = state name;
    createHome = true;
    homeMode = "0700";
  };
  controller =
    name:
    pkgs.writeShellApplication {
      name = "${name}-service-control";
      runtimeInputs = [ pkgs.systemd ];
      text = ''
        if [[ $# != 1 ]]; then exit 2; fi
        case "$1" in
          stop) systemctl stop ${
            lib.optionalString (apps.${name}.sidecar != null) "${name}-tsnet.service "
          }${name}.service ;;
          start)
            systemctl reset-failed ${lib.concatStringsSep " " apps.${name}.unitNames}
            systemctl start ${lib.concatStringsSep " " apps.${name}.unitNames}
            ;;
          *) echo 'Expected start or stop' >&2; exit 2 ;;
        esac
      '';
    };
  resources = lib.mapAttrsToList (
    name: app:
    let
      home = state name;
      common = {
        User = name;
        Group = name;
        WorkingDirectory = home;
        UMask = "0077";
        Restart = "on-failure";
        RestartSec = 3;
        TimeoutStopSec = 30;
        StateDirectory = name;
        StateDirectoryMode = "0700";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ReadWritePaths = [ home ];
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        CapabilityBoundingSet = "";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
          "AF_NETLINK"
        ];
      };
      unit = binary: {
        environment = {
          HOME = home;
        }
        // app.environment;
        unitConfig.ConditionPathExists = "${profile name}/bin/${binary}";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
      };
    in
    {
      scheduledServices = lib.mapAttrs' (
        jobName: job:
        lib.nameValuePair "${name}-${jobName}" {
          description = "${name} scheduled ${jobName}";
          wants = [ "network-online.target" ];
          after = [
            "network-online.target"
            "${name}.service"
          ];
          environment = {
            HOME = home;
          }
          // app.environment;
          unitConfig.ConditionPathExists = [
            "${profile name}/bin/${job.binary}"
            job.gateFile
          ];
          serviceConfig = common // {
            Type = "oneshot";
            Restart = "no";
            ExecStart = lib.escapeShellArgs ([ "${profile name}/bin/${job.binary}" ] ++ job.args);
            TimeoutStartSec = job.timeoutSec;
          };
        }
      ) app.scheduledCommands;
      scheduledTimers = lib.mapAttrs' (
        jobName: job:
        lib.nameValuePair "${name}-${jobName}" {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = job.onCalendar;
            Persistent = true;
            Unit = "${name}-${jobName}.service";
          }
          // lib.optionalAttrs (job.onBootSec != null) { OnBootSec = job.onBootSec; };
        }
      ) app.scheduledCommands;
      assertions = [
        {
          assertion = builtins.match "[a-z][a-z0-9-]{0,30}" name != null;
          message = "serviceApps names must be safe system account and unit names.";
        }
        {
          assertion = lib.all (
            jobName:
            builtins.match "[a-z][a-z0-9-]{0,30}" jobName != null
            && !(builtins.elem jobName [
              "tsnet"
              "ytdlp-update"
            ])
          ) (lib.attrNames app.scheduledCommands);
          message = "serviceApps.${name}: scheduled command names must be safe and must not replace the sidecar or yt-dlp unit.";
        }
        {
          assertion = (app.input != null) != (app.package != null);
          message = "serviceApps.${name}: select exactly one of input or package.";
        }
        {
          assertion = app.input == null || inputs ? ${app.input};
          message = "serviceApps.${name}: selected input does not exist.";
        }
        {
          assertion =
            app.sidecar == null
            || !(lib.any (
              arg:
              arg == "--host" || lib.hasPrefix "--host=" arg || arg == "--port" || lib.hasPrefix "--port=" arg
            ) app.serverArgs);
          message = "serviceApps.${name}: serverArgs cannot override the loopback host or declared port.";
        }
        {
          assertion = lib.all (
            path: !(lib.hasPrefix "/" path) && !(builtins.elem ".." (lib.splitString "/" path))
          ) (lib.attrValues app.secrets);
          message = "serviceApps secret destinations must stay inside the service home.";
        }
      ];
      users.groups.${name} = { };
      users.users.${name} = account name app;
      environment.systemPackages = [ (controller name) ];
      environment.etc."service-apps/${name}.json".text = builtins.toJSON app.unitNames;
      security.sudo.extraRules = [
        {
          users = [ "app-deploy" ];
          runAs = "root";
          commands =
            map
              (action: {
                command = "${controller name}/bin/${name}-service-control ${action}";
                options = [ "NOPASSWD" ];
              })
              [
                "start"
                "stop"
              ];
        }
      ];
      systemd.tmpfiles.rules = [
        "d ${home} 0700 ${name} ${name} -"
        "d ${home}/data 0700 ${name} ${name} -"
        "d ${home}/state 0700 ${name} ${name} -"
        "d ${home}/state/tsnet 0700 ${name} ${name} -"
      ]
      ++ map (directory: "d ${home}/${directory} 0700 ${name} ${name} -") (
        lib.unique (
          lib.concatMap (
            path:
            let
              parts = lib.splitString "/" (builtins.dirOf path);
            in
            lib.filter (directory: directory != ".") (
              lib.genList (index: lib.concatStringsSep "/" (lib.take (index + 1) parts)) (lib.length parts)
            )
          ) (lib.attrValues app.secrets)
        )
      );
      sops.secrets = lib.mapAttrs (_: path: {
        sopsFile = ../../secrets/hosts/${config.networking.hostName}.yaml;
        owner = name;
        group = name;
        mode = "0400";
        restartUnits = app.unitNames;
      }) app.secrets;
      systemd.services.${name} = unit app.server // {
        description = "${name} loopback service app";
        serviceConfig = common // {
          ExecStartPre = lib.mapAttrsToList (
            secret: path:
            "${pkgs.coreutils}/bin/install -m0600 ${config.sops.secrets.${secret}.path} ${home}/${path}"
          ) app.secrets;
          BindReadOnlyPaths = app.readOnlyBinds;
          ExecStart = lib.escapeShellArgs (
            [
              "${profile name}/bin/${app.server}"
            ]
            ++ lib.optionals (app.sidecar != null) [
              "--host"
              "127.0.0.1"
              "--port"
              (toString app.port)
            ]
            ++ app.serverArgs
          );
        };
      };
      systemd.timers = lib.optionalAttrs (app.ytDlpSchedule != null) {
        "${name}-ytdlp-update" = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = app.ytDlpSchedule;
            RandomizedDelaySec = "45min";
            Persistent = true;
          };
        };
      };
      systemd.services."${name}-ytdlp-update" = lib.mkIf (app.ytDlpSchedule != null) {
        description = "Refresh ${name}'s mutable yt-dlp nightly";
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        environment = {
          HOME = home;
        }
        // app.environment;
        unitConfig.ConditionPathExists = "${profile name}/bin/${name}-ytdlp-update";
        serviceConfig = common // {
          Type = "oneshot";
          Restart = "no";
          ExecStart = "${profile name}/bin/${name}-ytdlp-update";
          TimeoutStartSec = "15min";
        };
      };
      systemd.services."${name}-tsnet" = lib.mkIf (app.sidecar != null) (
        unit app.sidecar
        // {
          description = "${name} dedicated tailnet node";
          wants = [
            "network-online.target"
            "${name}.service"
          ];
          after = [
            "network-online.target"
            "${name}.service"
          ];
          serviceConfig = common // {
            ExecStart = lib.escapeShellArgs ([ "${profile name}/bin/${app.sidecar}" ] ++ app.sidecarArgs);
            StateDirectory = "${name}/state/tsnet";
            ReadOnlyPaths = [ home ];
            ReadWritePaths = [ "${home}/state/tsnet" ];
          };
        }
      );
    }
  ) apps;
in
{
  inherit account resources state;
}

{
  inputs,
  profilePath ? "/nix/var/nix/profiles/apps/openclaw",
  person,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  package = import ./openclaw-package.nix { inherit pkgs inputs; };
  afterGateway = import ./openclaw-after-gateway.nix { inherit pkgs; };
  identityProxy = import ./claw-identity-proxy.nix { inherit pkgs; };
  admin = pkgs.writeShellApplication {
    name = "openclaw-admin";
    runtimeInputs = [
      pkgs.util-linux
    ];
    text = ''
      FRONT_DOOR_API_KEY="$(cat /run/host-credentials/front-door)"
      # The local admin password; browsers sign in through Tailscale instead.
      OPENCLAW_GATEWAY_PASSWORD="$(cat /run/host-credentials/gateway-token)"
      export FRONT_DOOR_API_KEY OPENCLAW_GATEWAY_PASSWORD
      export OPENCLAW_STATE_DIR=/var/lib/openclaw
      export OPENCLAW_CONFIG_PATH=/etc/openclaw/openclaw.json
      cd /var/lib/openclaw
      exec runuser -u openclaw -- ${profilePath}/bin/openclaw "$@"
    '';
  };
in
{
  imports = [
    inputs.nix-openclaw.nixosModules.openclaw-gateway
    (import ./openclaw-overlay.nix {
      inherit
        config
        pkgs
        lib
        person
        ;
    })
  ];
  services.openclaw-gateway = import ./openclaw-gateway.nix {
    inherit
      inputs
      lib
      pkgs
      person
      package
      profilePath
      ;
  };
  system.stateVersion = "26.05";
  users = {
    groups.tailscale = { };
    users = {
      tailscale = {
        isSystemUser = true;
        uid = 991;
        group = "tailscale";
      };
      openclaw = {
        uid = 992;
        shell = lib.mkForce "${pkgs.shadow}/bin/nologin";
      };
    };
  };
  systemd.services =
    (import ./openclaw-jobs.nix {
      inherit
        lib
        pkgs
        person
        admin
        ;
    })
    // {
      # Nix store optimization hardlinks reference files. OpenClaw's fs reader
      # rejects hardlinks even inside a skill root. Materialize only these public
      # instructions as real files; keep workspaceOnly and hardlink guards intact.
      # Drop both copies when the reader accepts optimized store references.
      openclaw-wind-down-references = lib.mkIf (person.name == "simon") {
        description = "Install readable declarative wind-down references";
        requiredBy = [ "openclaw-gateway.service" ];
        before = [ "openclaw-gateway.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script =
          let
            source = ./openclaw-skills/simon/wind-down/references;
            destination = "${person.workspacePath}/.wind-down-references";
          in
          ''
            ${pkgs.coreutils}/bin/install -d -m 0755 ${destination}
          ''
          + lib.concatMapStringsSep "\n" (file: ''
            ${pkgs.coreutils}/bin/install -m 0444 ${source}/${file} ${destination}/${file}
          '') (lib.attrNames (builtins.readDir source));
      };
      openclaw-coach-references = lib.mkIf (person.name == "simon") {
        description = "Install readable declarative coach references";
        requiredBy = [ "openclaw-gateway.service" ];
        before = [ "openclaw-gateway.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script =
          let
            source = ./openclaw-skills/simon/coach/references;
            destination = "${person.workspacePath}/.coach-references";
          in
          ''
            ${pkgs.coreutils}/bin/install -d -m 0755 ${destination}
          ''
          + lib.concatMapStringsSep "\n" (file: ''
            ${pkgs.coreutils}/bin/install -m 0444 ${source}/${file} ${destination}/${file}
          '') (lib.attrNames (builtins.readDir source));
      };
      # Bootstrap reads reject symlinks outside the workspace. Install real files,
      # not store symlinks. Remove when bootstrap supports store-backed documents.
      openclaw-agent-instructions = lib.mkIf (person ? extraAgentInstructions) {
        description = "Install declarative restricted-agent instructions";
        requiredBy = [ "openclaw-gateway.service" ];
        before = [ "openclaw-gateway.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = lib.concatStringsSep "\n" (
          lib.mapAttrsToList (
            id: directory:
            let
              workspace = person.extraAgents.${id}.workspace;
            in
            ''
              ${pkgs.coreutils}/bin/install -d -m 0700 -o openclaw -g openclaw ${workspace}
            ''
            +
              lib.concatMapStringsSep "\n"
                (file: ''
                  ${pkgs.coreutils}/bin/install -m 0444 ${directory}/${file} ${workspace}/${file}
                '')
                [
                  "AGENTS.md"
                  "SOUL.md"
                  "BOOTSTRAP.md"
                ]
          ) person.extraAgentInstructions
        );
      };
      # Tailscale Serve sets no login for tagged devices. Simon's own fleet
      # machines (Myoko, Ibuki, ...) carry tag:mountainous, so this proxy names
      # Simon for that tag only. It asks tailscaled read-only (WhoIs); it has no
      # operator rights. Logins Serve sets pass through unchanged.
      claw-identity-proxy = lib.mkIf (person.name == "simon") {
        description = "Name the person for tagged devices at Claw's Tailscale Serve";
        wantedBy = [ "multi-user.target" ];
        after = [ "tailscaled.service" ];
        serviceConfig = {
          ExecStart = lib.concatStringsSep " " [
            "${identityProxy}/bin/claw-identity-proxy"
            "-listen 127.0.0.1:18788"
            "-upstream http://127.0.0.1:18789"
            "-tailscale ${config.services.tailscale.package}/bin/tailscale"
            "-tag tag:mountainous"
            "-login simon.jackson@gmail.com"
          ];
          DynamicUser = true;
          Restart = "always";
          RestartSec = 5;
          NoNewPrivileges = true;
          CapabilityBoundingSet = "";
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          PrivateDevices = true;
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
          ];
          MemoryMax = "256M";
        };
      };
      openclaw-session-share = {
        description = "Read-only Session Share source connected to the other person's gateway";
        wantedBy = [ "multi-user.target" ];
        after = [
          "openclaw-gateway.service"
          "claw-tailnet.service"
        ];
        environment = {
          HOME = "/var/lib/openclaw";
          OPENCLAW_STATE_DIR = "/var/lib/openclaw";
          OPENCLAW_CONFIG_PATH = "/etc/openclaw/openclaw.json";
          OPENCLAW_NIX_MODE = "1";
        };
        inherit (afterGateway) unitConfig;
        script = ''
          ${afterGateway.wait}
          FRONT_DOOR_API_KEY="$(cat "$CREDENTIALS_DIRECTORY/front-door")"
          export FRONT_DOOR_API_KEY
          exec ${profilePath}/bin/openclaw node run --host ${person.peerNodeName}.hummingbird-lake.ts.net --port 443 --tls --commands openclaw.sessions.list.v1,openclaw.sessions.read.v1
        '';
        serviceConfig = afterGateway.serviceConfig // {
          User = "openclaw";
          Group = "openclaw";
          LoadCredential = [ "front-door:/run/host-credentials/front-door" ];
          Restart = "always";
          RestartSec = 10;
          UMask = "0077";
          NoNewPrivileges = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          ReadWritePaths = [ "/var/lib/openclaw" ];
          InaccessiblePaths = [
            "/nix/var/nix/daemon-socket"
            "/run/host-credentials"
            "/run/tailscale"
          ];
          MemoryMax = "1G";
        };
      };
      openclaw-gateway = {
        # A container that switches in place (reloadContainerInPlace) restarts
        # only its changed units. A new config must restart the gateway once,
        # not wait for its file watcher: systemd stops it before /etc changes.
        restartTriggers = [ config.environment.etc."openclaw/openclaw.json".source ];
        after = [
          "claw-tailnet.service"
          "nftables.service"
        ];
        requires = [ "nftables.service" ];
        wants = [ "claw-tailnet.service" ];
        serviceConfig = {
          LoadCredential = [
            "front-door:/run/host-credentials/front-door"
            "gateway-token:/run/host-credentials/gateway-token"
          ];
          # Nspawn shares the host's Nix daemon socket by default. Read-only
          # mounting a Unix socket does not stop clients connecting to it.
          InaccessiblePaths = [
            "/nix/var/nix/daemon-socket"
            "/run/host-credentials"
            "/run/tailscale"
          ];
          ProtectSystem = "strict";
          ProtectHome = true;
          NoNewPrivileges = true;
          PrivateTmp = true;
          PrivateDevices = true;
          ProtectProc = "invisible";
          ProtectKernelTunables = true;
          ProtectKernelModules = true;
          ProtectKernelLogs = true;
          ProtectControlGroups = true;
          RestrictSUIDSGID = true;
          LockPersonality = true;
          RestrictRealtime = true;
          CapabilityBoundingSet = "";
          UMask = "0077";
          StateDirectory = "openclaw";
          StateDirectoryMode = "0700";
          ReadWritePaths = [ "/var/lib/openclaw" ];
          MemoryMax = "8G";
          TasksMax = 2048;
          # OpenClaw requires mixed (its docs/gateway/restart-recovery.md): only
          # the gateway gets the stop signal, so its children live while it closes.
          KillMode = "mixed";
          # The gateway reads this limit and gives up 5 s before it. 35 s funds
          # one full ordinary stop: 20 s drain, 10 s cleanup, 5 s margin. At the
          # 90 s default, a close step that never returns held each stop 87 s.
          TimeoutStopSec = 35;
        };
      };
    };
  # The service's strict mount namespace keeps this declarative file read-only.
  # A private /etc copy also satisfies OpenClaw's config-permission audit.
  environment.etc."openclaw/openclaw.json" = {
    mode = lib.mkForce "0600";
    user = "openclaw";
    group = "openclaw";
  };
  environment.systemPackages = [
    admin
    package
    pkgs.curl
    pkgs.jq
  ];
}

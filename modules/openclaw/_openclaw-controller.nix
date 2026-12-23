{
  lib,
  pkgs,
  newNames,
}:
let
  idleCheck = pkgs.writeScriptBin "openclaw-wait-idle" (
    "#!${pkgs.python3}/bin/python3\n" + builtins.readFile ../../scripts/openclaw-wait-idle.py
  );
  controller = pkgs.writeShellApplication {
    name = "openclaw-profile-control";
    runtimeInputs = [
      pkgs.nixos-container
      pkgs.systemd
      pkgs.coreutils
      idleCheck
    ];
    text = ''
      if [[ $# != 1 || "$1" != restart-and-check ]]; then exit 2; fi
      # Never touch the live legacy gateway during the split. Both new
      # placements resolve this ONE app profile at process startup.
      for container in ${lib.concatStringsSep " " newNames}; do
        systemctl is-active --quiet "container@$container.service"
        openclaw-wait-idle "$container"
        nixos-container run "$container" -- systemctl restart openclaw-gateway.service
        ready() {
          nixos-container run "$container" -- systemctl is-active --quiet openclaw-gateway.service &&
          nixos-container run "$container" -- ${pkgs.curl}/bin/curl -fsS --max-time 5 http://127.0.0.1:18789/healthz |
            ${pkgs.jq}/bin/jq -e '.ok == true' >/dev/null &&
          [[ "$(nixos-container run "$container" -- ${pkgs.curl}/bin/curl -sS --max-time 5 -o /dev/null -w '%{http_code}' http://127.0.0.1:18789/)" == 200 ]]
        }
        deadline=$((SECONDS + 120))
        until ready; do
          if (( SECONDS >= deadline )); then echo "$container failed health gate" >&2; exit 1; fi
          sleep 2
        done
        incarnation=$(nixos-container run "$container" -- systemctl show openclaw-gateway -p MainPID -p InvocationID -p NRestarts)
        for ((i = 0; i < 5; i++)); do
          sleep 1
          ready
          [[ "$(nixos-container run "$container" -- systemctl show openclaw-gateway -p MainPID -p InvocationID -p NRestarts)" == "$incarnation" ]]
        done
        # Sources also run the shared package; restart after its health gate.
        nixos-container run "$container" -- systemctl try-restart openclaw-session-share.service
      done
    '';
  };
in
{
  environment.systemPackages = [
    controller
    idleCheck
  ];
  security.sudo.extraRules = [
    {
      users = [ "app-deploy" ];
      runAs = "root";
      commands = [
        {
          command = "${controller}/bin/openclaw-profile-control restart-and-check";
          options = [ "NOPASSWD" ];
        }
      ];
    }
  ];
}

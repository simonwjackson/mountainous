# For each unit that runs OpenClaw beside its gateway. Such a command opens the gateway's database by itself, and systemd's
# After= only waits until the gateway's process runs, not until it is healthy. `wait` is the first line of the unit's script.
# With Type=exec the unit counts as started while it waits, so no switch or boot waits with it.
{ pkgs }:
{
  wait = "${
    pkgs.writeShellApplication {
      name = "openclaw-after-gateway";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.curl
        pkgs.jq
      ];
      text = ''
        healthy() {
          curl -fs --max-time 5 http://127.0.0.1:18789/healthz | jq -e '.ok == true' >/dev/null 2>&1
        }
        healthy && exit 0
        echo "waiting until the gateway is healthy"
        until healthy; do sleep 2; done
      '';
    }
  }/bin/openclaw-after-gateway";
  serviceConfig.Type = "exec";
  # It keeps trying, however often it ends.
  unitConfig.StartLimitIntervalSec = 0;
}

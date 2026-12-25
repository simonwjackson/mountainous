{
  pkgs,
  config,
}: let
  manager = config.systemd.services."user@";
in
  assert manager.serviceConfig.Restart == "on-failure";
  assert manager.serviceConfig.RestartSec == 2;
  assert manager.startLimitIntervalSec == 0;
  # A switch that restarts it ends everything that runs under it.
  assert !manager.restartIfChanged;
  assert !(config.systemd.services ? "user@1000");
    pkgs.writeText "zao-user-manager" "ok"

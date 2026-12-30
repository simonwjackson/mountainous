# Three tries for a oneshot service, and then `alert`. The next start, by its timer
# or by hand, has three tries again; a second alert comes only after a good run.
#
# Not with systemd's start limit: that also counts good runs and starts by hand. It
# refused the backup before the vault moved, and once more on the same day.
{
  lib,
  systemd,
  unit,
  alert,
  pause ? "5min",
}:
{
  unitConfig.StartLimitIntervalSec = 0;
  serviceConfig = {
    Restart = "on-failure";
    RestartMode = "direct";
    RestartSec = pause;
  };
  postStop = lib.mkAfter ''
    if [ "$SERVICE_RESULT" = success ]; then
      rm -f /run/${unit}.told
    elif [ "$(${systemd}/bin/systemctl show -P NRestarts ${unit}.service)" -ge 2 ]; then
      # This was the third try: no fourth.
      ${systemd}/bin/systemctl stop --no-block ${unit}.service
      if [ ! -e /run/${unit}.told ]; then
        touch /run/${unit}.told
        ${systemd}/bin/systemctl start --no-block ${alert}.service
      fi
    fi
  '';
}

# Forgerie, its agents and all they run are units of the user's own systemd (`user@1000.service`). When that one fails, all of
# them end with it, and without this nothing starts it again until root does.
#
# On the template and not on `user@1000`: NixOS keeps a switch from restarting `user@`, and a unit of another name would lack that.
{
  systemd.services."user@" = {
    # No limit on the tries: the one that would give up is the one that nobody is there to notice.
    startLimitIntervalSec = 0;
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = 2;
    };
  };
}

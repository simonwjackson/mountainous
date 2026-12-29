# Forgerie's design library, a page on port 8840 of the chat server, from the main checkout (design/library there).
#
# It was a file that somebody made by hand in ~/.config/systemd/user. Such a file wins over this one: remove it and its link in
# default.target.wants once this is there.
{
  nixos.modules.forgerie-library =
    { lib, ... }:
    let
      checkout = "/var/lib/agents/code/sandbox/forgerie-rs";
    in
    {
      systemd.user.services.forgerie-library = {
        description = "Forgerie's design library (design/library), from the main checkout";
        wantedBy = [ "default.target" ];
        unitConfig = {
          ConditionUser = "forgerie";
          # A new fuji starts before the code is back.
          ConditionPathExists = "${checkout}/design/library/build.py";
        };
        environment = {
          PATH = lib.mkForce "/run/current-system/sw/bin:/etc/profiles/per-user/forgerie/bin";
          PYTHONDONTWRITEBYTECODE = "1";
        };
        serviceConfig = {
          WorkingDirectory = checkout;
          ExecStart = "/run/current-system/sw/bin/python3 -u design/library/build.py --serve 8840";
          Restart = "on-failure";
          RestartSec = 10;
          MemoryMax = "1G";
          Nice = 10;
        };
      };
    };
}

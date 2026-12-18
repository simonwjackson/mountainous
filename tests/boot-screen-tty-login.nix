# A QEMU boot of a host like asama: no display manager, a tty1 autologin
# whose login shell starts the session, and a slow unit that holds the
# default target. The login runs mountainous.bootScreen.handOverCommand, so
# bootvine gives tty1 back and logind activates the login's session while
# the boot still runs, instead of at the default target.
{ bootScreen }:
{
  name = "boot-screen-tty-login";
  nodes.machine =
    { config, pkgs, ... }:
    {
      imports = [ bootScreen ];
      boot.initrd.systemd.enable = true;
      virtualisation.memorySize = 1024;

      users.users.alice = {
        isNormalUser = true;
        uid = 1000;
      };
      services.getty.autologinUser = "alice";
      mountainous.bootScreen.handOverUsers = [ "alice" ];
      environment.loginShellInit = ''
        if [ "$(tty)" = /dev/tty1 ] && [ "$USER" = alice ]; then
          ${config.mountainous.bootScreen.handOverCommand}
          touch /tmp/handed-over
          exec ${pkgs.coreutils}/bin/sleep infinity
        fi
      '';

      systemd.services.slow-warm-up = {
        description = "Slow warm-up";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${pkgs.coreutils}/bin/sleep 60";
        };
      };
      system.stateVersion = "26.05";
    };

  testScript = ''
    machine.start(allow_reboot=False)
    machine.wait_for_file("/tmp/handed-over", timeout=120)
    machine.wait_until_succeeds("test $(cat /sys/class/tty/tty0/active) = tty1", timeout=15)
    # The session on tty1 is active while the default target still waits.
    machine.wait_until_succeeds(
        "loginctl show-session $(loginctl list-sessions --no-legend | awk '$3 == \"alice\" && /tty1/ {print $1}') -P Active | grep -qx yes",
        timeout=15,
    )
    machine.succeed("systemctl show -P ActiveState slow-warm-up.service | grep -qx activating")
    machine.succeed("systemctl show -P ActiveState bootvine.service | grep -qx inactive")
    print(machine.succeed("journalctl -b -o short-monotonic -u bootvine.service -t @bootvine -t bootvine"))
    # Shutdown keeps its own unit: the hand-over did not remove it.
    machine.succeed("systemctl is-enabled bootvine-shutdown.service")
  '';
}

# Real logind, polkit, user service and lid input. Only the launcher's
# running count and its answer about power are supplied by the test.
{ pkgs }:
pkgs.testers.runNixOSTest {
  name = "denial-build-awake";
  nodes.machine = { pkgs, lib, ... }: {
    imports = [ ./build-awake.nix ];
    users.users.simon = { isNormalUser = true; uid = 1000; linger = true; };
    security.polkit.enable = true;
    security.polkit.extraConfig = ''
      // Test runner, not a logged-in seat. No permission to ignore inhibitors.
      polkit.addRule(function(a, s) {
        if (s.user === "simon" && a.id === "org.freedesktop.login1.suspend") return polkit.Result.YES;
      });
    '';
    services.logind.settings.Login = {
      HandleLidSwitch = "suspend";
      HandleLidSwitchExternalPower = "suspend";
      HandleLidSwitchDocked = "suspend";
      HoldoffTimeoutSec = "1s";
    };
    systemd.sleep.settings.Sleep.AllowSuspend = "yes";
    virtualisation = { useNixStoreImage = true; sharedDirectories = lib.mkForce { }; };
    boot.kernelModules = [ "uinput" ];
    systemd.services.test-lid = {
      wantedBy = [ "multi-user.target" ];
      script = ''
        ${pkgs.python3.withPackages (p: [ p.evdev ])}/bin/python3 - <<'PY'
        import evdev, os
        from evdev import ecodes as e
        lid = evdev.UInput({e.EV_SW:[e.SW_LID]}, name='Lid Switch')
        os.mkfifo('/run/lid')
        while True:
            with open('/run/lid') as stream:
                for line in stream:
                    lid.write(e.EV_SW,e.SW_LID,int(line))
                    lid.syn()
        PY
      '';
    };
    environment.systemPackages = [ (pkgs.writeShellScriptBin "forgerie-launch" ''
      case "$*" in
        'switch watch --json')
          echo $$ > "$HOME/watch"
          echo '{"running":0}'
          exec cat <> "$HOME/count" ;;
        'condition awake')
          touch "$HOME/asked"
          case $(cat "$HOME/power") in yes) exit 0;; no) exit 1;; *) exit 2;; esac ;;
        *) exit 3 ;;
      esac
    '') ];
    systemd.tmpfiles.rules = [ "p /home/simon/count 0600 simon users -" ];
  };
  testScript = ''
    import json, time
    machine.wait_for_unit('multi-user.target')
    machine.wait_until_succeeds("test -p /run/lid", timeout=20)
    machine.succeed('echo freezer > /sys/power/pm_test')
    ctl = 'systemctl --user -M simon@.host '
    home = '/home/simon/'
    machine.wait_until_succeeds('test -s ' + home + 'watch')
    locks = "systemd-inhibit --list --no-pager --no-legend | grep -c Builds || true"
    def held(n):
        machine.wait_until_succeeds(f'test "$({locks})" = {n}', timeout=20)
    def power(value):
        machine.succeed(f'echo {value} > {home}power')
    def run(n):
        event = json.dumps({'running': n})
        machine.succeed(f"echo '{event}' | timeout 5 tee {home}count")
    def sleeps(n):
        machine.wait_until_succeeds(f'test $(cat /sys/power/suspend_stats/success) = {n}', timeout=45)
    with subtest('idle never asks; unknown releases both'):
        machine.fail('test -e ' + home + 'asked')
        power('yes')
        run(1)
        held(2)
        power('unknown')
        held(0)
    with subtest('service killed and watch lost'):
        power('yes')
        held(2)
        machine.succeed(ctl + 'kill -s KILL build-awake')
        held(0)
        machine.wait_until_succeeds(ctl + 'is-active build-awake')
        run(1)
        held(2)
        machine.succeed('kill $(cat ' + home + 'watch)')
        held(0)
        machine.wait_until_succeeds(ctl + 'is-active build-awake')
        run(1)
        held(2)
        run(0)
        held(0)
    login = 'org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager '
    with subtest('the same user can suspend with the weak lock'):
        run(1)
        held(2)
        machine.succeed('su -s /bin/sh simon -c "busctl call ' + login + 'Suspend b true"')
        sleeps(1)
    with subtest('cover stays closed when the charger goes'):
        held(2)
        machine.succeed('echo 1 > /run/lid')
        machine.wait_until_succeeds('busctl get-property ' + login + 'LidClosed | grep true', timeout=15)
        time.sleep(3)
        sleeps(1)
        power('no')
        held(0)
        sleeps(2)
        machine.succeed('echo 0 > /run/lid')
  '';
}

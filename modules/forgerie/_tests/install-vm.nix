# forgerie-install.service with the real update.py, over real power cuts. The build, the start on a copy and the git repositories are stand-ins.
{
  lib,
  pkgs,
  forgerie,
  falls,
}:
let
  turn = pkgs.writeText "turn.py" ''
    import sys; sys.path.insert(0,sys.argv[1])
    import install as I
    LINE=[c*40 for c in 'abcdef']
    I.build=lambda now,base,c:(open('/var/t/build').read().strip(),'0'*40); I.once=I.look=I.copy=lambda *_:None; I.landings=lambda:[]; I.land=lambda c:'landed'
    I.night=lambda:False; I.since_start=lambda:99999; I.within=lambda a,b:LINE.index(a)<=LINE.index(b); I.git=lambda *a,**k:'one change'
    real=I.run; I.run=lambda *a,**k: real('echo','short') if a[0]=='forgerie-back' else real(*a,**k)
    I.main(['turn'])
  '';
in
import ./update-vm.nix {
  inherit
    lib
    pkgs
    forgerie
    falls
    ;
  name = "forgerie-install";
  more =
    { config, lib, ... }:
    {
      imports = [ ../_lib/install.nix ];
      mountainous.forgerieInstall.back = pkgs.hello;
      systemd.services.forgerie-install.serviceConfig.ExecStart =
        lib.mkForce "${pkgs.python3}/bin/python3 -B ${turn} ${config.mountainous.forgerieInstall.scripts}";
      systemd.services.forgerie-install.path = [
        config.mountainous.forgerieFalls.notify
        pkgs.openssh
        pkgs.git
      ];
      # It becomes root by ssh, as on the real one.
      networking.extraHosts = "127.0.0.1 fuji";
      users.users.root.openssh.authorizedKeys.keys = [
        (import (pkgs.path + "/nixos/tests/ssh-keys.nix") pkgs).snakeOilPublicKey
      ];
    };
  script = ''
    import json
    S = "/permafrost/state/forgerie-install"
    chat.succeed("runuser -u forgerie -- sh -c 'ssh-keyscan fuji >/var/lib/agents/.ssh/known_hosts 2>/dev/null'", "rm -f /tmp/told")
    chat.succeed(f"""runuser -u forgerie -- sh -c 'echo "{{\\"system\\":\\"/var/t/old\\",\\"mountainous\\":\\"0\\",\\"forgerie\\":\\"{"a"*40}\\"}}" >{S}/base.json'""")

    def events():
        return [json.loads(l) for l in chat.succeed(f"cat {S}/events.jsonl 2>/dev/null || true").splitlines()]

    def updates():
        return int(chat.succeed("journalctl -u forgerie-update -o cat --no-pager | grep -c 'the server stops' || true"))

    def pushed():
        return chat.succeed("cat /tmp/told 2>/dev/null || true").count("send --name forgerie-install-")

    def ready(commit, system):
        chat.succeed(f"echo {commit*40} x >/var/t/checked; echo /var/t/{system} >/var/t/build")

    def turn():
        chat.succeed("systemctl start forgerie-install"); print(chat.succeed("journalctl -b -u forgerie-install -o cat --no-pager -n 6"))

    def runs(system):
        chat.succeed(f"[ $(readlink /var/t/now) = /var/t/{system} ]", "systemctl --user -M forgerie@ is-active forgerie-rs-server")

    def begun(words):
        global since
        since = chat.succeed("date +%s").strip(); chat.succeed("systemctl start --no-block forgerie-install"); says(words)

    def cut():
        chat.succeed("sync"); chat.crash(); chat.start(); up(); chat.wait_until_succeeds("[ ! -e /permafrost/state/forgerie-update.json ]", 200)

    with subtest("a good one goes in, by the real forgerie-update"):
        ready("b", "good"); turn(); runs("good")
        assert [e["kind"] for e in events()] == ["installed"] and updates() == 1 and pushed() == 0, events()
        chat.succeed("grep 'claim device:fuji' /tmp/claims", "grep 'claim vault-votes' /tmp/claims", "grep 'claim server' /tmp/claims")

    with subtest("one that falls goes back: one restart, one push, and then it is off"):
        ready("c", "falls"); turn(); runs("good")
        assert events()[-1]["kind"] == "went-back" and updates() == 2 and pushed() == 1, events()
        turn(); assert updates() == 2 and len(events()) == 2 and pushed() == 1
        chat.succeed("runuser -u forgerie -- forgerie-install on"); turn(); assert updates() == 2 and len(events()) == 2, "not tried again"

    with subtest("off, while the update waits for its claim"):
        ready("d", "next"); chat.succeed("touch /var/t/held-server"); begun("waits for the claim")
        chat.succeed("runuser -u forgerie -- forgerie-install off by hand >&2"); chat.wait_until_fails("systemctl is-active forgerie-update", 60)
        chat.wait_until_succeeds("[ $(systemctl show forgerie-install -p ActiveState --value) = inactive ]", 60); runs("good")
        assert updates() == 2 and len(events()) == 2 and pushed() == 1, events()
        chat.succeed("rm /var/t/held-server"); turn(); assert updates() == 2

    with subtest("the power goes while a bad one is watched: it goes back, is marked, and does not come again"):
        chat.succeed("runuser -u forgerie -- forgerie-install on"); ready("e", "falls"); begun("it has to stay now"); cut()
        chat.succeed("rm -f /tmp/told"); turn(); runs("good")
        assert events()[-1]["kind"] == "went-back" and pushed() == 1, events()
        n = updates(); chat.succeed("runuser -u forgerie -- forgerie-install on"); turn(); assert updates() == n and len(events()) == 3

    with subtest("the power goes while a good one is watched: it stays, and is written down"):
        ready("f", "next"); begun("it has to stay now"); cut(); turn(); runs("next")
        assert events()[-1]["kind"] == "installed" and events()[-1]["to"] == "f"*40, events()
        turn(); assert len(events()) == 4

    with subtest("a switch by hand: forgerie-update says after GOOD what is to run"):
        chat.succeed(f"""runuser -u forgerie -- sh -c 'echo "{{\\"/var/t/good\\":{{\\"mountainous\\":\\"{"1"*40}\\",\\"forgerie\\":\\"{"f"*40}\\"}}}}" >{S}/builds.json'""")
        begin("good"); says("GOOD:"); ends("good")
        base = json.loads(chat.succeed(f"cat {S}/base.json")); assert base == {"system": "/var/t/good", "mountainous": "1"*40, "forgerie": "f"*40}, base
        turn(); assert len(events()) == 4, events()

    with subtest("a switch by hand that goes back: that version is marked"):
        chat.succeed(f"""runuser -u forgerie -- sh -c 'echo "{{\\"/var/t/falls\\":{{\\"mountainous\\":\\"{"1"*40}\\",\\"forgerie\\":\\"{"9"*40}\\"}}}}" >{S}/builds.json'""")
        begin("falls"); says("BACK:"); ends("good")
        assert "9"*40 in json.loads(chat.succeed(f"cat {S}/back.json"))
  '';
}

# forgerie-update over real power cuts and shutdowns: systemd, the units of forgerie.nix and update.py are the real thing. The server is a
# stand-in, a system is a folder, and a switch sets a link. All else is in update-trial.sh, which needs a real server and so runs by hand.
{
  lib,
  pkgs,
  forgerie,
  falls,
  # The same machine for install-vm.nix.
  name ? "forgerie-update",
  more ? { },
  script ? null,
}:
let
  keys = import (pkgs.path + "/nixos/tests/ssh-keys.nix") pkgs;
  # What the unit starts: the server of the system that is in.
  server = pkgs.writeShellScriptBin "forgerie-server" ''
    s=$(readlink -f /var/t/now)
    exec "$s/pkg/bin/.forgerie-server-wrapped" ${serve} "$(cat "$s/falls")"
  '';
  serve = pkgs.writeText "serve" ''
    echo "one more start" >>/var/lib/forgerie/words
    echo "the runner is ready"; echo $$ >/run/user/1001/up
    [ -z "$1" ] || { sleep "$1"; exit 1; }
    while :; do sleep 1; done
  '';
  calls = pkgs.writeShellScript "calls" ''
    case $1 in
      checked) cat /var/t/checked ;;
      claims) kill -0 "$(cat /run/user/1001/up)" ;;
      claim) echo "$@" >>/tmp/claims; [ ! -e "/var/t/held-$2" ] || { echo "$2 is held by somebody" >&2; exit 3; } ;;
      ready) kill -0 "$(cat /run/user/1001/up)" ;;
      *) echo "$@" >>/tmp/claims ;;
    esac
  '';
  # As an update calls it: the unit of its own.
  begin = pkgs.writeShellScriptBin "begin" ''
    cp ${../update.py} /var/t/update.py
    sh -c "$(cd /var/t && python3 -c 'import update; print(update.unit("/var/t/'"$1"'"))')"
  '';
in
pkgs.testers.runNixOSTest {
  inherit name;
  nodes.other = {
    virtualisation.memorySize = 512;
    services.openssh.enable = true;
    users.users.simon = {
      isNormalUser = true;
      openssh.authorizedKeys.keys = [ keys.snakeOilPublicKey ];
    };
  };
  nodes.chat = {
    imports = [
      forgerie
      falls
      more
      (
        { lib, ... }:
        {
          # What the module sets in others that are not in the test.
          options.mountainous = lib.genAttrs [ "buildsThere" "storeRoom" ] (
            _: lib.mkOption { type = lib.types.anything; }
          );
        }
      )
    ];
    virtualisation.memorySize = 2048;
    virtualisation.fileSystems."/var/lib/forgerie" = {
      device = "/var/chats";
      fsType = "none";
      options = [ "bind" ];
    };
    systemd.services.make-place = {
      wantedBy = [ "local-fs-pre.target" ];
      before = [
        "local-fs-pre.target"
        "var-lib-forgerie.mount"
      ];
      unitConfig.DefaultDependencies = false;
      after = [ "systemd-remount-fs.service" ];
      serviceConfig.Type = "oneshot";
      script = ''
        [ -e /var/t ] && exit 0
        mkdir -p /var/chats /permafrost/snapshots /var/t; touch /var/chats/.chat-store; echo kept >/var/chats/words; chown -R 1001:100 /var/chats
        for s in old good next falls; do
          d=/var/t/$s; mkdir -p $d/pkg/bin $d/pkg/share/forgerie $d/etc/systemd/user
          cp ${pkgs.bash}/bin/bash $d/pkg/bin/.forgerie-server-wrapped; cp ${calls} $d/pkg/bin/forgerie-server
          echo '{"server":{},"launcher":{}}' >$d/pkg/share/forgerie/formats.json
          echo "ExecStart=$d/pkg/bin/forgerie-server" >$d/etc/systemd/user/forgerie-rs-server.service
          : >$d/falls
        done
        # The same Forgerie as `old`, another tailscaled: one that cuts the machine off, one that lets nobody in, one after which nobody can be asked, and one that is well; and one with another Forgerie.
        for s in cut fine both shut mute; do
          mkdir -p /var/t/$s; cp -r /var/t/old/etc /var/t/$s/etc; ln -s /var/t/old/pkg /var/t/$s/pkg; : >/var/t/$s/falls
          mkdir -p /var/t/$s/etc/systemd/system; echo "# $s" >/var/t/$s/etc/systemd/system/tailscaled.service
        done
        sed -i s,/var/t/old,/var/t/good, /var/t/both/etc/systemd/user/forgerie-rs-server.service
        echo 25 >/var/t/falls/falls; ln -s /var/t/old /var/t/now
      '';
    };
    systemd.settings.Manager.DefaultEnvironment = lib.concatStringsSep " " [
      "UPDATE_NOW=/var/t/now"
      "UPDATE_SWITCH=${pkgs.writeShellScript "switch" ''
        ln -sfn $1 /var/t/now; sync; export PATH=/run/current-system/sw/bin
        for rule in "OUTPUT -p icmp -j DROP" "INPUT -p tcp --dport 4410 -j REJECT" "OUTPUT -p tcp --dport 22 -j REJECT"; do
          while iptables -D $rule 2>/dev/null; do :; done
        done
        case $1 in
          */cut) iptables -I OUTPUT -p icmp -j DROP ;;
          */shut) iptables -I INPUT -p tcp --dport 4410 -j REJECT ;;
          */mute) iptables -I OUTPUT -p tcp --dport 22 -j REJECT ;;
        esac
      ''}"
      "UPDATE_WATCH=40"
      "UPDATE_NEAR=other"
      "UPDATE_REACH=20"
      "UPDATE_SILENT=20"
      "UPDATE_GENTLE=0"
    ];
    users.groups.github = { };
    mountainous.forgerie.package = server;
    mountainous.forgerieFalls = {
      url = "https://hub";
      notify = pkgs.writeShellScriptBin "notify" ''echo "$(cat "$NOTIFY_TOKEN_FILE") $NOTIFY_URL $*" >>"''${STATE_DIRECTORY:-/tmp}/told"'';
      tokenFile = "${pkgs.writeText "token" "a-token"}";
      buttonTokenFile = "${pkgs.writeText "button" "b"}";
    };
    # Real: 5 min.
    systemd.services.forgerie-falls.environment.APART = lib.mkForce "40";
    # The last subtest starts it by hand. By the clock it would count the falls that the others make, and be a failed unit in them.
    systemd.timers.forgerie-falls.wantedBy = lib.mkForce [ ];
    # The way in from outside: sshd, and something on the server's port.
    services.openssh.enable = true;
    networking.firewall.allowedTCPPorts = [ 4410 ];
    systemd.services.port = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 -m http.server -d /var/empty 4410";
    };
    environment.systemPackages = [
      begin
      pkgs.iptables
      (pkgs.writeShellScriptBin "tailscale" "getent ahostsv4 chat | grep -v '^127' | head -n 1 | cut -d' ' -f1")
      (lib.hiPrio (
        pkgs.writeShellScriptBin "btrfs" ''[ "$2" != snapshot ] || exec cp -a "$4" "$5"; rm -rf "$3"''
      ))
    ];
  };
  testScript = ''
    import time

    since = "0"

    def lines():
        return f"journalctl -b -u forgerie-update -o cat --no-pager --since=@{since}"

    def begin(system):
        global since
        time.sleep(2); since = chat.succeed("date +%s").strip(); chat.succeed(f"begin {system}"); says("it has to stay now")

    def up():
        chat.wait_for_unit("multi-user.target")
        chat.wait_until_succeeds("systemctl --user -M forgerie@ is-active forgerie-rs-server", 60)

    def says(words):
        chat.wait_until_succeeds(f"{lines()} | grep -F '{words}'", 200)

    def ends(system):
        chat.wait_until_fails("systemctl is-active forgerie-update", 60)
        print(chat.succeed(lines()))
        chat.succeed(f"[ $(readlink /var/t/now) = /var/t/{system} ]", "[ ! -e /permafrost/state/forgerie-update.json ]")
        chat.succeed("systemctl --user -M forgerie@ is-active forgerie-rs-server", "head -n 1 /var/lib/forgerie/words | grep kept")
        chat.succeed("[ $(systemctl --failed --no-legend | grep -vc 'forgerie-update.service') = 0 ]")

    start_all(); other.wait_for_unit("multi-user.target"); up()
    chat.succeed("install -d -o forgerie -g users -m 0700 /var/lib/agents/.ssh; install -o forgerie -g users -m 0600 ${keys.snakeOilPrivateKey} /var/lib/agents/.ssh/id_ecdsa")
  ''
  + (if script != null then script else ''
    with subtest("without an update, a start finishes nothing"):
        chat.fail("systemctl is-active forgerie-update", f"{lines()} | grep -q .")

    with subtest("the power goes while the new version fails: it goes back by itself"):
        begin("falls")
        chat.crash(); chat.start(); up()
        says("an update was cut, from /var/t/old to /var/t/falls"); says("BACK:"); ends("old")

    with subtest("its lines have Simon's time, on a machine that runs in UTC"):
        line = chat.succeed(f"{lines()} -o short-unix | grep BACK:")
        there = chat.succeed(f"TZDIR=/etc/zoneinfo TZ=America/Denver date -d @{line.split('.')[0]} +%-I:%M")
        assert f" {there.strip()}:" in line, (line, there)

    with subtest("the script is killed while the new version fails: the same, without a restart"):
        begin("falls")
        chat.succeed("systemctl kill -s KILL --kill-whom=main forgerie-update")
        says("an update was cut"); says("BACK:"); ends("old")

    with subtest("the machine is restarted while the new version is watched: nothing hangs, and it is checked after"):
        begin("good")
        t = time.monotonic(); chat.shutdown(); t = time.monotonic() - t
        print(f"the shutdown took {t:.0f} s"); assert t < 30, t
        chat.start(); up()
        chat.succeed("journalctl -b -1 -u forgerie-update -o cat | grep -F 'I start nothing more'")
        says("an update was cut"); says("GOOD:"); ends("good")

    chat.succeed("ln -sfn /var/t/old /var/t/now; systemctl --user -M forgerie@ restart forgerie-rs-server")

    with subtest("a new network and a new Forgerie do not go in together, and nothing goes in while no other machine answers"):
        for system, words in [("both", "Each needs a switch of its own"), ("fine", "none of other answers now")]:
            other.succeed("iptables -I INPUT -p icmp -j DROP" if system == "fine" else "true")
            since = chat.succeed("date +%s").strip(); chat.succeed(f"begin {system}"); says(words); ends("old")
        other.succeed("iptables -D INPUT -p icmp -j DROP")

    with subtest("a system that cuts the machine off goes back by itself, though its server is good"):
        begin("cut"); says("NOT GOOD: no other machine answers over the tailnet"); says("BACK:"); ends("old")
        chat.succeed("ping -c 1 -W 4 other")

    with subtest("cut off, and the power goes: it still goes back"):
        begin("cut"); chat.crash(); chat.start(); up(); chat.succeed("iptables -I OUTPUT -p icmp -j DROP")
        says("an update was cut"); says("NOT GOOD: no other machine answers"); says("BACK:"); ends("old")

    for system, words in [("shut", "none of them gets in here"), ("mute", "none can say any more")]:
        with subtest(f"others answer, but {words}: it goes back"):
            begin(system); says("These answer now: other; they get in here"); says(words); says("BACK:"); ends("old")

    with subtest("a new network that works stays"):
        begin("fine"); says("others answer over the tailnet, and get in here"); says("GOOD:"); ends("fine")

    with subtest("a server that keeps falling and answers in between is noticed, a restart by hand is not"):
        chat.succeed("systemctl stop forgerie-falls.timer; journalctl --rotate; journalctl --vacuum-time=1s")
        for _ in range(4):
            chat.succeed("systemctl --user -M forgerie@ restart forgerie-rs-server")
        chat.succeed("systemctl start forgerie-falls")
        chat.succeed("ln -sfn /var/t/falls /var/t/now; systemctl --user -M forgerie@ restart forgerie-rs-server")
        time.sleep(40); chat.succeed("systemctl start forgerie-falls")
        time.sleep(60); chat.succeed("systemctl --user -M forgerie@ is-active forgerie-rs-server")
        chat.fail("systemctl start forgerie-falls")
        chat.succeed("journalctl -u forgerie-falls -o cat | grep 'the server fell [34] times in 30 min'")
        chat.wait_until_succeeds("grep 'keeps falling' /var/lib/forgerie-falls/told", 30)
        chat.fail("systemctl start forgerie-falls"); time.sleep(5)
        told = chat.succeed("cat /var/lib/forgerie-falls/told").splitlines(); print(told)
        assert len(told) == 1 and told[0].startswith("a-token https://hub send --name forgerie-falls-"), told
  '');
}

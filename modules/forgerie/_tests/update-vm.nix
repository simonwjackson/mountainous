# forgerie-update over real power cuts and shutdowns: systemd, the units of forgerie.nix and update.py are the real thing. The server is a
# stand-in, a system is a folder, and a switch sets a link. All else is in update-trial.sh, which needs a real server and so runs by hand.
{
  lib,
  pkgs,
  forgerie,
  falls,
}:
let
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
      ready | claims) kill -0 "$(cat /run/user/1001/up)" ;;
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
  name = "forgerie-update";
  nodes.chat = {
    imports = [
      forgerie
      falls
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
        for s in old good falls; do
          d=/var/t/$s; mkdir -p $d/pkg/bin $d/pkg/share/forgerie $d/etc/systemd/user
          cp ${pkgs.bash}/bin/bash $d/pkg/bin/.forgerie-server-wrapped; cp ${calls} $d/pkg/bin/forgerie-server
          echo '{"server":{},"launcher":{}}' >$d/pkg/share/forgerie/formats.json
          echo "ExecStart=$d/pkg/bin/forgerie-server" >$d/etc/systemd/user/forgerie-rs-server.service
          : >$d/falls
        done
        echo 25 >/var/t/falls/falls; ln -s /var/t/old /var/t/now
      '';
    };
    systemd.settings.Manager.DefaultEnvironment = lib.concatStringsSep " " [
      "UPDATE_NOW=/var/t/now"
      "UPDATE_SWITCH=${pkgs.writeShellScript "switch" "ln -sfn $1 /var/t/now; sync"}"
      "UPDATE_WATCH=40"
      "UPDATE_GENTLE=0"
    ];
    users.groups.github = { };
    mountainous.forgerie.package = server;
    mountainous.forgerieFalls = {
      url = "https://hub";
      notify = pkgs.writeShellScriptBin "notify" ''echo "$(cat "$NOTIFY_TOKEN_FILE") $NOTIFY_URL $*" >>"$STATE_DIRECTORY/told"'';
      tokenFile = "${pkgs.writeText "token" "a-token"}";
      buttonTokenFile = "${pkgs.writeText "button" "b"}";
    };
    # Real: 5 min.
    systemd.services.forgerie-falls.environment.APART = lib.mkForce "40";
    # The last subtest starts it by hand. By the clock it would count the falls that the others make, and be a failed unit in them.
    systemd.timers.forgerie-falls.wantedBy = lib.mkForce [ ];
    environment.systemPackages = [
      begin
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

    up()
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
  '';
}

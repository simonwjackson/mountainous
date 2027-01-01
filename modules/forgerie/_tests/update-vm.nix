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
  serve = pkgs.writeText "serve" ''
    [ ! -e "$2/refuses" ] || exit 78
    echo "one more start of $0 $2" >>/var/lib/forgerie/words
    echo "the runner is ready"; echo $$ >/run/user/1001/up
    [ -z "$1" ] || { sleep "$1"; exit 1; }
    while :; do sleep 1; done
  '';
  # The server of a system, started by the real guard with no word, and asked with one.
  calls = pkgs.writeShellScript "calls" ''
    s=$(readlink -f "$0"); s=''${s%/pkg/bin/forgerie-server}; export FORGERIE_RUNNER=$s/run/bin/forgerie-runner
    case ''${1-} in
      "") exec "$s/pkg/bin/.forgerie-server-wrapped" ${serve} "$(cat "$s/falls")" "$s" ;;
      checked) cat /var/t/checked ;;
      claims) kill -0 "$(cat /run/user/1001/up)" ;;
      claim) echo "$@" >>/tmp/claims; [ ! -e "/var/t/held-$2" ] || { echo "$2 is held by somebody" >&2; exit 3; } ;;
      ready) kill -0 "$(cat /run/user/1001/up)" ;;
      *) echo "$@" >>/tmp/claims ;;
    esac
  '';
  # forgerie-back: what it was asked, what lay in the copy, and the answer that the test wants.
  back = pkgs.writeShellScript "forgerie-back" ''
    echo "$1 $2 $3 $(stat -c %a:%U "$4") $(sqlite3 -readonly "$4/server.sqlite" 'pragma user_version')" >>/tmp/asked
    [ ! -e /var/t/back-says-no ] || { echo "The older build does not know this step" >&2; exit 1; }
  '';
  # As an update calls it: the unit of its own.
  begin = pkgs.writeShellScriptBin "begin" ''
    cp ${../update.py} /var/t/update.py
    # Most cases go to another server on purpose. `begin SYSTEM plain`: without that word.
    case $1:''${2-} in finish:) a='"finish"' ;; *:plain) a='"/var/t/'$1'"' ;; *) a='"/var/t/'$1'","--other-server"' ;; esac
    sh -c "$(cd /var/t && python3 -c "import update; print(update.unit($a))")"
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
        ${pkgs.sqlite}/bin/sqlite3 /var/chats/server.sqlite 'pragma user_version=54; create table mine(t)'; chown 1001:100 /var/chats/server.sqlite
        n=0
        # `ancient`: a server that knows an older step than the data has.
        for s in old good next falls ancient; do
          d=/var/t/$s; p=$d/pkg/share/forgerie; n=$((n + 1)); mkdir -p $d/pkg/bin $p $d/run/bin $d/etc
          cp ${pkgs.bash}/bin/bash $d/pkg/bin/.forgerie-server-wrapped; cp ${calls} $d/pkg/bin/forgerie-server; cp ${calls} $d/run/bin/forgerie-runner
          printf '%s\n' $d/pkg/bin/forgerie-server $d/run/bin/forgerie-runner >$p/post-read-v1; cp $p/post-read-v1 $p/scoped-rules-v1
          printf "$n%.0s" $(seq 40) >$p/source-revision; k=54; [ $s != ancient ] || k=53
          echo '{"server":{"database": {"writes": '$k', "readBy": '$k'}},"launcher":{}}' >$p/formats.json
          echo '{"server":"'$d/pkg'","runner":"'$d/run'","commit":"'$(cat $p/source-revision)'","back":"${back}","mayGoBack":{}}' >$d/etc/forgerie-server.json
          : >$d/falls
        done
        # Two generations from before the guard: their own unit starts a server of their own. With the second the drop-ins in the home go.
        mkdir -p /var/t/bare/etc /var/t/stripped/etc
        # The link and its pins, as they are on the disk.
        l=/var/lib/agents/.local/state/forgerie-rs; mkdir -p $l/post-read-v1/active $l/post-read-v1/rescue; ln -s /var/t/old/pkg $l/server
        for x in active rescue; do ln -s /var/t/old/pkg $l/post-read-v1/$x/server; ln -s /var/t/old/run $l/post-read-v1/$x/runner; done
        chown -hR 1001:100 /var/lib/agents
        # The same Forgerie as `old`, another tailscaled: one that cuts the machine off, one that lets nobody in, one after which nobody can be asked, and one that is well; and one with another Forgerie.
        # And `dead`: under it the same server is down, and stays down.
        for s in cut fine both shut mute dead; do
          mkdir -p /var/t/$s; cp -r /var/t/old/etc /var/t/$s/etc; 
          [ $s = dead ] || { mkdir -p /var/t/$s/etc/systemd/system; echo "# $s" >/var/t/$s/etc/systemd/system/tailscaled.service; }
        done
        cp /var/t/good/etc/forgerie-server.json /var/t/both/etc/
        echo 25 >/var/t/falls/falls; ln -s /var/t/old /var/t/now
      '';
    };
    systemd.settings.Manager.DefaultEnvironment = lib.concatStringsSep " " [
      "UPDATE_NOW=/var/t/now"
      "UPDATE_SWITCH=${pkgs.writeShellScript "switch" ''
        ln -sfn $1 /var/t/now; sync; export PATH=/run/current-system/sw/bin
        u=/run/systemd/user/forgerie-rs-server.service.d; rm -rf $u /var/t/old/refuses; [ "''${1##*/}" != dead ] || touch /var/t/old/refuses
        case $1 in
          */bare | */stripped) mkdir -p $u; printf '[Service]\nExecStart=\nExecStart=/var/t/ancient/pkg/bin/forgerie-server\n' >$u/10-generation.conf ;;
        esac
        [ "''${1##*/}" != stripped ] || rm /var/lib/agents/.config/systemd/user{,.control}/forgerie-rs-server.service.d/90-scoped-release.conf
        # As the real switch: what the targets want and is off comes on.
        systemctl --user -M forgerie@ daemon-reload; systemctl --user -M forgerie@ start default.target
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
    # Only the unit, the guard and the drop-ins come of it: which server starts is the link's to say.
    mountainous.forgerie.package = pkgs.hello;
    mountainous.forgerie.runner = pkgs.hello;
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
        ended(); print(chat.succeed(lines()))
        chat.succeed(f"[ $(readlink /var/t/now) = /var/t/{system} ]", "[ ! -e /permafrost/state/forgerie-update.json ]")
        chat.succeed("systemctl --user -M forgerie@ is-active forgerie-rs-server", "head -n 1 /var/lib/forgerie/words | grep kept")
        chat.succeed("[ $(systemctl --failed --no-legend | grep -vc 'forgerie-update.service') = 0 ]")

    def ended():
        """Its last step too, which also asks for the guard."""
        chat.wait_until_succeeds("systemctl show -P ActiveState forgerie-update | grep -E 'inactive|failed'", 60)

    def never_ancient():
        chat.fail("grep ancient /var/lib/forgerie/words")

    def link(system):
        l = "/var/lib/agents/.local/state/forgerie-rs"
        for at, to in [("server", "pkg"), *((f"post-read-v1/{x}/{y}", "pkg" if y == "server" else "run") for x in ["active", "rescue"] for y in ["server", "runner"])]:
            chat.succeed(f"ln -sfnT /var/t/{system}/{to} {l}/{at}")

    def reset(system):
        """That system is in, with the server of `old` and the drop-ins of the guard."""
        ended()
        chat.succeed("systemctl --user -M forgerie@ stop forgerie-rs-server; rm -rf /run/user/1001/systemd/user.control/forgerie-rs-server.service.d; systemctl restart forgerie-guard")
        link("old"); chat.succeed(f"$(systemctl show-environment | sed -n 's/^UPDATE_SWITCH=//p') /var/t/{system}")
        chat.succeed("systemctl --user -M forgerie@ reset-failed forgerie-rs-server; systemctl --user -M forgerie@ start forgerie-rs-server; sleep 3; systemctl --user -M forgerie@ is-active forgerie-rs-server")

    start_all(); other.wait_for_unit("multi-user.target"); up()
    chat.succeed("install -d -o forgerie -g users -m 0700 /var/lib/agents/.ssh; install -o forgerie -g users -m 0600 ${keys.snakeOilPrivateKey} /var/lib/agents/.ssh/id_ecdsa")
  ''
  + (if script != null then script else ''
    with subtest("without an update, a start finishes nothing"):
        chat.fail("systemctl is-active forgerie-update", f"{lines()} | grep -q .")

    with subtest("the older generation runs and its drop-ins are gone: nothing may start"):
        chat.succeed("cp ${../update.py} /var/t/update.py"); reset("bare"); never_ancient()
        chat.succeed("systemctl --user -M forgerie@ stop forgerie-rs-server", "rm /var/lib/agents/.config/systemd/user{,.control}/forgerie-rs-server.service.d/90-scoped-release.conf")
        chat.succeed("cd /var/t && python3 -c 'import update as U; U.keep(old=\"/var/t/bare\",new=\"/var/t/good\",snap=\"/x\",back=True,tries=0,net=None)'")
        since = chat.succeed("date +%s").strip(); chat.succeed("begin finish"); says("FORGERIE STAYS OFF")
        chat.wait_until_succeeds("systemctl show -P ActiveState forgerie-update | grep -E 'inactive|failed'", 60); print(chat.succeed(lines()))
        chat.succeed("systemctl --user -M forgerie@ daemon-reload; systemctl --user -M forgerie@ start default.target forgerie-rs-server"); time.sleep(5)
        chat.fail("systemctl --user -M forgerie@ is-active forgerie-rs-server"); never_ancient()
        # And an update does not go back to it.
        chat.succeed("rm -f /permafrost/state/forgerie-update.json"); since = chat.succeed("date +%s").strip(); chat.succeed("begin bare"); says("STOP: that system starts a server of its own"); never_ancient()

    with subtest("the drop-ins go with the switch itself: held off, refused, and back"):
        reset("old"); since = chat.succeed("date +%s").strip(); chat.succeed("begin stripped"); says("FORGERIE STAYS OFF"); says("BACK:"); ends("old"); never_ancient()

    reset("old")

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

    with subtest("the health check itself: the link and the process have to be that build"):
        def health(system, stopped="0"):
            return chat.succeed(f"cd /var/t && UPDATE_WATCH=3 python3 -c 'import update as U; print(U.healthy(U.declared(\"/var/t/{system}\"), {stopped}))'").splitlines()[-1]
        assert health("good") == "None", health("good")
        assert "the link names another build" in health("old")
        assert chat.succeed("cd /var/t && python3 -c 'import update as U; print(len(U.inside(U.user(\"show\",U.UNIT,\"-p\",\"ControlGroup\",\"--value\").stdout.strip())))'").strip() != "0"
        # The switch leaves the server of before running: the link is the new one's, the process is not.
        link("next"); said = health("next"); assert "another build runs: /var/t/good/" in said, said
        said = health("next", "U.time.monotonic()"); assert "the process from before still runs" in said, said
        link("good")

    with subtest("an older server than the data does not go in, and does not start when something names it"):
        since = chat.succeed("date +%s").strip(); chat.succeed("begin ancient"); says("STOP: the database is at step 54, and /var/t/ancient/pkg knows 53"); ends("good")
        link("ancient"); chat.succeed("systemctl --user -M forgerie@ restart forgerie-rs-server || true"); time.sleep(5)
        chat.fail("systemctl --user -M forgerie@ is-active forgerie-rs-server"); never_ancient()
        link("good"); chat.succeed("systemctl --user -M forgerie@ reset-failed forgerie-rs-server; systemctl --user -M forgerie@ start forgerie-rs-server")

    with subtest("forgerie-back says no: the older server does not come back, and nothing is stopped or noted"):
        chat.succeed("touch /var/t/back-says-no; rm -f /tmp/asked"); begin("falls"); says("ALARM: no way back: check-rollback ended with 1")
        chat.wait_until_fails("systemctl is-active forgerie-update", 60); print(chat.succeed(lines()))
        chat.fail(f"{lines()} | grep 'comes back'"); chat.succeed("[ $(readlink /var/t/now) = /var/t/falls ]")
        assert chat.succeed("cat /tmp/asked").split() == ["check-rollback", "2" * 40, "/var/t/good/pkg", "700:forgerie", "54"], chat.succeed("cat /tmp/asked")
        chat.succeed("[ -z \"$(ls -d /run/forgerie-recovery-proof.* 2>/dev/null)\" ]", "rm /var/t/back-says-no")

    with subtest("a system for another server than the running one is refused, though both know the same step"):
        reset("old"); pid = chat.succeed("systemctl --user -M forgerie@ show forgerie-rs-server -P MainPID")
        since = chat.succeed("date +%s").strip(); chat.succeed("begin good plain"); says("STOP: that system was made for another server"); ends("old")
        assert pid == chat.succeed("systemctl --user -M forgerie@ show forgerie-rs-server -P MainPID"), "the server was touched"
        # Cut, and then a script of its own put another server in: the link stays.
        chat.succeed("cd /var/t && python3 -c 'import update as U; U.keep(old=\"/var/t/old\",new=\"/var/t/good\",snap=\"/x\",back=False,tries=0,net=None,pair=U.linked())'")
        link("next"); chat.succeed("systemctl --user -M forgerie@ restart forgerie-rs-server"); since = chat.succeed("date +%s").strip(); chat.succeed("begin finish")
        says("ALARM: somebody put another server in meanwhile"); ended(); chat.succeed("readlink /var/lib/agents/.local/state/forgerie-rs/server | grep next")

    with subtest("the same server is down under the new system: it comes back, also when its package cannot say its commit"):
        reset("old"); chat.succeed("rm /var/t/old/pkg/share/forgerie/source-revision; touch /var/t/back-says-no; rm -f /tmp/asked")
        since = chat.succeed("date +%s").strip(); chat.succeed("begin dead"); says("NOT GOOD: it did not get ready in time")
        says("BACK:"); ends("old"); chat.succeed("[ ! -e /tmp/asked ]", "rm /var/t/back-says-no")

    with subtest("from an older generation and back to it: its own server never starts, the drop-in puts the guard before it"):
        reset("bare"); never_ancient(); begin("cut"); says("BACK:"); ends("bare"); never_ancient()
        chat.fail("grep old/pkg /tmp/asked")  # the very same server ran: nothing was asked


    reset("old")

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
        link("falls"); chat.succeed("systemctl --user -M forgerie@ restart forgerie-rs-server")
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

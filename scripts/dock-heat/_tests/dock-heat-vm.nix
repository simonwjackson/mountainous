# The watcher of the dock test (scripts/dock-heat), with sensors made of files:
# every way in which it must end the build, on the device alone.
{ pkgs }:
let
  keys = import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs;
  # Two processes that work, one of which leaves its parent and holds out.
  load = pkgs.writeShellScript "load" ''
    trap "" TERM INT HUP
    setsid ${pkgs.bash}/bin/bash -c 'trap "" TERM INT HUP; while :; do :; done' &
    while :; do :; done
  '';
  # Work that somebody else does for it, and work that has nothing to do with it.
  away = pkgs.writeShellScript "away" ''
    export XDG_RUNTIME_DIR=/run/user/1000 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus
    systemd-run --user --unit=escaped ${load} && echo ESCAPED
    sudo -n true && echo ROOT
    echo $$ > /sys/fs/cgroup/cgroup.procs && echo MOVED
    sleep 1000
  '';
  idle = pkgs.writeShellScript "idle" "sleep 1000";
in
pkgs.testers.runNixOSTest {
  name = "dock-heat";
  skipLint = true;
  skipTypeCheck = true;
  globalTimeout = 2400;
  nodes.tablet = {
    services.openssh.enable = true;
    users.users.root.openssh.authorizedKeys.keys = [ keys.snakeOilEd25519PublicKey ];
    users.users.simon = {
      isNormalUser = true;
      uid = 1000;
      linger = true;
      extraGroups = [ "wheel" ];
    };
    security.sudo.wheelNeedsPassword = false;
    virtualisation.cores = 2;
  };
  nodes.asker = {
    programs.ssh.extraConfig = "StrictHostKeyChecking no\nUserKnownHostsFile /dev/null\nLogLevel ERROR";
    environment.etc."dock-heat".source = ../.;
  };
  testScript = ''
    import time
    start_all()
    tablet.wait_for_unit("sshd.service")
    asker.wait_for_unit("multi-user.target")
    asker.succeed("install -d -m 700 /root/.ssh; install -m 600 ${keys.snakeOilEd25519PrivateKey} /root/.ssh/id_ed25519")
    GROUP = "/sys/fs/cgroup/system.slice/dock-heat-build.service"

    def put(name, value):
        tablet.succeed(f"mkdir -p $(dirname /tmp/s/{name}); rm -f /tmp/s/{name}; printf '%s\\n' '{value}' > /tmp/s/{name}")

    def fresh():
        tablet.succeed("rm -rf /tmp/s")
        for name, value in {
            "power/bat/type": "Battery", "power/bat/temp": 310, "power/bat/capacity": 60, "power/bat/status": "Charging", "power/bat/current_now": 1000,
            "power/pen/type": "Battery", "power/pen/capacity": "", "power/usb/type": "USB", "power/usb/online": 1,
            "thermal/thermal_zone0/type": "cpu0-thermal", "thermal/thermal_zone0/temp": 50000,
            "thermal/thermal_zone1/type": "skin-msm-thermal", "thermal/thermal_zone1/temp": 34000,
            "thermal/thermal_zone2/type": "pm8550-thermal", "thermal/thermal_zone2/temp": 37000,
        }.items():
            put(name, value)

    works = lambda: tablet.execute(f"grep -q 'populated 1' {GROUP}/cgroup.events")[0] == 0
    left = lambda: tablet.execute("pgrep -u simon -f '[w]hile :'")[0] == 0

    def begin(name, stages="30@45", load="${load}", **more):
        words = " ".join(f"DOCK_{k}={v}" for k, v in {"AFTER": 18, "BETWEEN": 18, "SHOW": 2, "LINK": 15, "SHARE": 8, "CASE": 50000, "POWER": "/tmp/s/power", "THERMAL": "/tmp/s/thermal", **more}.items() if v != "")
        asker.succeed(f"systemd-run --unit={name} -p RemainAfterExit=yes -p KillMode=process -p StandardOutput=file:/tmp/{name}.log -p StandardError=file:/tmp/{name}.log --setenv=PATH=$PATH --setenv=HOME=/root bash -c '{words} DOCK_SSH=\"ssh root@tablet\" /etc/dock-heat/run.sh tablet {stages} /tmp /tmp/{name}.csv -- {load}; echo rc $? >> /tmp/{name}.log'")

    def running(name):
        for _ in range(80):
            if works():
                return
            time.sleep(0.5)
        raise Exception(asker.succeed(f"cat /tmp/{name}.log"))

    def gone(limit):
        began = time.time()
        while works() or left():
            assert time.time() - began < limit, "it still builds"
            time.sleep(0.2)
        return time.time() - began

    def said(name, words):
        asker.wait_until_succeeds(f"grep -q '^rc ' /tmp/{name}.log", timeout=300)
        text = asker.succeed(f"cat /tmp/{name}.log")
        print(f"CASE {name}: {text[-420:]}")
        assert words in text, text

    def over():
        """The watcher has recorded to its end, so the next test may begin."""
        tablet.wait_until_fails("systemctl is-active dock-heat-watch.service", timeout=90)

    def ends(name, act, words, limit, **more):
        with subtest(name):
            over()
            fresh()
            begin(name, **more)
            running(name)
            time.sleep(4)
            assert works() and left()
            act()
            print(f"MEASURED {name}: the build is gone after {gone(limit):.1f} s")
            said(name, words)

    ends("hot", lambda: put("power/bat/temp", 450), "too hot", 6)
    ends("unreadable", lambda: tablet.succeed("rm /tmp/s/power/bat/temp"), "cannot be read", 6)
    ends("zero", lambda: put("power/bat/temp", 0), "cannot be read", 6)
    ends("nonsense", lambda: put("power/bat/temp", "abc"), "cannot be read", 6)
    # A driver that never answers: a pipe that nobody writes to.
    ends("hangs", lambda: tablet.succeed("rm /tmp/s/power/bat/temp; mkfifo /tmp/s/power/bat/temp"), "cannot be read", 25)
    ends("fall", lambda: put("power/bat/temp", 200), "faster than it can", 6)
    ends("unplugged", lambda: put("power/usb/online", 0), "no outside power", 6)
    ends("reader", lambda: tablet.succeed("systemctl kill --kill-whom=all -s STOP dock-heat-watch.service; systemctl kill --kill-whom=main -s CONT dock-heat-watch.service"), "", 40)
    ends("casehot", lambda: put("thermal/thermal_zone1/temp", 50000), "the case is too hot", 6)
    ends("casegone", lambda: tablet.succeed("rm /tmp/s/thermal/thermal_zone1/temp"), "second sensor cannot be read", 6)
    ends("lowlimit", lambda: put("power/bat/temp", 320), "too hot", 6, stages="30@32")
    ends("time", lambda: None, "time is over", 80, stages="1@45")

    with subtest("a gauge that is stuck, though it makes small steps, while the case gets warmer"):
        over()
        fresh()
        begin("stuck", STUCK=20)
        running("stuck")
        time.sleep(25)
        assert works(), "steady is not stuck"
        put("thermal/thermal_zone1/temp", 41000)
        began = time.time()
        while works():
            for value in (311, 310):
                put("power/bat/temp", value)
                time.sleep(2)
            assert time.time() - began < 40, "it still builds"
        print(f"MEASURED stuck: gone after {time.time() - began:.1f} s")
        assert not left()
        said("stuck", "does not follow")

    with subtest("a battery that follows is not stuck"):
        over()
        fresh()
        begin("follows", STUCK=10)
        running("follows")
        put("thermal/thermal_zone1/temp", 41000)
        put("power/bat/temp", 325)
        time.sleep(25)
        assert works()
        put("power/bat/temp", 450)
        gone(6)
        said("follows", "too hot")

    with subtest("no way out for the load"):
        over()
        fresh()
        begin("escape", load="${away}")
        said("escape", "the load does not work")
        log = tablet.succeed("cat /run/dock-heat/build.log")
        print("CASE escape:", log)
        assert "ESCAPED" not in log and "ROOT" not in log and "MOVED" not in log and not left(), log
        # The same words outside do get through: so it is the fence that holds it.
        tablet.succeed("su - simon -c 'XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --unit=escaped sleep 5'")

    with subtest("work that is not in the group: it does not go on, and says what is still busy"):
        over()
        fresh()
        tablet.succeed("systemd-run --unit=other -p User=simon ${load}")
        begin("other", load="${idle}")
        said("other", "not in the build's group")
        assert "STILL BUSY" in asker.succeed("cat /tmp/other.log"), "it has to say so"
        assert "rc 1" in asker.succeed("cat /tmp/other.log")
        tablet.succeed("systemctl kill -s KILL other; true")

    with subtest("the asker is killed: nobody goes on saying that it is there"):
        over()
        fresh()
        begin("askerkilled")
        running("askerkilled")
        # Somebody left over from another test speaks on.
        asker.succeed("systemd-run --unit=leftover --setenv=PATH=$PATH --setenv=HOME=/root bash -c 'while echo; do sleep 2; done | ssh root@tablet \"DOCK_ID=older bash /run/dock-heat/device.sh link\"'")
        time.sleep(5)
        asker.succeed("kill -KILL $(pgrep -f '[b]ash /etc/dock-heat/run.sh' | head -1)")
        print(f"MEASURED askerkilled: gone after {gone(26):.1f} s")
        assert "the connection is gone" in tablet.succeed("cat /run/dock-heat/result")
        asker.succeed("systemctl stop leftover")
        asker.wait_until_fails("pgrep -f '[d]evice.sh link'", timeout=15)

    with subtest("stages: on only when the sensor moved; a second test beside it is refused"):
        over()
        fresh()
        begin("stages", stages="1@40,1@45")
        running("stages")
        code, out = asker.execute("cd /tmp; DOCK_SSH='ssh root@tablet' /etc/dock-heat/run.sh tablet 1@45 /tmp /tmp/x.csv -- ${load} 2>&1")
        assert code == 1 and "another test runs" in out, out
        put("power/bat/temp", 325)
        said("stages", "== 1 minutes, the battery below 45")
        assert "rc 0" in asker.succeed("cat /tmp/stages.log")
        over()
        fresh()
        begin("unmoved", stages="1@40,1@45")
        said("unmoved", "did not move by a degree")
        assert "below 45" not in asker.succeed("cat /tmp/unmoved.log") and "rc 1" in asker.succeed("cat /tmp/unmoved.log")

    with subtest("without the network: the device ends it alone, and keeps the curve"):
        over()
        fresh()
        begin("nonet", TRIES=3)
        running("nonet")
        tablet.block()
        print(f"MEASURED nonet: gone after {gone(30):.1f} s")
        tablet.wait_until_succeeds("ls /var/tmp/dock-heat/*.csv", timeout=60)
        assert "the connection is gone" in tablet.succeed("cat /run/dock-heat/result")
        tablet.unblock()

    for name, how, limit in (("killed", "systemctl kill -s KILL --kill-whom=main dock-heat-watch.service", 8), ("frozen", "systemctl kill -s STOP --kill-whom=main dock-heat-watch.service", 25)):
        with subtest(f"the watcher is {name}: the build goes with it"):
            over()
            fresh()
            begin(name)
            running(name)
            time.sleep(3)
            tablet.succeed(how)
            print(f"MEASURED {name}: gone after {gone(limit):.1f} s")

    with subtest("it does not begin when something is wrong at the start"):
        for name, what, value, more in (("warm", "power/bat/temp", 451, {}), ("battery", "power/usb/online", 0, {}), ("dead", "power/bat/temp", "", {}), ("nocase", "power/bat/temp", 310, {"CASE": ""})):
            tablet.execute("systemctl stop dock-heat-watch.service")
            fresh()
            put(what, value)
            begin(f"not{name}", **more)
            said(f"not{name}", "not begun")
            assert not left()

    with subtest("the curve has every reading"):
        curve = asker.succeed("cat /tmp/time.csv").splitlines()
        print("CASE curve:", curve[0], curve[5], curve[-1], len(curve))
        assert len(curve) > 8 and "1@45," in curve[5] and "31,1,60,Charging,1000,34,50" in curve[5].replace("31.0", "31")
        assert [l for l in curve if ",after," in l]
  '';
}

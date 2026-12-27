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
in
pkgs.testers.runNixOSTest {
  name = "dock-heat";
  skipLint = true;
  skipTypeCheck = true;
  globalTimeout = 1500;
  nodes.tablet = {
    services.openssh.enable = true;
    users.users.root.openssh.authorizedKeys.keys = [ keys.snakeOilEd25519PublicKey ];
    users.users.simon.isNormalUser = true;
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

    def begin(name, minutes=30, **more):
        words = " ".join(f"DOCK_{k}={v}" for k, v in {"AFTER": 6, "SHOW": 2, "LINK": 15, "POWER": "/tmp/s/power", "THERMAL": "/tmp/s/thermal", **more}.items())
        asker.succeed(f"systemd-run --unit={name} -p RemainAfterExit=yes -p StandardOutput=file:/tmp/{name}.log -p StandardError=file:/tmp/{name}.log --setenv=PATH=$PATH --setenv=HOME=/root sh -c '{words} DOCK_SSH=\"ssh root@tablet\" /etc/dock-heat/run.sh tablet {minutes} /tmp /tmp/{name}.csv -- ${load}; echo rc $? >> /tmp/{name}.log'")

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
        asker.wait_until_succeeds(f"grep -q '^rc ' /tmp/{name}.log", timeout=120)
        text = asker.succeed(f"cat /tmp/{name}.log")
        print(f"CASE {name}: {text[-420:]}")
        assert words in text, text

    def ends(name, act, words, limit, **more):
        with subtest(name):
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
    ends("time", lambda: None, "time is over", 80, minutes=1)

    with subtest("a gauge that is stuck, while the case gets warmer"):
        fresh()
        begin("stuck", STUCK=20)
        running("stuck")
        time.sleep(25)
        assert works(), "steady is not stuck"
        put("thermal/thermal_zone1/temp", 41000)
        print(f"MEASURED stuck: gone after {gone(8):.1f} s")
        said("stuck", "does not move while")

    with subtest("without the network: the device ends it alone, and keeps the curve"):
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
            fresh()
            begin(name)
            running(name)
            time.sleep(3)
            tablet.succeed(how)
            print(f"MEASURED {name}: gone after {gone(limit):.1f} s")

    with subtest("it does not begin when something is wrong at the start"):
        for name, what, value in (("warm", "power/bat/temp", 451), ("battery", "power/usb/online", 0), ("dead", "power/bat/temp", "")):
            tablet.execute("systemctl stop dock-heat-watch.service")
            fresh()
            put(what, value)
            begin(f"not{name}")
            said(f"not{name}", "not begun")
            assert not left()

    with subtest("the curve has every reading"):
        curve = asker.succeed("cat /tmp/time.csv").splitlines()
        print("CASE curve:", curve[0], curve[5], curve[-1], len(curve))
        assert len(curve) > 8 and "31,1,60,Charging,1000,34,50" in curve[5].replace("31.0", "31")
        assert [l for l in curve if ",after," in l]
  '';
}

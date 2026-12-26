# The real files of launched work on one VM that is set up like a build
# server: oomd watches system.slice and the user slices, zram is on.
#
# `before` is the machine without the launch module, so the test also switches
# to it while a Nix build runs, as the rollout does.
{
  pkgs,
  launch,
  behindServices,
}:
let
  inherit (pkgs) lib;
  py = "${pkgs.python3}/bin/python3";
  # Holds <MB> of memory that does not compress away, in steps of <MB per second>.
  eat = pkgs.writeScript "eat" ''
    #!${py}
    import os, sys, time
    want, step = int(sys.argv[1]), int(sys.argv[2])
    kept, block = [], os.urandom(16 << 20)
    while len(kept) * 16 < want:
        kept.append(bytearray(block))
        time.sleep(16 / step)
    time.sleep(10000)
  '';
  spin = "${pkgs.coreutils}/bin/sha256sum /dev/zero /dev/zero /dev/zero";
  nixJob = pkgs.writeText "job.nix" ''
    { name, script }: derivation {
      inherit name;
      system = builtins.currentSystem;
      builder = "/bin/sh";
      args = [ "-c" script ];
      PATH = "/bin";
      __noChroot = true;
    }
  '';
in
pkgs.testers.runNixOSTest {
  name = "launch";
  globalTimeout = 2400;
  skipTypeCheck = true;
  nodes.machine = {
    virtualisation = {
      cores = 2;
      memorySize = 4096;
      diskSize = 6144;
    };
    # The test machine panics at an OOM kill, which is what this test is about.
    boot.kernel.sysctl."vm.panic_on_oom" = lib.mkForce 0;
    zramSwap.enable = true;
    systemd.oomd = {
      enable = true;
      enableSystemSlice = true;
      enableUserSlices = true;
    };
    users.users.simon = {
      isNormalUser = true;
      uid = 1000;
      linger = true;
    };
    nix.settings = {
      experimental-features = [ "nix-command" ];
      substituters = lib.mkForce [ ];
      sandbox = false;
      max-jobs = 2;
    };
    environment.etc."job.nix".source = nixJob;
    systemd.services.nix-daemon.serviceConfig = {
      MemoryHigh = "50%";
      MemoryMax = "60%";
    };
    system.switch.enable = true;
    specialisation.launch.configuration = {
      options.mountainous.memoryGuard.nixDaemon = {
        memoryHigh = lib.mkOption { type = lib.types.str; };
        memoryMax = lib.mkOption { type = lib.types.str; };
      };
      imports = [
        launch
        behindServices
      ];
      config = {
        mountainous.launch.builds = true;
        # Room to look at the caps before it starts again, on a busy machine too.
        systemd.services.launch-cap.serviceConfig.RestartSec = lib.mkForce 40;
        systemd.services.nix-daemon.serviceConfig = {
          MemoryHigh = lib.mkForce "infinity";
          MemoryMax = lib.mkForce "85%";
        };
      };
    };
  };

  testScript = ''
    import time

    CG = "/sys/fs/cgroup"
    USER = CG + "/user.slice/user-1000.slice/user@1000.service"

    def simon(cmd):
        return f"su simon -c 'export XDG_RUNTIME_DIR=/run/user/1000; {cmd}'"

    def run(name, cmd, kind="filler", slice="launch.slice", more=""):
        """Starts a run the way forgerie-launch does."""
        oom, weight, pref = ("100", "100", "avoid") if kind == "main" else ("1000", "idle", "none")
        machine.succeed(simon(
            f"systemd-run --user --scope --quiet --collect --unit={name} --slice={slice} "
            f"-p OOMPolicy=kill {more} -p CPUWeight={weight} -p ManagedOOMPreference={pref} "
            f"${pkgs.util-linux}/bin/choom -n {oom} -- {cmd} >/tmp/{name}.log 2>&1 &"
        ))
        machine.wait_until_succeeds(f"test -d {USER}/{slice}/{name}.scope")

    def alive(name, slice="launch.slice"):
        return machine.execute(f"grep -q 'populated 1' {USER}/{slice}/{name}.scope/cgroup.events")[0] == 0

    def gone(name, slice="launch.slice", timeout=240):
        machine.wait_until_fails(f"grep -q 'populated 1' {USER}/{slice}/{name}.scope/cgroup.events", timeout=timeout)

    def number(path):
        return int(machine.succeed(f"cat {path}").strip())

    def clean():
        machine.succeed(simon("systemctl --user stop \"*.scope\" || true"))
        machine.succeed("systemctl stop game service-load 2>/dev/null || true; systemctl reset-failed; sleep 3")

    def bystanders():
        assert alive("bystander", "app.slice"), "a chat ended"
        assert machine.succeed("systemctl show user@1000 -p MainPID --value").strip() == manager, "simon's systemd ended"

    def cpu(path):
        return int(machine.succeed(f"grep usage_usec {path}/cpu.stat").split()[1])

    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("user@1000.service")
    manager = machine.succeed("systemctl show user@1000 -p MainPID --value").strip()

    with subtest("a switch leaves a running Nix build alone"):
        machine.succeed(
            "(NIX_REMOTE=daemon nix-build --no-out-link /etc/job.nix --argstr name slow --argstr script "
            "'${pkgs.coreutils}/bin/sleep 45; echo done > $out' >/tmp/slow.log 2>&1; echo $? >/tmp/slow.exit) >/dev/null 2>&1 &"
        )
        machine.wait_until_succeeds("pgrep -f 'sleep 45'")
        out = machine.succeed("/run/current-system/specialisation/launch/bin/switch-to-configuration test 2>&1")
        print(out)
        machine.succeed("pgrep -f 'sleep 45'")
        machine.wait_until_succeeds("test -s /tmp/slow.exit", timeout=240)
        assert machine.succeed("cat /tmp/slow.exit").strip() == "0", machine.succeed("cat /tmp/slow.log")
        assert machine.succeed("systemctl show user@1000 -p MainPID --value").strip() == manager
        machine.wait_for_unit("launch-cap.service")
        # Builds that ran through the switch hold the daemon in its old place.
        # It moves at its next restart without one (docs/decisions/launched-work.md).
        machine.succeed("systemctl restart nix-daemon")
        place = machine.succeed("systemctl show nix-daemon -p ControlGroup --value")
        assert "/builds.slice/" in place, place

    # Stands for a chat: large and quiet, beside the launched runs.
    run("bystander", "${eat} 150 300", slice="app.slice")

    with subtest("settings are live"):
        run("probe", "${pkgs.coreutils}/bin/sleep 1000")
        # NixOS writes 80 % for every user slice; ours has to win.
        show = machine.succeed(simon("systemctl --user show launch.slice -p ManagedOOMMemoryPressureLimit -p ManagedOOMMemoryPressure -p MemorySwapMax -p CPUWeight"))
        print(show)
        assert "ManagedOOMMemoryPressureLimit=2147483648" in show or "50" in show, show
        assert "MemorySwapMax=0" in show and "CPUWeight=idle" in show, show
        machine.wait_until_succeeds("oomctl | grep -q 'user@1000.service/launch.slice'")
        # oomd would end all Nix builds at once.
        machine.fail("oomctl | grep -q '/builds.slice'")
        total = int(machine.succeed("awk '/MemTotal/{print $2*1024}' /proc/meminfo"))
        time.sleep(5)
        cap = number(f"{USER}/launch.slice/memory.max")
        free = int(machine.succeed("awk '/MemAvailable/{print $2*1024}' /proc/meminfo"))
        print(f"total {total>>20} cap {cap>>20} available {free>>20}")
        assert cap <= max(free, total // 20) + (64 << 20)
        machine.succeed(simon("systemctl --user stop probe.scope"))

    with subtest("a run that grows without end loses alone"):
        run("small", "${eat} 100 200", "main")
        run("hog", "${eat} 6000 400")
        gone("hog")
        assert alive("small"), "the main run ended with the filler"
        bystanders()
        machine.succeed(simon("systemctl --user stop small.scope || true"))

    with subtest("the kernel ends a small filler before a large main run"):
        run("main", "${eat} 2500 2000", "main")
        time.sleep(15)
        run("filler", "${eat} 6000 300")
        gone("filler")
        assert alive("main"), "the main run ended"
        bystanders()
        machine.succeed(simon("systemctl --user stop main.scope || true"))

    results = []

    def case(name, elsewhere, grow=0, seconds=150):
        """A main run and two fillers; then something else takes memory. Notes who ended."""
        for unit, mb, kind in (("main", 1000, "main"), ("filler1", 600, "filler"), ("filler2", 600, "filler")):
            run(unit, f"${eat} {mb + (2000 if grow else 0)} {grow or 1000}" if grow else f"${eat} {mb} 1000", kind)
        time.sleep(8)
        caps = [number(f"{USER}/launch.slice/memory.max") >> 20]
        machine.succeed(f"systemd-run --unit=elsewhere --slice=korri.slice ${eat} {elsewhere}")
        began, full = time.time(), None
        while time.time() - began < seconds:
            time.sleep(2)
            caps.append(number(f"{USER}/launch.slice/memory.max") >> 20)
            code, now = machine.execute("awk '$1==\"anon\"{n+=$2} NF==1{n+=$1} END{print int(n/1048576)}' /sys/fs/cgroup/korri.slice/elsewhere.service/memory.{stat,swap.current}")
            if full is None and now.strip() and int(now) > 1950:
                full = round(time.time() - began)
                seconds = full + 25
        ended = [u for u in ("main", "filler1", "filler2") if not alive(u)]
        if machine.execute("systemctl is-active elsewhere")[0] != 0:
            ended.append("elsewhere")
        free = machine.succeed("awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo").strip()
        line = f"CASE {name}: taken after {full} s; ended {ended or 'nobody'}; free at the end {free} MB; caps {caps}"
        print(line)
        results.append(line)
        print(machine.succeed("journalctl --no-pager -b | grep -E 'Killed (process|/)|oom-kill:' | cut -c1-260 | tail -6; true"))
        assert "main" not in ended and "elsewhere" not in ended, line
        bystanders()
        machine.succeed(simon("systemctl --user stop main.scope filler1.scope filler2.scope || true"))
        machine.succeed("systemctl stop elsewhere; sleep 4")
        return ended

    with subtest("half of the memory elsewhere at once, runs that hold their memory"):
        case("sudden, steady runs", "2048 8000")

    with subtest("half of the memory elsewhere at once, runs that grow"):
        assert case("sudden, growing runs", "2048 8000", grow=30)

    with subtest("half of the memory elsewhere, slowly"):
        case("slow, steady runs", "2048 50")

    with subtest("without launch-cap a fixed cap stays"):
        slice = f"{USER}/launch.slice/memory.max"
        run("probe", "${pkgs.coreutils}/bin/sleep 1000")
        fixed = total * 85 // 100
        machine.succeed("systemctl kill -s KILL launch-cap")
        # systemd rounds to pages.
        machine.wait_until_succeeds(f"test $(( {fixed} - $(cat {slice}) )) -le 4096 && test $(( $(cat {slice}) - {fixed} )) -le 4096", timeout=35)
        machine.wait_until_succeeds(f"test $(cat {slice}) -gt {fixed}", timeout=120)
        machine.succeed("systemctl stop launch-cap")
        assert abs(number(slice) - fixed) <= 4096
        machine.succeed(simon("systemctl --user stop probe.scope || true"))
        case("sudden, launch-cap dead", "2048 8000")
        case("sudden, launch-cap dead, growing runs", "2048 8000", grow=30)
        machine.succeed("systemctl start launch-cap")
        time.sleep(3)

    run("main", "${eat} 1000 1000", "main")
    time.sleep(5)
    with subtest("a Nix build that grows without end fails alone, beside a main run"):
        daemon = machine.succeed("systemctl show nix-daemon -p MainPID --value").strip()
        machine.succeed(
            "(NIX_REMOTE=daemon nix-build --no-out-link /etc/job.nix --argstr name quiet --argstr script "
            "'${pkgs.coreutils}/bin/sleep 60; echo done > $out' >/tmp/quiet.log 2>&1; echo $? >/tmp/quiet.exit) >/dev/null 2>&1 &"
        )
        out = machine.fail("NIX_REMOTE=daemon timeout 400 nix-build --no-out-link /etc/job.nix --argstr name hog --argstr script '${eat} 6000 200' 2>&1")
        print(out)
        print(machine.succeed("journalctl -u systemd-oomd --no-pager | tail -5; journalctl -k --no-pager | grep -i 'killed process' | tail -5"))
        assert alive("main"), "the main run ended for a Nix build"
        bystanders()
        machine.wait_until_succeeds("test -s /tmp/quiet.exit", timeout=240)
        print("other build:", machine.succeed("cat /tmp/quiet.exit /tmp/quiet.log"))
        assert machine.succeed("cat /tmp/quiet.exit").strip() == "0", "the other Nix build ended too"
        assert machine.succeed("systemctl show nix-daemon -p MainPID --value").strip() == daemon
        machine.succeed(simon("systemctl --user stop main.scope || true"))

    with subtest("a run that stalls is ended by oomd, alone"):
        run("steady", "${eat} 100 300", "main")
        # Held far below what it wants, and without swap, it only waits.
        run("staller", "${eat} 600 300", more="-p MemoryHigh=64M")
        try:
            gone("staller", timeout=150)
        finally:
            print(machine.succeed(f"cat {USER}/launch.slice/memory.pressure; journalctl -u systemd-oomd --no-pager | tail -5"))
        machine.succeed("journalctl -b --no-pager | grep -E \"staller.scope: systemd-oomd killed\"")
        assert alive("steady"), "the main run ended"
        bystanders()
        clean()
        run("bystander", "${eat} 150 300", slice="app.slice")

    with subtest("who gets the cores"):
        run("busy", "${spin}", "main")
        run("busyfiller", "${spin}")
        machine.succeed(
            "NIX_REMOTE=daemon nix-build --no-out-link /etc/job.nix --argstr name busy --argstr script '${spin}' >/dev/null 2>&1 &"
        )
        machine.wait_until_succeeds("test $(pgrep -fc '^[^ ]*sha256sum /dev/zero') -ge 3", timeout=120)

        def shares(paths, seconds=15):
            a = {k: cpu(p) for k, p in paths.items()}
            time.sleep(seconds)
            b = {k: cpu(p) for k, p in paths.items()}
            spent = {k: b[k] - a[k] for k in a}
            whole = sum(spent.values())
            return {k: round(100 * v / whole, 1) for k, v in spent.items()}

        # One spinner a job would leave a core to the next one, so give each class two.
        run("busy2", "${spin}", "main")
        machine.succeed("NIX_REMOTE=daemon nix-build --no-out-link /etc/job.nix --argstr name busy2 --argstr script '${spin}' >/dev/null 2>&1 &")
        time.sleep(3)
        paths = {
            "main": f"{USER}/launch.slice/busy.scope",
            "main2": f"{USER}/launch.slice/busy2.scope",
            "filler": f"{USER}/launch.slice/busyfiller.scope",
            "nix": f"{CG}/builds.slice",
        }
        alone = shares(paths)
        print("shares, builds only:", alone)
        # A main run asks the Nix daemon too: it has to answer while runs and
        # a build fill every core.
        began = time.time()
        machine.succeed("for i in 1 2 3 4 5; do NIX_REMOTE=daemon nix-store -q --hash /run/current-system >/dev/null; done")
        print(f"shares: five questions to a busy Nix daemon took {time.time() - began:.1f} s")
        assert time.time() - began < 30
        # Two spinners on two cores leave gaps when the kernel moves them; the
        # idle filler took 2 to 19 % of the machine there.
        assert alone["main"] + alone["main2"] > 70 and alone["nix"] < 10, alone
        # A game or a stream on a server.
        for n in (1, 2):
            machine.succeed(f"systemd-run --unit=game{n} --slice=korri.slice ${spin}")
        time.sleep(3)
        beside = shares({**paths, "game": f"{CG}/korri.slice"})
        print("shares, beside a game:", beside)
        assert beside["game"] > 85, beside
        machine.succeed("systemctl stop game1 game2")
        # A chat or another program of simon's.
        for n in (1, 2):
            run(f"chat{n}", "${spin}", "main", slice="app.slice")
        time.sleep(3)
        chat = shares({**paths, "chat": f"{USER}/app.slice"})
        print("shares, beside simon's programs:", chat)
        assert chat["chat"] > 90, chat
  '';
}

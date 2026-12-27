# A builder that runs out of memory during a build: the result does not count,
# nobody can use it, and the next try is a good one. `bare` is the same machine
# without the hooks, and shows that the danger is real. `slow` has a hook that
# takes its time, so that it can be ended in the middle. `sender` lets `builder`
# build.
{ pkgs, whole }:
let
  inherit (pkgs) lib;
  keys = import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs;
  jobs = pkgs.writeText "jobs.nix" ''
    { salt, seconds ? "60", top ? false }:
    let
      busybox = "''${builtins.storePath "${pkgs.pkgsStatic.busybox}"}/bin/busybox";
      make = name: script: derivation { inherit name; system = builtins.currentSystem; builder = busybox; args = [ "sh" "-c" script ]; };
      result = make "result-''${salt}" "if ''${busybox} sleep ''${seconds}; then echo yes > $out; else echo NO > $out; fi";
    in
    if top then make "top-''${salt}" "read x < ''${result}; echo $x > $out" else result
  '';
  small = pkgs.writeText "small.nix" ''
    { salt }: builtins.genList (n: derivation {
      name = "small-''${toString n}-''${salt}"; system = builtins.currentSystem; builder = "/bin/sh"; args = [ "-c" "echo x > $out" ];
    }) 40
  '';
  common = {
    nix.settings = {
      experimental-features = [ "nix-command" ];
      substituters = lib.mkForce [ ];
      max-jobs = 4;
    };
    virtualisation.writableStore = true;
    virtualisation.memorySize = 1536;
    virtualisation.cores = 2;
    system.extraDependencies = [ pkgs.pkgsStatic.busybox ];
    users.users.simon = {
      isNormalUser = true;
      linger = true;
    };
  };
in
pkgs.testers.runNixOSTest {
  name = "whole-builds";
  skipLint = true;
  skipTypeCheck = true;
  globalTimeout = 1500;
  nodes.bare = common;
  nodes.builder = {
    imports = [
      common
      whole
    ];
    services.openssh.enable = true;
    users.users.root.openssh.authorizedKeys.keys = [ keys.snakeOilEd25519PublicKey ];
  };
  nodes.slow =
    { config, ... }:
    {
      imports = [
        common
        (
          { pkgs, ... }:
          let
            hooks = whole { inherit pkgs; };
          in
          hooks
          // {
            nix.settings = hooks.nix.settings // {
              post-build-hook = pkgs.writeShellScript "slow-after" "${pkgs.coreutils}/bin/sleep 7; exec ${hooks.nix.settings.post-build-hook}";
            };
          }
        )
      ];
    };
  nodes.sender = {
    imports = [
      common
      whole
    ];
    programs.ssh.extraConfig = "StrictHostKeyChecking no";
    nix.distributedBuilds = true;
    nix.buildMachines = [
      {
        hostName = "builder";
        protocol = "ssh-ng";
        sshUser = "root";
        sshKey = "/root/key";
        system = pkgs.stdenv.hostPlatform.system;
        maxJobs = 2;
      }
    ];
  };
  testScript = ''
    import time
    start_all()
    for m in (bare, builder, slow, sender):
        m.wait_for_unit("multi-user.target")

    def begin(m, salt, seconds, more=""):
        m.succeed(f"su - simon -c 'setsid sh -c \"nix build -f ${jobs} --argstr salt {salt} --argstr seconds {seconds} {more} --no-link > /tmp/{salt} 2>&1; echo code \\$? >> /tmp/{salt}\" >/dev/null 2>&1 &'")
        m.wait_until_succeeds(f"pgrep -f '[b]usybox sleep {seconds}$'", timeout=60)
        time.sleep(1)

    def result(m, salt, name="result"):
        m.wait_until_succeeds(f"grep -q '^code' /tmp/{salt}", timeout=60)
        time.sleep(1)
        entry = m.succeed(f"${pkgs.sqlite}/bin/sqlite3 /nix/var/nix/db/db.sqlite \"select count(*) from ValidPaths where path like '%-{name}-{salt}'\"").strip()
        code, out = m.execute(f"cat /nix/store/*-{name}-{salt}")
        said = m.succeed(f"tail -1 /tmp/{salt}").strip()
        print(f"CASE {m.name} {salt} {name}: {out.strip() if code == 0 else 'nothing'}, entries {entry}, {said}")
        # A refused result leaves its files, for those who have them open. What Nix gives out is what is registered.
        return (out.strip() if code == 0 and entry != "0" else None), entry, said

    def oom(m, seconds):
        m.succeed(f"P=$(pgrep -f '[b]usybox sleep {seconds}$' | tail -1); echo 1000 > /proc/$P/oom_score_adj; echo f > /proc/sysrq-trigger")

    with subtest("without the hooks the wrong result counts as good"):
        begin(bare, "danger", 60)
        oom(bare, 60)
        assert result(bare, "danger") == ("NO", "1", "code 0")

    with subtest("with them it never does"):
        for n in range(5):
            begin(builder, f"oom{n}", 60 + n)
            oom(builder, 60 + n)
            assert result(builder, f"oom{n}") == (None, "0", "code 1")

    with subtest("nor what would be built from it"):
        begin(builder, "chain", 70, "--arg top true")
        oom(builder, 70)
        assert result(builder, "chain") == (None, "0", "code 1")
        assert result(builder, "chain", "top")[:2] == (None, "0")

    with subtest("the same build again is a new one, and good"):
        builder.succeed("rm /tmp/oom0")
        begin(builder, "short", 4)
        oom(builder, 4)
        assert result(builder, "short")[0] is None
        begin(builder, "short", 4)
        assert result(builder, "short") == ("yes", "1", "code 0")

    with subtest("kills for memory elsewhere on the machine spoil nothing"):
        # As the launcher's own tests cause them, in the user's groups: 20 of them during one build.
        begin(builder, "elsewhere", 25)
        for n in range(20):
            builder.succeed("systemd-run --quiet --user -M simon@ --unit=outside --collect -p OOMScoreAdjust=1000 ${pkgs.coreutils}/bin/sleep 999")
            # Only once it is the sleep itself, with its score.
            builder.wait_until_succeeds("grep -qx 1000 /proc/$(pgrep -x -f '[^ ]*/sleep 999')/oom_score_adj", timeout=10)
            builder.succeed("echo f > /proc/sysrq-trigger")
            builder.wait_until_fails("pgrep -f '[s]leep 999$'", timeout=10)
        kills = int(builder.succeed("awk '$1 == \"oom_kill\" { print $2 }' /sys/fs/cgroup/user.slice/memory.events"))
        print("MEASURED kills elsewhere:", kills)
        assert kills >= 20
        assert result(builder, "elsewhere") == ("yes", "1", "code 0")

    with subtest("a restart of the daemon cuts nothing off"):
        begin(builder, "restart", 12)
        builder.succeed("systemctl restart nix-daemon")
        assert result(builder, "restart") == ("yes", "1", "code 0")

    def valid(m, salt, name="result"):
        return m.succeed(f"${pkgs.sqlite}/bin/sqlite3 /nix/var/nix/db/db.sqlite \"select count(*) from ValidPaths where path like '%-{name}-{salt}'\"").strip()

    notes = lambda m: m.succeed("find /var/lib/nix-whole-builds -name '*.drv' | wc -l").strip()

    with subtest("--rebuild of a good path, and a kill during it: the path stays, whole and in place"):
        begin(builder, "held", 5)
        assert result(builder, "held") == ("yes", "1", "code 0")
        path = builder.succeed("ls -d /nix/store/*-result-held").strip()
        builder.succeed(f"systemd-run --unit=reader ${pkgs.runtimeShell} -c 'exec 3< {path}; ${pkgs.coreutils}/bin/sleep 60; ${pkgs.coreutils}/bin/cat <&3 > /tmp/read'")
        inode = builder.succeed(f"stat -c %i {path}")
        builder.succeed("rm /tmp/held")
        # The kill hits the build beside it: so this one comes out the same, and its hook gets the path that was there.
        begin(builder, "beside", 44)
        begin(builder, "held", 5, "--rebuild -L")
        oom(builder, 44)
        got = result(builder, "held")
        print("CASE rebuild says:", builder.succeed("tail -5 /tmp/held"))
        assert got[:2] == ("yes", "1"), got
        assert "was there before this build and stays" in builder.succeed("cat /tmp/held")
        assert result(builder, "beside")[1] == "0"
        assert builder.succeed(f"stat -c %i {path}") == inode

    with subtest("a build on another machine: a kill here long ago says nothing about it"):
        sender.succeed("install -m 600 ${keys.snakeOilEd25519PrivateKey} /root/key")
        sender.succeed("su - simon -c 'setsid sh -c \"nix build -f ${jobs} --argstr salt own --argstr seconds 30 --builders \\\"\\\" --no-link > /tmp/own 2>&1; echo code \\$? >> /tmp/own\" > /dev/null 2>&1 &'")
        sender.wait_until_succeeds("pgrep -f '[b]usybox sleep 30$'", timeout=60)
        oom(sender, 30)
        assert result(sender, "own")[0] is None
        sender.succeed("su - simon -c 'nix build -f ${jobs} --argstr salt sent --argstr seconds 2 --max-jobs 0 --no-link > /tmp/sent 2>&1; echo code $? >> /tmp/sent'")
        assert result(sender, "sent") == ("yes", "1", "code 0"), sender.succeed("cat /tmp/sent")
        assert "on 'ssh-ng://root@builder'" in sender.succeed("cat /tmp/sent")
        # And the machine that built it does refuse.
        begin_there = "su - simon -c 'setsid nix build -f ${jobs} --argstr salt sentbad --argstr seconds 31 --max-jobs 0 --no-link > /tmp/sentbad 2>&1 &'"
        sender.succeed(begin_there)
        builder.wait_until_succeeds("pgrep -f '[b]usybox sleep 31$'", timeout=60)
        time.sleep(1)
        oom(builder, 31)
        time.sleep(8)
        assert valid(sender, "sentbad") == "0" and valid(builder, "sentbad") == "0"

    def slow_hook(salt, seconds, kill):
        # The hook of the case before.
        slow.wait_until_fails("pgrep -f '[s]leep 7$'", timeout=30)
        begin(slow, salt, seconds)
        if kill:
            oom(slow, seconds)
        slow.wait_until_succeeds("pgrep -f '[s]leep 7$'", timeout=30)

    with subtest("the hook is killed: the next build of this machine judges the result"):
        slow_hook("hookkill", 40, True)
        slow.succeed("pkill -KILL -f '[s]low-after'; pkill -KILL -f '[s]leep 7$'; true")
        slow.wait_until_succeeds("grep -q '^code' /tmp/hookkill", timeout=30)
        time.sleep(1)
        print("CASE hook killed, right after:", valid(slow, "hookkill"), "entry,", notes(slow), "note;", slow.succeed("tail -2 /tmp/hookkill"))
        slow.succeed("su - simon -c 'nix build -f ${jobs} --argstr salt next1 --argstr seconds 1 --no-link'")
        assert valid(slow, "hookkill") == "0" and valid(slow, "next1") == "1" and notes(slow) == "0"

    with subtest("the asker leaves just then: the daemon's next start judges it"):
        slow_hook("left", 41, True)
        slow.succeed("pkill -KILL -u simon -f '[n]ix build'")
        time.sleep(3)
        print("CASE asker gone, right after:", valid(slow, "left"), "entry,", notes(slow), "note")
        slow.succeed("systemctl restart nix-daemon")
        assert valid(slow, "left") == "0" and notes(slow) == "0"

    with subtest("a good one whose hook was killed stays, though a kill came later"):
        slow_hook("goodleft", 3, False)
        slow.succeed("pkill -KILL -u simon -f '[n]ix build'")
        time.sleep(3)
        assert valid(slow, "goodleft") == "1" and notes(slow) == "1"
        begin(slow, "later", 42)
        oom(slow, 42)
        slow.wait_until_succeeds("grep -q '^code 1' /tmp/later", timeout=60)
        slow.succeed("systemctl restart nix-daemon")
        assert valid(slow, "goodleft") == "1" and valid(slow, "later") == "0" and notes(slow) == "0"

    with subtest("the machine loses its power in that moment"):
        slow_hook("power", 43, True)
        slow.succeed("sync")
        slow.crash()
        slow.start()
        slow.wait_for_unit("multi-user.target")
        print("CASE power, right after:", valid(slow, "power"), "entry,", notes(slow), "note")
        slow.succeed("su - simon -c 'nix store info'")
        assert valid(slow, "power") == "0", slow.succeed("journalctl -u nix-daemon --no-pager | tail -5")

    with subtest("a build that fails leaves no note for long"):
        builder.execute("su - simon -c 'nix build --impure --no-link --expr \"derivation { name = \\\"f\\\"; system = builtins.currentSystem; builder = \\\"/bin/sh\\\"; args = [ \\\"-c\\\" \\\"exit 3\\\" ]; }\"'")
        builder.succeed("su - simon -c 'nix build -f ${jobs} --argstr salt next2 --argstr seconds 1 --no-link'")
        assert notes(builder) == "0", builder.succeed("find /var/lib/nix-whole-builds")

    with subtest("what it costs"):
        times = {}
        for m in (bare, builder):
            began = time.time()
            m.succeed("su - simon -c 'nix build -f ${small} --argstr salt a --no-link'")
            times[m.name] = time.time() - began
        print(f"MEASURED 40 builds of nothing: {times['bare']:.1f} s without, {times['builder']:.1f} s with the hooks")
  '';
}

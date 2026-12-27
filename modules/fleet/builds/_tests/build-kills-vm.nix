# Real kills for memory in real builds, and a stand-in that writes down what would be sent.
{ pkgs, kills }:
let
  inherit (pkgs) lib;
  busybox = "${pkgs.pkgsStatic.busybox}/bin/busybox";
  # `after`: what the shell does when its tool was ended.
  job = pkgs.writeText "job.nix" ''
    { salt, seconds, after }: derivation {
      name = "result-''${salt}";
      system = builtins.currentSystem;
      builder = "''${builtins.storePath "${pkgs.pkgsStatic.busybox}"}/bin/busybox";
      args = [ "sh" "-c" "if ''${builtins.storePath "${pkgs.pkgsStatic.busybox}"}/bin/busybox sleep ''${seconds}; then echo yes > $out; else ''${after}; fi" ];
    }
  '';
  notify = pkgs.writeShellScript "notify" ''[ ! -e /run/no-net ] || exit 1; printf '%s\n%s\n' "$1" "$2" >> /var/lib/build-kills/sent'';
in
pkgs.testers.runNixOSTest {
  name = "build-kills";
  globalTimeout = 900;
  skipLint = true;
  skipTypeCheck = true;
  nodes.machine = {
    imports = [
      (kills {
        group = "/system.slice/nix-daemon.service";
        inherit notify;
      })
    ];
    nix.settings = {
      experimental-features = [ "nix-command" ];
      substituters = lib.mkForce [ ];
      max-jobs = 4;
    };
    virtualisation.writableStore = true;
    system.extraDependencies = [
      pkgs.pkgsStatic.busybox
      job
    ];
    users.users.simon = {
      isNormalUser = true;
      uid = 1000;
      linger = true;
    };
  };
  testScript = ''
    import time
    machine.wait_for_unit("build-kills.service")
    machine.wait_for_unit("nix-daemon.socket")
    machine.wait_until_succeeds("pgrep -f '[j]ournalctl --follow'")

    def begin(salt, seconds, after):
        # A file of its own, so that no shell on the way reads the words.
        machine.succeed(f"cat > /tmp/{salt}.sh <<'E'\nnix build -f ${job} --argstr salt {salt} --argstr seconds {seconds} --argstr after '{after}' --no-link > /tmp/{salt} 2>&1\necho code $? >> /tmp/{salt}\nE")
        machine.succeed(f"su - simon -c 'setsid sh /tmp/{salt}.sh > /dev/null 2>&1 &'")
        machine.wait_until_succeeds(f"pgrep -f '[b]usybox sleep {seconds}$'", timeout=60)
        time.sleep(1)

    def oom(seconds):
        machine.succeed(f"P=$(pgrep -f '[b]usybox sleep {seconds}$' | tail -1); echo 1000 > /proc/$P/oom_score_adj; echo f > /proc/sysrq-trigger")

    def sent():
        return machine.succeed("cat /var/lib/build-kills/sent 2>/dev/null || true").splitlines()

    ended = lambda salt: machine.wait_until_succeeds(f"grep -q '^code' /tmp/{salt}", timeout=90)
    judged = lambda n: machine.wait_until_succeeds(f"test $(journalctl -u build-kills -o cat | grep -c 'of build user') -ge {n}", timeout=90)

    with subtest("a build that ends well with the wrong result: one message, with its name and the way to compare"):
        begin("bad", 60, "${busybox} sleep 3; echo NO > $out")
        oom(60)
        judged(1)
        print("CASE", sent())
        assert "code 0" in machine.succeed("cat /tmp/bad")
        assert len(sent()) == 2 and sent()[0] == "A Nix build may be wrong: result-bad", sent()
        assert "the kernel ended busybox" in sent()[1] and "result-bad.drv^*" in sent()[1] and "could not be seen" not in sent()[1], sent()
        out = machine.execute(sent()[1].split(": ", 1)[1] + " 2>&1")[1]
        print("CASE the command in it:", out)
        assert "may not be deterministic" in out

    with subtest("a build that fails is no case, also when another one ends well beside it"):
        begin("beside", 8, "exit 1")
        begin("fails", 61, "exit 1")
        oom(61)
        ended("fails"); ended("beside")
        judged(2)
        assert "code 1" in machine.succeed("cat /tmp/fails") and "code 0" in machine.succeed("cat /tmp/beside")
        assert len(sent()) == 2, sent()

    with subtest("the shell ends at once: the case is not lost"):
        begin("quick", 62, "echo NO > $out")
        oom(62)
        judged(3)
        print("CASE quick:", sent()[2:])
        assert len(sent()) == 4 and "result-quick" in sent()[2], sent()

    with subtest("a kill outside of the builds is none of its business"):
        machine.succeed("systemd-run --quiet --user -M simon@ --unit=outside --collect -p OOMScoreAdjust=1000 ${pkgs.coreutils}/bin/sleep 999")
        machine.wait_until_succeeds("grep -qx 1000 /proc/$(pgrep -x -f '[^ ]*/sleep 999')/oom_score_adj", timeout=10)
        machine.succeed("echo f > /proc/sysrq-trigger")
        time.sleep(5)
        assert len(sent()) == 4

    with subtest("no network: the message waits, and goes out once"):
        machine.succeed("touch /run/no-net")
        begin("later", 63, "${busybox} sleep 2; echo NO > $out")
        oom(63)
        machine.wait_until_succeeds("grep -q result-later /var/lib/build-kills/unsent.json", timeout=90)
        machine.succeed("rm /run/no-net")
        machine.wait_until_succeeds("grep -q result-later /var/lib/build-kills/sent", timeout=120)
        time.sleep(3)
        assert len(sent()) == 6 and machine.succeed("cat /var/lib/build-kills/unsent.json") == "[]", sent()

    with subtest("it was not there: it catches up, and says nothing twice"):
        machine.succeed("systemctl restart build-kills")
        time.sleep(4)
        assert len(sent()) == 6
        machine.succeed("systemctl stop build-kills")
        begin("missed", 64, "${busybox} sleep 1; echo NO > $out")
        oom(64)
        ended("missed")
        machine.succeed("systemctl start build-kills")
        machine.wait_until_succeeds("grep -q result-missed /var/lib/build-kills/sent", timeout=60)
        print("CASE missed:", sent()[6:], machine.succeed("systemctl show build-kills -p MemoryPeak"))
        assert len(sent()) == 8 and "could not be seen" in sent()[7], sent()
  '';
}

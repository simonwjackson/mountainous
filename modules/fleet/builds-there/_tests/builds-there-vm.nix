# The agents' `nix build` on a machine that builds nothing:
#   chat          - an agent without rights at the Nix daemon, the real front.
#   one, two      - builders that offer their results signed, two jobs each.
{ pkgs, buildsThere }:
let
  inherit (pkgs) lib;
  keys = import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs;
  system = pkgs.stdenv.hostPlatform.system;
  names = [
    "one"
    "two"
  ];
  # Only for this test.
  signing =
    name:
    pkgs.runCommand "signing-${name}" { nativeBuildInputs = [ pkgs.nix ]; } ''
      mkdir $out
      export HOME=$TMPDIR NIX_STATE_DIR=$TMPDIR/state NIX_STORE_DIR=$TMPDIR/store
      nix-store --generate-binary-cache-key ${name}-1 $out/secret $out/public
    '';
  # `tool` is what a compiler is to a real build.
  jobs = pkgs.writeText "jobs.nix" ''
    { salt, code ? "0", tools ? salt, seconds ? "0" }:
    let
      make = name: script: derivation {
        inherit name;
        system = builtins.currentSystem;
        builder = "/bin/sh";
        args = [ "-c" script ];
      };
      tool = make "tool-''${tools}" "echo tool > $out";
    in
    make "result-''${salt}" "read x < ''${tool}; echo built-once; ${pkgs.coreutils}/bin/sleep ''${seconds}; echo result > $out; exit ''${code}"
  '';
  status = pkgs.writeShellScriptBin "forgerie-launch" "exec cat /run/status.json";
  common = {
    nix.settings = {
      experimental-features = [ "nix-command" ];
      substituters = lib.mkForce [ ];
      sandbox = false;
    };
    networking.firewall.enable = false;
    virtualisation.writableStore = true;
    virtualisation.memorySize = 1024;
    system.extraDependencies = map signing names;
    programs.ssh.extraConfig = "StrictHostKeyChecking no";
  };
  builder =
    name:
    { ... }:
    {
      imports = [ common ];
      services.openssh.enable = true;
      users.users.simon = {
        isNormalUser = true;
        extraGroups = [ "wheel" ];
        openssh.authorizedKeys.keys = [ keys.snakeOilEd25519PublicKey ];
      };
      nix.settings.trusted-users = [ "@wheel" ];
      nix.settings.trusted-public-keys = map (name: lib.fileContents "${signing name}/public") names;
      services.harmonia.cache = {
        enable = true;
        signKeyPaths = [ "${signing name}/secret" ];
      };
    };
in
pkgs.testers.runNixOSTest {
  name = "builds-there";
  skipLint = true;
  skipTypeCheck = true;
  nodes.one = builder "one";
  nodes.two = builder "two";
  nodes.chat = {
    imports = [
      common
      (buildsThere (
        map (name: {
          inherit name;
          ssh = "simon@${name}";
          systems = [ system ];
          features = [ ];
          maxJobs = 2;
          results = "http://${name}:5000";
        }) names
      ))
    ];
    users.users.agent = {
      isNormalUser = true;
      packages = [ status ];
    };
    mountainous.buildsThere.users = [ "agent" ];
    nix.settings = {
      max-jobs = 0;
      trusted-substituters = map (name: "http://${name}:5000") names;
      trusted-public-keys = map (name: lib.fileContents "${signing name}/public") names;
    };
  };

  testScript = ''
    import json, re, time
    start_all()
    for b in (one, two):
        b.wait_for_unit("sshd.service")
        b.wait_for_unit("harmonia.socket")
    chat.wait_for_unit("multi-user.target")
    chat.succeed("install -d -m 700 -o agent /home/agent/.ssh; install -m 600 -o agent ${keys.snakeOilEd25519PrivateKey} /home/agent/.ssh/id_ed25519")

    with subtest("the choice and the words, without a machine"):
        print(chat.succeed("${pkgs.python3}/bin/python3 ${./test_nix_build_there.py} ${../nix-build-there.py} 2>&1"))

    def machine(name, used=5, waiting=0, on=True, speed=1000, reach="ok"):
        return {"machine": name, "reach": reach, "roles": ["build"], "accepts": {"on": on}, "hot": None,
                "cpu": {"used_pct": used, "threads": 4}, "speed": {"all": speed},
                "runs": [{"state": "waiting"}] * waiting}

    def says(*machines):
        chat.succeed(f"cat >/run/status.json <<'E'\n{json.dumps(machines)}\nE")

    def build(salt, more="--no-link", front=""):
        code, out = chat.execute(f"su - agent -c '{front} nix build -f ${jobs} --argstr salt {salt} {more}' 2>/tmp/err")
        err = chat.succeed("cat /tmp/err")
        print(code, out, err)
        return code, out, err

    def where(name):
        return [m.name for m in (one, two, chat) if m.execute(f"ls -d /nix/store/*-{name} 2>/dev/null")[0] == 0]

    with subtest("a machine with room comes before one with a line"):
        says(machine("one", used=99, waiting=4, speed=9000), machine("two"))
        code, out, err = build("room")
        assert code == 0 and where("result-room") == ["two"] and where("tool-room") == ["two"]

    with subtest("between two with room, the one that has the inputs"):
        says(machine("one", speed=1), machine("two", speed=9000))
        one.succeed("nix-build --no-out-link ${jobs} --argstr salt x --argstr tools shared")
        assert where("tool-shared") == ["one"]
        assert build("inputs", "--argstr tools shared --no-link")[0] == 0
        assert where("result-inputs") == ["one"], where("result-inputs")
        assert build("fast")[0] == 0 and where("result-fast") == ["two"]

    with subtest("what one builder has built, another fetches and does not build again"):
        one.succeed("nix-build --no-out-link ${jobs} --argstr salt y --argstr tools once")
        says(machine("one", used=95), machine("two"))
        code, out, err = build("reuse", "--argstr tools once --no-link")
        assert code == 0 and "nix build: on two" in err, err
        assert re.search(r"copying path '\S+-tool-once' from 'http://one:5000'", err), err
        assert "tool-once.drv'..." not in err, err

    with subtest("a result that is asked for comes back alone"):
        code, out, err = build("taken", "--no-link --print-out-paths")
        assert code == 0 and re.fullmatch(r"/nix/store/\w{32}-result-taken", out.strip()), out
        assert "chat" in where("result-taken") and "chat" not in where("tool-taken")
        code, out, err = build("linked", "-o /home/agent/linked")
        assert code == 0 and chat.succeed("cat /home/agent/linked").strip() == "result"
        assert build("taken", "--no-link --print-out-paths")[0] == 0

    with subtest("a build that fails keeps its code and is not tried elsewhere"):
        code, out, err = build("bad", "--argstr code 3 --no-link -L")
        assert code == 1 and err.count("building '") <= 2 and err.count("nix build: on ") == 1, err

    with subtest("no more jobs on a builder than it takes; the next one, then a wait"):
        says(machine("one"), machine("two", speed=9000))
        for n in range(5):
            chat.succeed(f"su - agent -c 'setsid sh -c \"nix build -f ${jobs} --argstr salt many{n} --argstr seconds 12 --no-link 2>/tmp/many{n}; echo \\$? >/tmp/many{n}.code\" >/dev/null 2>&1 &'")
            time.sleep(1.5)
        time.sleep(4)
        running = {m.name: int(m.succeed("pgrep -fc '^[^ ]*sleep 12$' || true")) for m in (one, two)}
        print("MEASURED five commands at once:", running, chat.succeed("cat /tmp/many4"))
        assert running == {"one": 2, "two": 2}, running
        assert "every builder is full" in chat.succeed("cat /tmp/many4")
        chat.wait_until_succeeds("test $(cat /tmp/many?.code | grep -cx 0) = 5")

    with subtest("a command that is stopped stops its build"):
        chat.succeed("su - agent -c 'setsid nix build -f ${jobs} --argstr salt stop --argstr seconds 300 --no-link >/dev/null 2>&1 &'")
        two.wait_until_succeeds("pgrep -f '^[^ ]*sleep 300$'")
        chat.succeed("pkill -KILL -f nix-build-there.py")
        two.wait_until_fails("pgrep -f '^[^ ]*sleep 300$'")

    with subtest("the builder's own gate is shut: the next one"):
        gate = "/home/simon/.nix-profile/bin/nix-builder-gate"
        two.succeed(f"mkdir -p $(dirname {gate}); printf '#!/bin/sh\\necho \\047{{\"accepting\": false}}\\047\\n' > {gate}; chmod +x {gate}; chown -R simon /home/simon/.nix-profile")
        assert '"accepting": false' in two.succeed("su - simon -c 'nix-builder-gate status --json'")
        says(machine("two", speed=9000), machine("one", used=60))
        code, out, err = build("gate")
        assert code == 0 and "takes no builds now" in err and where("result-gate") == ["one"], err
        two.succeed("rm -r /home/simon/.nix-profile")

    with subtest("a file that changes during the build: the result of the start, and it says so"):
        says(machine("two"))
        chat.succeed("cp ${jobs} /home/agent/edit.nix; chown agent /home/agent/edit.nix; chmod u+w /home/agent/edit.nix")
        chat.succeed("(setsid sh -c 'sleep 6; sed -i s/result-/other-/ /home/agent/edit.nix' >/dev/null 2>&1 &)")
        code, out = chat.execute("su - agent -c 'nix build -f /home/agent/edit.nix --argstr salt edit --argstr seconds 12 --no-link --print-out-paths' 2>/tmp/err")
        err = chat.succeed("cat /tmp/err")
        print(code, out, err)
        chat.succeed("grep -q other- /home/agent/edit.nix")
        assert code == 0 and out.strip().endswith("-result-edit") and "files changed during the build" in err, err

    with subtest("an answer that it cannot read: the plain command, without a traceback"):
        chat.succeed("echo '[{\"machine\": \"two\", \"roles\": [\"build\"]}]' > /run/status.json")
        code, out, err = build("strange")
        assert "the plain command goes on" in err and "Traceback" not in err, err

    with subtest("another builder's store does not answer: this one builds it itself"):
        one.succeed("nix-build --no-out-link ${jobs} --argstr salt z --argstr tools silent")
        says(machine("one", used=95), machine("two"))
        one.succeed("for f in iptables ip6tables; do ${pkgs.iptables}/bin/$f -I INPUT -p tcp --dport 5000 -j DROP; done")
        began = time.time()
        code, out, err = build("silent", "--argstr tools silent --no-link")
        print(f"MEASURED a store that does not answer: code {code}, {time.time() - began:.0f} s")
        assert time.time() - began < 50, "it waited longer than five times five seconds"
        assert code == 0 and "nix build: on two" in err and "tool-silent.drv'..." in err, err
        one.succeed("for f in iptables ip6tables; do ${pkgs.iptables}/bin/$f -D INPUT -p tcp --dport 5000 -j DROP; done")

    with subtest("memory runs out during a build: it says so, and changes neither result nor code"):
        says(machine("one"), machine("two", on=False))
        def oom(seconds):
            one.wait_until_succeeds(f"pgrep -f '[s]leep {seconds}$'", timeout=60)
            one.succeed(f"P=$(pgrep -f '[s]leep {seconds}$' | tail -1); echo 1000 > /proc/$P/oom_score_adj; echo f > /proc/sysrq-trigger")
        chat.succeed("su - agent -c 'setsid sh -c \"cd /tmp; nix build -f ${jobs} --argstr salt oom --argstr seconds 25 --print-out-paths > oom.out 2> oom.err; echo \\$? > oom.code\" > /dev/null 2>&1 &'")
        oom(25)
        chat.wait_until_succeeds("test -s /tmp/oom.code", timeout=60)
        said = chat.succeed("cat /tmp/oom.err")
        print("CASE memory:", said)
        # The job's shell goes on after its `sleep`, as many a build script does.
        assert chat.succeed("cat /tmp/oom.code").strip() == "0" and chat.succeed("cat $(cat /tmp/oom.out)").strip() == "result"
        assert "WARNING: memory ran out on one, and the kernel ended /nix/store/xjl7 while result-oom was built, in this build or one beside it" in said, said
        # What the kernel calls it: the first 15 letters of its name, here of a path.
        # The next one has nothing to do with it.
        code, out, err = build("afteroom")
        assert code == 0 and "WARNING" not in err, err

    with subtest("a builder that falls asleep during the build: the next one"):
        says(machine("one", speed=9000), machine("two", used=80))
        chat.succeed("su - agent -c 'setsid sh -c \"nix build -f ${jobs} --argstr salt asleep --argstr seconds 14 --no-link 2>/tmp/asleep; echo \\$? >/tmp/asleep.code\" >/dev/null 2>&1 &'")
        one.wait_until_succeeds("pgrep -f '^[^ ]*sleep 14$'")
        one.send_monitor_command("stop")
        began = time.time()
        chat.wait_until_succeeds("test -s /tmp/asleep.code", timeout=120)
        print(f"MEASURED a builder fell asleep, until the build was done on the other: {time.time() - began:.0f} s")
        assert chat.succeed("cat /tmp/asleep.code").strip() == "0", chat.succeed("cat /tmp/asleep")
        two.succeed("ls -d /nix/store/*-result-asleep")
        one.send_monitor_command("cont")

    with subtest("one that is off: the next one, though its launcher was there a moment ago"):
        one.crash()
        says(machine("one", speed=9000), machine("two", used=80))
        began = time.time()
        code, out, err = build("off")
        print(f"MEASURED with one builder off: {time.time() - began:.1f} s")
        assert code == 0 and time.time() - began < 15, err
        two.succeed("ls -d /nix/store/*-result-off")

    with subtest("no builder, or words it does not know: the plain command"):
        says(machine("two", on=False))
        code, out, err = build("none")
        assert code != 0 and "nix build: on" not in err, err
        says(machine("two"))
        code, out, err = build("words", "--no-link --rebuild")
        assert "nix build: on" not in err, err
        code, out, err = build("off-switch", front="NIX_FRONT=off")
        assert code != 0 and "nix build: on" not in err, err
  '';
}

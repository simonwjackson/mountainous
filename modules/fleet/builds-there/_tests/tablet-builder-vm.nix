# A builder that roams, with the real launcher (forgerie-rs) and the kernel's
# battery for tests, beside one that only emulates:
#   chat    - an agent, the real front, and a launcher that asks the others.
#   tablet  - as asama and daisen are declared: roams, rule "condition", wishes.
#   server  - always there; in its entry the system is one that it emulates.
#
# It proves: the agents' key opens nothing but Nix behind the gate and the
# launcher's status; the owner's "off" holds; the tablet gets nothing before its
# launcher has the role, nor before somebody states a limit for its battery;
# then it comes before the one that emulates; unplugged, away or without its
# battery's driver the next build goes to the server, and so does the rest of one
# that runs, after its part; while the battery is too hot its builds stand still
# and the owner's own Nix does not; without an answer for a while, without the
# guard, or stopped by hand they end, and the server builds; Nix itself is never
# offered the tablet, and a `nix build` typed on it builds nothing there.
{
  pkgs,
  buildsThere,
  federation,
  launcher,
}:
let
  inherit (pkgs) lib;
  keys = import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs;
  system = pkgs.stdenv.hostPlatform.system;
  program = pkgs.runCommand "forgerie-launch" { } "install -D ${launcher} $out/bin/forgerie-launch";
  entry =
    more:
    {
      inherit system;
      cpus = 2;
      maxJobs = 1;
      speedFactor = 1;
      features = [ ];
      sshUser = "simon";
      sshPort = 22;
      hostKey = keys.snakeOilEd25519PublicKey;
      memoryHigh = "60%";
      memoryMax = "70%";
      managed = true;
      emulates = { };
      compare = true;
      gate = "always";
      rule = "own";
      roams = false;
      hasBattery = false;
      wishes = [ ];
    }
    // more;
  fleet = {
    builders.server = entry { };
    builders.tablet = entry {
      roams = true;
      gate = "home";
      rule = "condition";
      hasBattery = true;
      wishes = [
        "dark-or-docked"
        "home"
      ];
    };
    hostKeys = lib.genAttrs [ "server" "tablet" "chat" ] (_: keys.snakeOilEd25519PublicKey);
    # The router that QEMU plays.
    homeMacs = [ "52:55:0a:00:02:02" ];
    # Another key than the machines have: those may only run the gate.
    agentKeys = [ keys.snakeOilPublicKey ];
  };
  # `parts` in a row, `seconds` each; a part writes a line every second.
  jobs = pkgs.writeText "jobs.nix" ''
    { salt, seconds ? "0", parts ? "1" }:
    let
      busybox = "''${builtins.storePath "${pkgs.pkgsStatic.busybox}"}/bin/busybox";
      part = n: derivation {
        name = if n == builtins.fromJSON parts then "result-''${salt}" else "part-''${toString n}-''${salt}";
        system = builtins.currentSystem;
        builder = busybox;
        before = if n == 1 then "" else part (n - 1);
        args = [ "sh" "-c" "i=0; while [ $i -lt ''${seconds} ]; do i=$((i+1)); echo tick $i; ''${busybox} sleep 1; done; echo ''${salt} > $out" ];
      };
    in
    part (builtins.fromJSON parts)
  '';
  # One long command, and a shell that takes its failure for an answer. The wrong one is "NO".
  choice = pkgs.writeText "choice.nix" ''
    { salt, seconds }:
    let busybox = "''${builtins.storePath "${pkgs.pkgsStatic.busybox}"}/bin/busybox"; in
    derivation {
      name = "choice-''${salt}";
      system = builtins.currentSystem;
      builder = busybox;
      args = [ "sh" "-c" "if ''${busybox} sleep ''${seconds}; then echo yes > $out; else echo NO > $out; fi" ];
    }
  '';
  # Only for this test.
  signing =
    name:
    pkgs.runCommand "signing-${name}" { nativeBuildInputs = [ pkgs.nix ]; } ''
      mkdir $out
      export HOME=$TMPDIR NIX_STATE_DIR=$TMPDIR/state NIX_STORE_DIR=$TMPDIR/store
      nix-store --generate-binary-cache-key ${name}-1 $out/secret $out/public
    '';
  serves = name: {
    services.harmonia.cache = {
      enable = true;
      signKeyPaths = [ "${signing name}/secret" ];
      settings.bind = "[::]:5097";
    };
  };
  common =
    { lib, ... }:
    {
      imports = [ (federation fleet) ];
      # What the memory guard and the fleet's base layer bring; not the subject here.
      options.mountainous.memoryGuard.nixDaemon = lib.mkOption { type = lib.types.anything; };
      config = {
        nix.settings = {
          experimental-features = [ "nix-command" ];
          substituters = lib.mkForce [ ];
          trusted-users = [ "@wheel" ];
          # As build-results.nix has it.
          trusted-substituters = [ "http://server:5097" ];
          trusted-public-keys = map (name: lib.fileContents "${signing name}/public") [
            "tablet"
            "server"
          ];
        };
        networking.firewall.enable = false;
        virtualisation.writableStore = true;
        virtualisation.memorySize = 1024;
        virtualisation.cores = 2;
        system.extraDependencies = [
          pkgs.pkgsStatic.busybox
          (signing "tablet")
          (signing "server")
        ];
        security.sudo.enable = true;
        services.openssh = {
          enable = true;
          hostKeys = [
            {
              type = "ed25519";
              path = "/etc/ssh/ssh_host_ed25519_key";
            }
          ];
        };
        environment.etc."ssh/ssh_host_ed25519_key" = {
          source = keys.snakeOilEd25519PrivateKey;
          mode = "0600";
        };
        # First, or it belongs to the last host of the federation's blocks.
        programs.ssh.extraConfig = lib.mkBefore "StrictHostKeyChecking no\n";
        users.users.simon = {
          isNormalUser = true;
          uid = 1000;
          linger = true;
          extraGroups = [ "wheel" ];
        };
        environment.systemPackages = [ program ];
        systemd.tmpfiles.rules = [
          "d /home/simon/.local 0755 simon users -"
          "d /home/simon/.local/bin 0755 simon users -"
          "d /home/simon/.config 0755 simon users -"
          "d /home/simon/.config/forgerie-launch 0755 simon users -"
          "L /home/simon/.local/bin/forgerie-launch - - - - ${program}/bin/forgerie-launch"
        ];
        systemd.user.services.forgerie-launch = {
          wantedBy = [ "default.target" ];
          serviceConfig = {
            ExecStart = "${program}/bin/forgerie-launch serve";
            Restart = "always";
          };
        };
      };
    };
in
pkgs.testers.runNixOSTest {
  name = "tablet-builder";
  globalTimeout = 2700;
  skipLint = true;
  skipTypeCheck = true;
  nodes.server = {
    imports = [
      common
      (serves "server")
    ];
    # The agents get in there as they do on aka.
    users.users.simon.openssh.authorizedKeys.keys = [ keys.snakeOilPublicKey ];
  };
  nodes.tablet = {
    imports = [ common ];
    # It serves no store: its daemon signs what it has judged.
    mountainous.federation.resultsKeyFile = "${signing "tablet"}/secret";
    boot.kernelModules = [ "test_power" ];
    virtualisation.memorySize = lib.mkForce 1536;
    # Shorter than in life, where they are 5 minutes and 2.
    systemd.services.nix-agents-guard.environment = {
      GUARD_EVERY = "2";
      GUARD_GIVE_UP = "20";
      GUARD_IDLE = "20";
    };
    # As on asama and daisen.
    nix.settings.max-jobs = 0;
  };
  nodes.chat = {
    imports = [
      common
      (buildsThere [
        {
          name = "tablet";
          ssh = "agents-build@tablet";
          systems = [ system ];
          features = [ ];
          maxJobs = 1;
          roams = true;
          results = "http://tablet:5097";
        }
        {
          name = "server";
          ssh = "simon@server";
          systems = [ system ];
          emulates.${system} = 1;
          features = [ ];
          maxJobs = 1;
          results = "http://server:5097";
        }
      ])
    ];
    nix.settings.max-jobs = 0;
    users.users.agent = {
      isNormalUser = true;
      uid = 1001;
      linger = true;
    };
    mountainous.buildsThere.users = [ "agent" ];
  };

  testScript = ''
    import json, re, time
    start_all()
    for m in (tablet, server, chat):
        m.wait_for_unit("multi-user.target")
        m.wait_for_unit("sshd.service")

    def simon(m, words):
        return m.succeed(f"su - simon -c 'XDG_RUNTIME_DIR=/run/user/1000 {words}'")

    def plugged(on):
        word = "on" if on else "off"
        for name, value in (("ac_online", word), ("usb_online", word), ("battery_status", "charging" if on else "discharging"), ("battery_current", 1000 if on else -1000)):
            tablet.succeed(f"echo {value} > /sys/module/test_power/parameters/{name}")

    def role(m, *roles):
        m.succeed(f"echo 'roles = {json.dumps(list(roles))}' > /home/simon/.config/forgerie-launch/config.toml")
        m.succeed("systemctl --user -M simon@ restart forgerie-launch")
        m.wait_until_succeeds("su - simon -c 'XDG_RUNTIME_DIR=/run/user/1000 forgerie-launch status'")

    chat.succeed("install -d -m 700 -o agent /home/agent/.ssh; install -m 600 -o agent ${keys.snakeOilPrivateKey} /home/agent/.ssh/id_ecdsa")
    chat.succeed("install -d -o agent /home/agent/.config /home/agent/.config/forgerie-launch")
    chat.succeed("printf '[[machine]]\\nname = \"tablet\"\\nssh = \"agents-build@tablet\"\\n[[machine]]\\nname = \"server\"\\nssh = \"simon@server\"\\n' > /home/agent/.config/forgerie-launch/machines.toml")
    role(server, "build")
    role(tablet)
    plugged(True)

    def gate():
        return json.loads(simon(tablet, "nix-builder-gate status --json"))

    def build(salt, more=""):
        began = time.time()
        code, out = chat.execute(f"su - agent -c 'nix build -f ${jobs} --argstr salt {salt} {more} --no-link' 2>/tmp/err")
        err = chat.succeed("cat /tmp/err")
        where = [m.name for m in (tablet, server) if m.execute(f"ls -d /nix/store/*-result-{salt} 2>/dev/null")[0] == 0]
        print(f"CASE {salt}: code {code}, built on {where}, {time.time() - began:.1f} s: {err}")
        # The front chose it, and not plain Nix after it.
        assert code == 0 and f"nix build: on {where[0]}" in err.splitlines(), err
        return where, err

    for name in ("tablet", "server"):
        chat.wait_until_succeeds(f"su - agent -c 'forgerie-launch place status' | grep '^{name}: CPU'", timeout=60)
    print("CASE status:", chat.succeed("su - agent -c 'forgerie-launch place status'"))
    print("CASE condition:", simon(tablet, "forgerie-launch condition || true"))

    def ssh(words, more=""):
        chat.succeed(f"cat >/tmp/ssh.sh <<'E'\n{more} ssh agents-build@tablet {words}\nE")
        return chat.execute("timeout 20 su - agent -c 'sh /tmp/ssh.sh' 2>&1 </dev/null")

    print("MEASURED the door:", chat.succeed("su - agent -c 'for i in 1 2 3; do a=$(date +%s%N); ssh agents-build@tablet \"x exec forgerie-launch place there seen x\" >/dev/null 2>&1; b=$(date +%s%N); ssh simon@server .local/bin/forgerie-launch status --json >/dev/null 2>&1; c=$(date +%s%N); echo $(( (b-a)/1000000 )) $(( (c-b)/1000000 )); done'").split(), "ms, each beside a plain login")
    with subtest("the agents' key opens nothing but Nix and the launcher's status"):
        for words in ("", "id", "cat /etc/hostname", "'nix-daemon --stdio; id'", "'nix build'", "'x exec forgerie-launch watch --json; id'", "'PATH=x exec forgerie-launch accept off'"):
            code, out = ssh(words)
            print("CASE door:", repr(words), code, out.strip()[-90:])
            assert code != 0 and "uid=" not in out and "tablet" not in out, out
        code, out = chat.execute("timeout 20 su - agent -c 'scp -O /etc/hostname agents-build@tablet:/tmp/evil' 2>&1")
        assert tablet.execute("test -e /tmp/evil")[0] != 0, out
        chat.execute("su - agent -c 'timeout 6 ssh -N -L 9999:localhost:22 agents-build@tablet' >/dev/null 2>&1 & sleep 3; timeout 2 bash -c 'read -t 1 x < /dev/tcp/localhost/9999; echo $x' > /tmp/tunnel 2>/dev/null")
        assert "SSH" not in chat.succeed("cat /tmp/tunnel")
        code, out = ssh("'PATH=\"$HOME/.local/bin:$HOME/.nix-profile/bin:$PATH\" exec forgerie-launch place there seen --project x; id'")
        assert json.loads([l for l in out.splitlines() if l.startswith("{")][0])["machine"] == "tablet" and "uid=" not in out, out
        assert "agents-build" not in tablet.succeed("nix config show trusted-users"), "it must have no rights"
        tablet.fail("su -s /bin/sh agents-build -c 'cat /home/simon/.local/state/forgerie-launch/history.jsonl'")

    with subtest("without the role it is not even asked"):
        where, err = build("norole")
        assert where == ["server"] and "on tablet" not in err, err

    with subtest("with the role, and no limit for its battery: its gate refuses"):
        role(tablet, "build")
        state = gate()
        print("CASE gate:", state)
        assert not state["accepting"] and state["reason"] == "condition", state
        assert build("nolimit")[0] == ["server"]

    with subtest("with a limit, but its display is lit: the server"):
        tablet.succeed("echo 'battery_max_c = 45' > /home/simon/.config/condition.toml")
        assert "lit" in gate()["words"], gate()
        assert build("lit")[0] == ["server"]

    with subtest("on its charger, at home and dark: before the one that emulates"):
        tablet.succeed("echo 4 > /sys/class/graphics/fb0/blank")
        print("CASE gate:", gate(), simon(tablet, "forgerie-launch condition || true"))
        assert gate()["accepting"], gate()
        assert build("home")[0] == ["tablet"]

        assert "1" == tablet.succeed("grep -c . /nix/store/*-result-home").strip()

    with subtest("the owner's off, first: nothing gets in, not even Nix"):
        simon(tablet, "nix-builder-gate set off")
        code, out = ssh("'nix-daemon --stdio'")
        assert code != 0 and "takes no builds now" in out, out
        assert build("ownersoff")[0] == ["server"]
        simon(tablet, "nix-builder-gate set default")

    with subtest("the result comes back signed; what the server has, the tablet fetches"):
        server.succeed("su - simon -c 'nix build -f ${jobs} --argstr salt shared --argstr parts 2 --no-link'")
        server.succeed("nix-store --delete /nix/store/*-result-shared")
        code, out = chat.execute("su - agent -c 'nix build -f ${jobs} --argstr salt shared --argstr parts 2 --no-link --print-out-paths -L' 2>/tmp/err")
        err = chat.succeed("cat /tmp/err"); print("CASE shared:", code, out, err)
        assert code == 0 and "nix build: on tablet" in err, err
        assert chat.succeed(f"cat {out.strip()}").strip() == "shared"
        assert "tablet-1:" in chat.succeed(f"nix path-info --sigs {out.strip()}")
        assert re.search(r"part-1-shared' from 'http://server:5097'", err), err

    def taken():
        """Until the asker sees the tablet as a builder, three times in a row: a launcher looks every few seconds only."""
        seen, until = 0, time.time() + 120
        while seen < 3:
            assert time.time() < until, gate()
            code, out = chat.execute("su - agent -c 'forgerie-launch place status --json'")
            t = [m for m in json.loads(out) if m["machine"] == "tablet"][0]
            seen = seen + 1 if t["reach"] == "ok" and "build" in t["roles"] and t["accepts"]["on"] and gate()["accepting"] else 0
            time.sleep(1)

    def run(salt, more):
        taken()
        chat.succeed(f"rm -f /tmp/{salt}.code; install -o agent /dev/null /tmp/{salt}; su - agent -c 'cd /tmp; setsid sh -c \"nix build -f ${jobs} --argstr salt {salt} {more} --no-link -L 2>/tmp/{salt}; echo \\$? > /tmp/{salt}.code\" >/dev/null 2>&1 &'")

    def ended(salt, limit=90):
        chat.wait_until_succeeds(f"test -s /tmp/{salt}.code", timeout=limit)
        return chat.succeed(f"cat /tmp/{salt}.code").strip(), chat.succeed(f"cat /tmp/{salt}")

    ticks = lambda salt: int(chat.succeed(f"touch /tmp/{salt}; grep -c tick /tmp/{salt} || true").strip())
    CGROUP = "/sys/fs/cgroup/system.slice/nix-agents.service"
    frozen = lambda: tablet.execute(f"cat {CGROUP}/nix-build-*/cgroup.freeze")[1].split()
    until = lambda what, limit=60: chat.wait_until_succeeds(what, timeout=limit)

    def wait(what, limit):
        began = time.time()
        while not what():
            assert time.time() - began < limit, "never"
            time.sleep(0.5)
        return time.time() - began

    with subtest("unplugged between two parts: the part ends, the rest goes to the server"):
        run("parts", "--argstr parts 3 --argstr seconds 8")
        wait(lambda: ticks("parts") >= 2, 40)
        assert gate()["running"] == 1, gate()
        plugged(False)
        code, text = ended("parts")
        print("CASE parts:", code, text)
        assert code == "0" and "it did not end well on tablet" in text and "nix build: on server" in text, text
        tablet.succeed("ls -d /nix/store/*-part-1-parts"); tablet.fail("ls -d /nix/store/*-result-parts")
        server.succeed("ls -d /nix/store/*-result-parts")
        plugged(True)

    with subtest("too hot: the build stands still, the owner's Nix does not, and it goes on by itself"):
        run("hot", "--argstr parts 2 --argstr seconds 15")
        wait(lambda: ticks("hot") >= 3, 40)
        assert "nix build: on tablet" in chat.succeed("cat /tmp/hot")
        tablet.succeed("echo overheat > /sys/module/test_power/parameters/battery_health")
        print(f"CASE heat: still after {wait(lambda: frozen() == ['1'], 30):.1f} s")
        time.sleep(2); stood = ticks("hot"); began = time.time()
        for words in ("nix store info", "nix-store --gc --print-dead", "nix-store --add /etc/hostname", "nix path-info --all", "nix build -f ${jobs} --argstr salt typedhot --no-link"):
            before = time.time()
            code, out = tablet.execute(f"su - simon -c 'timeout 20 {words}' 2>&1")
            print(f"CASE owner's {words[:40]}: code {code}, {time.time() - before:.1f} s")
            assert code == 0, out
        tablet.succeed("p=$(nix-store --add /etc/os-release); nix-store --delete $p")
        assert not gate()["accepting"]
        assert build("whilehot")[0] == ["server"]
        tablet.succeed("echo good > /sys/module/test_power/parameters/battery_health")
        time.sleep(30)
        assert ticks("hot") == stood and frozen() == ["1"], (stood, ticks("hot"), frozen())
        wait(lambda: ticks("hot") > stood, 420)
        print(f"CASE heat: stood still for {time.time() - began:.0f} s")
        code, text = ended("hot", 120)
        assert code == "0" and "on server" not in text, text
        tablet.succeed("ls -d /nix/store/*-result-hot")

    LAUNCHER = "/home/simon/.local/bin/forgerie-launch"
    def launcher(script):
        tablet.succeed(f"rm -f {LAUNCHER}")
        if script is None:
            tablet.succeed(f"ln -s ${program}/bin/forgerie-launch {LAUNCHER}")
        else:
            tablet.succeed(f"printf '#!/bin/sh\n{script}\n' > {LAUNCHER}; chmod 755 {LAUNCHER}")

    with subtest("the rule gives no answer: still, then the builds end and the server has them"):
        for n, script in enumerate(("exit 70", "sleep 100", "echo {}; exit 0")):
            salt = f"silent{n}"
            run(salt, "--argstr seconds 60")
            wait(lambda: ticks(salt) >= 2, 40)
            launcher(script)
            took = wait(lambda: frozen() == ["1"], 40)
            code, text = ended(salt, 150)
            print(f"CASE silent {script!r}: still after {took:.1f} s; {code} {text[-300:]}")
            assert code == "0" and "nix build: on server" in text, text
            assert frozen() == []
            tablet.succeed("su - simon -c 'nix store info'")
            launcher(None)
            wait(lambda: gate()["accepting"], 30)

    with subtest("without the guard there is no build; stopped by hand, neither"):
        for salt, how in (("noguard", "systemctl kill -s KILL nix-agents-guard"), ("stuck", "systemctl kill -s STOP nix-agents-guard"), ("byhand", "su - simon -c 'nix-builder-gate stop'")):
            run(salt, "--argstr seconds 90")
            wait(lambda: ticks(salt) >= 2, 40)
            assert tablet.execute("pgrep -f '[b]usybox sh -c i=0'")[0] == 0
            tablet.succeed(how)
            took = wait(lambda: tablet.execute("pgrep -f '[b]usybox sh -c i=0'")[0] != 0, 80)
            code, text = ended(salt, 200)
            print(f"CASE {salt}: gone after {took:.1f} s, {code}: {text[-200:]}")
            assert code == "0" and "on server" in text, text

    def oom():
        tablet.succeed("P=$(pgrep -f '[b]usybox sleep [0-9]' | tail -1); echo 1000 > /proc/$P/oom_score_adj; echo f > /proc/sysrq-trigger")

    def unjudged():
        """The memory is full, and all of the daemon goes while the hook has the wrong result before it."""
        tablet.succeed("""systemd-run --unit=catch --collect ${pkgs.runtimeShell} -c '
          until ${pkgs.procps}/bin/pgrep -f "[r]oaming-judge" > /dev/null; do :; done
          echo 1 > /sys/fs/cgroup/system.slice/nix-agents.service/cgroup.kill; echo caught > /tmp/caught'""")
        oom()

    def asleep():
        tablet.send_monitor_command("stop"); time.sleep(50); tablet.send_monitor_command("cont"); time.sleep(5)

    def reboot():
        tablet.execute("systemctl reboot >/dev/null 2>&1 &", check_return=False)
        tablet.wait_for_shutdown(); tablet.start(); tablet.wait_for_unit("multi-user.target"); tablet.wait_for_unit("sshd.service")
        plugged(True)
        tablet.succeed("echo 4 > /sys/class/graphics/fb0/blank")
        tablet.wait_until_succeeds("su - simon -c 'XDG_RUNTIME_DIR=/run/user/1000 forgerie-launch status'")

    with subtest("however the daemon ends: a build that is cut off never counts as good"):
        ways = {
            "handstop": lambda: tablet.succeed("su - simon -c 'nix-builder-gate stop'"),
            "guardkill": lambda: tablet.succeed("systemctl kill -s KILL nix-agents-guard"),
            "guardhang": lambda: tablet.succeed("systemctl kill -s STOP nix-agents-guard"),
            "update": lambda: tablet.succeed("systemctl restart nix-agents.service"),
            "daemonkill": lambda: tablet.succeed("systemctl kill -s KILL --kill-whom=main nix-agents.service"),
            "memory": oom,
            "unjudged": unjudged,
            "sleeps": asleep,
            "restarts": reboot,
        }
        for n, (salt, act) in enumerate(ways.items()):
            for turn in range(1 if salt in ("sleeps", "restarts", "guardhang") else 3):
                name, seconds = f"{salt}{turn}", 30 + 3 * n + turn
                taken()
                chat.succeed(f"rm -f /tmp/{name}.code; install -o agent /dev/null /tmp/{name}; su - agent -c 'cd /tmp; setsid sh -c \"nix build -f ${choice} --argstr salt {name} --argstr seconds {seconds} --no-link -L 2>/tmp/{name}; echo \\$? > /tmp/{name}.code\" >/dev/null 2>&1 &'")
                tablet.wait_until_succeeds(f"pgrep -f '[b]usybox sleep {seconds}$'", timeout=60)
                time.sleep(1)
                act()
                code, text = ended(name, 240)
                time.sleep(2)
                if salt == "unjudged":
                    count = f"${pkgs.sqlite}/bin/sqlite3 /nix/var/nix/db/db.sqlite \"select count(*) from ValidPaths where path like '%-choice-{name}'\""
                    print(f"CASE {name}: {tablet.execute('cat /tmp/caught; rm -f /tmp/caught')[1].strip() or 'missed'}, valid {tablet.succeed(count).strip()}")
                    tablet.execute("systemctl stop catch")
                # The guard looks every two seconds, and the daemon's end clears up.
                tablet.wait_until_succeeds(f"test -z \"$(ls /var/lib/nix-agents/*-choice-{name}.drv 2>/dev/null)\"", timeout=60)
                bad, there = tablet.execute(f"p=$(ls -d /nix/store/*-choice-{name} 2>/dev/null) && cat $p")
                valid = tablet.succeed(f"${pkgs.sqlite}/bin/sqlite3 /nix/var/nix/db/db.sqlite \"select count(*) from ValidPaths where path like '%-choice-{name}'\"").strip()
                other = server.execute(f"cat /nix/store/*-choice-{name}")[1].strip()
                print(f"CASE cut off by {name}: code {code}; on the tablet: {there.strip() if bad == 0 else 'nothing'}, valid {valid}; on the server: {other or 'nothing'}; {text.strip()[-150:]!r}")
                # What the hook refuses leaves its files, for those who have them open.
                assert "NO" not in there and valid == "0", text
                assert code == "0" and other == "yes", text

    count = lambda name: tablet.succeed(f"${pkgs.sqlite}/bin/sqlite3 /nix/var/nix/db/db.sqlite \"select count(*) from ValidPaths where path like '%-choice-{name}'\"").strip()

    def ask_for(name, seconds, more=""):
        taken()
        chat.succeed(f"rm -f /tmp/{name}.code; install -o agent /dev/null /tmp/{name}; su - agent -c 'cd /tmp; setsid sh -c \"nix build -f ${choice} --argstr salt {name} --argstr seconds {seconds} --no-link {more} 2>/tmp/{name}; echo \\$? > /tmp/{name}.code\" >/dev/null 2>&1 &'")

    with subtest("the asker leaves in the moment of a wrong result: the tablet clears up by itself, and nobody was offered it"):
        for turn in range(6):
            name, seconds = f"left{turn}", 70 + turn
            ask_for(name, seconds)
            tablet.wait_until_succeeds(f"pgrep -f '[b]usybox sleep {seconds}$'", timeout=60)
            oom()
            time.sleep(0.02 * turn)
            chat.execute("pkill -KILL -u agent")
            time.sleep(0.5)
            signed = tablet.execute(f"nix path-info --sigs /nix/store/*-choice-{name} 2>/dev/null | grep -c tablet-1")[1].strip()
            print(f"CASE asker left {turn}: right after valid {count(name)}, signed {signed}")
            assert signed == "0"
            wait(lambda: count(name) == "0", 60)
            assert tablet.execute(f"ls /nix/store/*-choice-{name}")[0] != 0

    with subtest("what is valid there and not signed is not believed, whoever made it; what is signed is"):
        tablet.succeed("nix build -f ${choice} --argstr salt foreign --argstr seconds 1 --max-jobs 1 --no-link")
        assert count("foreign") == "1"
        ask_for("foreign", 1)
        code, text = ended("foreign", 120)
        print("CASE foreign:", code, text)
        assert code == "0" and "does not vouch" in text and "on server" in text, text
        ask_for("good", 2, "--print-out-paths")
        code, text = ended("good", 120)
        assert code == "0" and "on server" not in text, text
        assert chat.succeed("cat /nix/store/*-choice-good").strip() == "yes"
        assert "tablet-1" in chat.succeed("nix path-info --sigs /nix/store/*-choice-good")
        # The owner's own is left alone, and a good one stays.
        tablet.succeed("systemctl stop nix-agents.service")
        assert (count("foreign"), count("good")) == ("1", "1")
        assert tablet.succeed("ls /var/lib/nix-agents | wc -l").strip() == "0"

    with subtest("two connections at once: still one build, whatever the client asks for"):
        for n in (1, 2):
            chat.succeed(f"su - agent -c 'setsid nix build --store ssh-ng://agents-build@tablet --eval-store auto --max-jobs 5 -f ${jobs} --argstr salt twice{n} --argstr seconds 12 --no-link >/tmp/twice{n} 2>&1 &'")
        most = 0
        for _ in range(30):
            most = max(most, int(tablet.execute(f"grep -l 'populated 1' {CGROUP}/nix-build-*/cgroup.events | wc -l")[1].strip()))
            time.sleep(1)
        assert most == 1, most
        tablet.wait_until_succeeds("ls -d /nix/store/*-result-twice1 /nix/store/*-result-twice2", timeout=60)

    with subtest("a failure on the tablet: one try on a fixed builder, whose code counts; a wrong hash is final"):
        def bad(name, body):
            chat.succeed(f"cat > /tmp/{name}.nix <<'E'\nderivation {{ name = \"{name}\"; system = builtins.currentSystem; builder = \"/bin/sh\"; {body} }}\nE")
            code, out = chat.execute(f"su - agent -c 'nix build -f /tmp/{name}.nix --no-link -L' 2>&1")
            print(f"CASE {name}:", code, out)
            return code, out
        code, out = bad("exit3", 'args = [ "-c" "exit 3" ];')
        assert code == 1 and out.count("nix build: on ") == 2 and "nix build: on server" in out, out
        code, out = bad("lies", 'args = [ "-c" "echo error: hash mismatch in fixed-output derivation; exit 3" ];')
        assert code == 1 and "nix build: on server" in out, out
        code, out = bad("hash", 'args = [ "-c" "echo x > $out" ]; outputHash = "0000000000000000000000000000000000000000000000000000"; outputHashAlgo = "sha256"; outputHashMode = "flat";')
        assert code != 0 and "nix build: on server" not in out, out

    with subtest("nobody there: the agents' daemon ends itself, and starts again when it is needed"):
        tablet.wait_until_fails("systemctl is-active nix-agents.service", timeout=90)
        tablet.fail("systemctl is-active nix-agents-guard.service")
        assert build("again")[0] == ["tablet"]

    with subtest("its battery's driver is gone: a no"):
        tablet.succeed("rmmod test_power")
        assert not gate()["accepting"], gate()
        print("CASE no driver:", gate()["words"])
        assert build("nodriver")[0] == ["server"]
        tablet.succeed("modprobe test_power")
        plugged(True)
        tablet.succeed("systemctl --user -M simon@ restart forgerie-launch")
        wait(lambda: gate()["accepting"], 60)

    with subtest("unplugged during a build: that one ends well, the next one goes to the server"):
        chat.succeed("su - agent -c 'cd /tmp; setsid sh -c \"nix build -f ${jobs} --argstr salt running --argstr seconds 25 --no-link 2>/tmp/running; echo \\$? > /tmp/running.code\" >/dev/null 2>&1 &'")
        tablet.wait_until_succeeds("pgrep -f '[b]usybox sh -c i=0'", timeout=60)
        plugged(False)
        assert not gate()["accepting"], gate()
        assert build("battery")[0] == ["server"]
        chat.wait_until_succeeds("test -s /tmp/running.code", timeout=60)
        assert chat.succeed("cat /tmp/running.code").strip() == "0", chat.succeed("cat /tmp/running")
        tablet.succeed("ls -d /nix/store/*-result-running")
        plugged(True)

    with subtest("switched off by hand at the gate: the launcher's switch, and the server builds"):
        simon(tablet, "nix-builder-gate set off")
        assert gate()["reason"] == "choice-off", gate()
        assert build("off")[0] == ["server"]
        simon(tablet, "nix-builder-gate set default")
        assert gate()["accepting"], gate()

    with subtest("behind another router: the server"):
        tablet.succeed("sed -i s/52:55:0a:00:02:02/52:55:0a:00:02:99/ $(readlink -f /etc/condition.toml) 2>/dev/null || (cp --remove-destination $(readlink -f /etc/condition.toml) /etc/condition.toml; sed -i s/52:55:0a:00:02:02/52:55:0a:00:02:99/ /etc/condition.toml)")
        assert not gate()["accepting"], gate()
        assert build("away")[0] == ["server"]

    with subtest("Nix itself is not offered it, and it builds nothing for itself"):
        machines = chat.succeed("cat /etc/nix/machines")
        assert "server" in machines and "tablet" not in machines, machines
        assert "server" in tablet.succeed("cat /etc/nix/machines")
        code, out = tablet.execute("su - simon -c 'nix build --option builders \"\" -f ${jobs} --argstr salt typed --no-link 2>&1'")
        assert code != 0, out

    with subtest("gone: nobody waits long for it"):
        tablet.crash()
        began = time.time()
        code, out = chat.execute("su - agent -c 'nix build -f ${jobs} --argstr salt gone --no-link' 2>/tmp/err")
        print(f"CASE gone: {time.time() - began:.1f} s", chat.succeed("cat /tmp/err"))
        assert code == 0 and "nix build: on server" in chat.succeed("cat /tmp/err")
        server.succeed("ls -d /nix/store/*-result-gone")
  '';
}

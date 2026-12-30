# Two machines, set up as Fuji and a builder are: `chat` builds nothing itself
# and has the store-room layer only after a switch, which happens while an
# agent's commands and builds run.
{ pkgs, storeRoom }:
let
  inherit (pkgs) lib;
  keys = import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs;
  python = "${pkgs.python3}/bin/python3";
  # <name> <seconds>: a derivation nobody has built.
  job = pkgs.writeText "job.nix" ''
    { name, seconds }: derivation {
      inherit name;
      system = builtins.currentSystem;
      builder = "/bin/sh";
      args = [ "-c" "''${builtins.storePath "${pkgs.coreutils}"}/bin/sleep ''${seconds}; echo ''${name} > $out" ];
    }
  '';
  # What `nix develop` needs of a dev shell, and no more.
  stdenv = pkgs.runCommand "stdenv" { } "mkdir $out; touch $out/setup";
  shell = pkgs.writeText "shell.nix" ''
    { name ? "work" }: derivation {
      inherit name;
      PATH = "/tools/of/''${name}";
      system = builtins.currentSystem;
      builder = "''${builtins.storePath "${pkgs.bash}"}/bin/bash";
      args = [ "-c" "echo > $out" ];
      outputs = [ "out" ];
      stdenv = builtins.storePath "${stdenv}";
    }
  '';
  loop = pkgs.writeShellScript "loop" ''
    cd /tmp
    n=0 bad=0
    while [ ! -e stop ]; do
      n=$((n + 1))
      nix-store --store daemon -q --hash /run/current-system >/dev/null 2>>loop.err || bad=$((bad + 1))
    done
    echo "$n $bad" >loop.out
  '';
  through = pkgs.writeShellScript "through" ''
    nix build --no-link --print-out-paths -L -f ${job} --argstr name through --argstr seconds 20 >/tmp/build.out 2>/tmp/build.err
    echo $? >/tmp/build.code
  '';
  # <MB> <path>...: what a stand-in for btrfs says is in use; each path that is there takes 100.
  count = pkgs.writeShellScript "count" ''
    used=$1; shift
    for p; do [ -e "$p" ] && used=$((used + 100)); done
    echo $((used * 1048576)) > /tmp/sys/x/allocation/metadata/bytes_used
  '';
  room = {
    imports = [ storeRoom ];
    # This disk is always smaller than the last defence.
    nix.settings.min-free = lib.mkForce 0;
    systemd.services.store-room.serviceConfig.ExecStartPre =
      pkgs.writeShellScript "hold" "while [ -e /tmp/hold ]; do sleep 0.2; done";
  };
  common = {
    nix.settings = {
      experimental-features = [ "nix-command" ];
      substituters = lib.mkForce [ ];
      sandbox = false;
    };
    networking.firewall.enable = false;
    virtualisation.writableStore = true;
    virtualisation.memorySize = 1536;
    system.extraDependencies = [
      pkgs.bash
      pkgs.coreutils
      stdenv
      # The clean-up would take the test's own files too.
      shell
      job
      count
      pkgs.sqlite
      pkgs.python3
      "${../store-room.py}"
    ];
    programs.ssh.extraConfig = "StrictHostKeyChecking no";
  };
in
pkgs.testers.runNixOSTest {
  name = "store-room";
  skipLint = true;
  skipTypeCheck = true;
  nodes.builder = {
    imports = [ common ];
    services.openssh.enable = true;
    users.users.simon = {
      isNormalUser = true;
      extraGroups = [ "wheel" ];
      openssh.authorizedKeys.keys = [ keys.snakeOilEd25519PublicKey ];
    };
    nix.settings.trusted-users = [ "@wheel" ];
  };
  nodes.chat = {
    imports = [ common ];
    system.switch.enable = true;
    users.users.agent = {
      isNormalUser = true;
      uid = 1001;
      linger = true;
    };
    systemd.user.services.server = {
      wantedBy = [ "default.target" ];
      serviceConfig.ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
    };
    nix.settings.max-jobs = 0;
    nix.distributedBuilds = true;
    nix.buildMachines = [
      {
        hostName = "builder";
        protocol = "ssh-ng";
        sshUser = "simon";
        sshKey = "/root/.ssh/id_ed25519";
        system = pkgs.stdenv.hostPlatform.system;
        maxJobs = 4;
      }
    ];
    specialisation = {
      room.configuration = room;
      # The same, but more has to stay free than there is.
      full.configuration = {
        imports = [ room ];
        mountainous.storeRoom.floorGiB = 1000;
      };
    };
  };

  testScript = ''
    import json, re, time
    start_all()
    builder.wait_for_unit("sshd.service")
    chat.wait_for_unit("multi-user.target")
    chat.succeed("install -d -m 700 /root/.ssh; install -m 600 ${keys.snakeOilEd25519PrivateKey} /root/.ssh/id_ed25519")
    chat.wait_until_succeeds("systemctl --user -M agent@ is-active server.service")

    def agent(cmd):
        return f"su - agent -c '{cmd}' 2>&1"

    def pids():
        return chat.succeed("systemctl show user@1001 -p MainPID; systemctl --user -M agent@ show server -p MainPID")

    with subtest("a switch ends no running command, no build and nothing of the agent's"):
        before = pids()
        # Short commands without a pause, and a build on the builder.
        chat.succeed("su - agent -c 'setsid ${loop} >/dev/null 2>&1 &'")
        chat.succeed("su - agent -c 'setsid ${through} >/dev/null 2>&1 &'")
        chat.wait_until_succeeds("grep -q building /tmp/build.err")
        out = chat.succeed("/run/current-system/specialisation/room/bin/switch-to-configuration test 2>&1")
        print(out)
        for _ in range(4):
            time.sleep(2)
            chat.succeed("systemctl restart nix-daemon")
        chat.succeed("touch /tmp/stop")
        chat.wait_until_succeeds("test -s /tmp/loop.out && test -s /tmp/build.code")
        print("MEASURED commands during one switch and four restarts of the daemon, and failed ones:", chat.succeed("cat /tmp/loop.out; cat /tmp/loop.err | sort | uniq -c | head -5"))
        assert chat.succeed("cat /tmp/build.code").strip() == "0", chat.succeed("cat /tmp/build.err")
        assert pids() == before, "something of the agent's was restarted"
        # Nix's own race: a daemon that accepts a connection in the instant it is told to end. The command
        # fails as it connects, before it did anything. One in 273 was seen, with five restarts.
        failed = chat.succeed("cat /tmp/loop.err").splitlines()
        assert int(chat.succeed("cat /tmp/loop.out").split()[1]) == len(failed) <= 2, failed
        assert all("cannot open connection to remote store" in line for line in failed), failed

    with subtest("a dev shell of the last week has a root, an older one has none"):
        code, out = chat.execute(agent("cd /tmp && nix develop --impure -f ${shell} -c true"))
        assert code == 0, out
        chat.succeed("systemctl start store-room.service")
        roots = "/nix/var/nix/gcroots/dev-shells"
        env = chat.succeed(f"readlink -f {roots}/*").split()
        print(env)
        assert len(env) == 1 and env[0].endswith("-work-env"), env
        env = env[0]
        chat.succeed(f"nix-store --query --roots {env} | grep dev-shells")
        assert env not in chat.succeed("nix-store --gc --print-dead 2>/dev/null").split()
        sql = lambda path, days: chat.succeed(f"${pkgs.sqlite}/bin/sqlite3 /nix/var/nix/db/db.sqlite \"update ValidPaths set registrationTime = strftime('%s','now') - {days} * 86400 where path = '{path}'\"")
        sql(env, 8)
        chat.succeed("systemctl start store-room.service")
        assert chat.succeed(f"ls {roots}").strip() == ""
        sql(env, 0)

    with subtest("old garbage goes first, rooted and young things stay"):
        add = lambda name: chat.succeed(f"head -c 20M /dev/urandom > /tmp/{name}; nix-store --add /tmp/{name}").strip()
        old = [add(f"old{i}") for i in range(4)]
        rooted = add("rooted")
        chat.succeed(f"nix-store --realise {rooted} --add-root /root/keep")
        young = add("young")
        for i, path in enumerate(old + [rooted]):
            sql(path, 40 - i)
        # A disk of 400 MB in which only the test's own files count.
        chat.succeed(f"cat >/root/disk <<'E'\nused=0; for p in {' '.join(old + [young])}; do [ -e $p ] && used=$((used + 20)); done\necho $((400 * 1048576)) $(( (FREE - used) * 1048576 ))\nE")
        room = "rm -f /tmp/record.json /tmp/rest.json /tmp/taken.json; ${python} ${../store-room.py} --state /tmp/record.json --disk"
        # floor 40, low 60, high 100 MB of 400.
        print(chat.succeed(f"{room} 'FREE=170 sh /root/disk'"))
        assert all(chat.execute(f"test -e {p}")[0] == 0 for p in old), "it cleaned with room enough"
        print(chat.succeed(f"{room} 'FREE=155 sh /root/disk'"))
        left = [p for p in old if chat.execute(f"test -e {p}")[0] == 0]
        assert left == old[3:], left
        chat.succeed(f"test -e {rooted} && test -e {young} && test -e {env}")

    with subtest("young garbage goes after the old"):
        print(chat.execute(f"{room} 'FREE=65 sh /root/disk'"))
        chat.fail(f"test -e {young}")
        chat.succeed(f"test -e {rooted} && test -e {env}")

    with subtest("dev shells give way before the floor, the oldest first, not one that a process was started in"):
        # Made by another tool, with a link of its own in the user's folder.
        def tool(name, days, then):
            code, out = chat.execute(agent(f"cd /tmp && nix develop --impure --profile /home/agent/{name} -f ${shell} --argstr name {name} -c {then}"))
            assert code == 0, out
            path = chat.succeed(f"readlink -f /home/agent/{name}").strip()
            chat.succeed(f"touch -h -d '-{days} days' /home/agent/{name}-1-link")
            sql(path, days)
            return path

        older, newer, busy = tool("older", 9, "true"), tool("newer", 8, "true"), tool("busy", 10, "true")
        # `cd` on its own: with `&&`, the shell around both stays, and the driver waits for its output.
        chat.succeed("su - agent -c 'cd /tmp; setsid nix develop --impure /home/agent/busy -c sleep 1000 >/dev/null 2>/tmp/busy.err &'")
        chat.wait_until_succeeds("grep -qz /tools/of/busy /proc/$(pgrep -u agent -xf 'sleep 1000')/environ", timeout=30)
        busy_root = f"nix-store --query --roots {busy} | grep /home/agent/busy-1-link"
        chat.succeed(f"cat >/root/disk2 <<'E'\nused=0; for p in {older} {newer} {busy}; do [ -e $p ] && used=$((used + 20)); done\necho $((400 * 1048576)) $(( (FREE - used) * 1048576 ))\nE")
        there = lambda: [chat.execute(f"test -e {p}")[0] == 0 for p in (older, newer, busy)]
        # floor 40, low 60: 45 are free, so no snapshot goes yet, and one shell is enough.
        print(chat.succeed(f"{room} 'FREE=105 sh /root/disk2'"))
        assert there() == [False, True, True], there()
        chat.succeed("test -L /home/agent/older-1-link")
        out = chat.succeed(f"{room} 'FREE=60 sh /root/disk2'")
        print(out)
        assert there() == [False, False, True] and "busy-env" in out and "in use, stays" in out, there()
        chat.succeed(busy_root)
        chat.succeed(f"test -e {rooted} && test -e /run/current-system/bin/switch-to-configuration")

    with subtest("when nothing is left to take, it says so"):
        code, out = chat.execute(f"{room} 'FREE=20 sh /root/disk'")
        print(code, out)
        assert code == 1 and "something else fills this disk" in out, out
        chat.fail(f"test -e {env}")
        chat.succeed(f"test -e {rooted} && test -e {busy}")
        chat.succeed(busy_root)
        # Only its process kept it.
        chat.succeed("pkill -u agent -xf 'sleep 1000'")
        print(chat.succeed(f"{room} 'FREE=65 sh /root/disk2'"))
        chat.fail(f"test -e {busy}")
        chat.succeed(f"test -e {rooted}")
        # The tool makes its shell again on the next use.
        tool("older", 0, "true")

    def source(name, days, lock=None, readme="x"):
        """What `nix develop` leaves: a folder called `source`. The file count is what btrfs feels."""
        chat.succeed(f"rm -rf /tmp/s; mkdir -p /tmp/s/source; echo {name} > /tmp/s/source/name")
        if lock:
            chat.succeed(f"echo '{lock}' > /tmp/s/source/flake.lock")
        path = chat.succeed("nix-store --add --option auto-optimise-store true /tmp/s/source").strip()
        sql(path, days)
        return path

    there = lambda paths: [chat.execute(f"test -e {p}")[0] == 0 for p in paths]
    clean = "${python} ${../store-room.py}"

    with subtest("copies of a project's folder: those older than a day go, an input of a flake stays, and what is held"):
        given = source("input", 9)
        sri = chat.succeed(f"nix hash convert --hash-algo sha256 --from base16 --to sri $(${pkgs.sqlite}/bin/sqlite3 /nix/var/nix/db/db.sqlite \"select substr(hash, 8) from ValidPaths where path = '{given}'\") 2>/dev/null || nix path-info --json {given} | grep -o 'sha256-[^\"]*'").strip().splitlines()[-1]
        lock = json.dumps({"nodes": {"root": {}, "nixpkgs": {"locked": {"narHash": sri}}}})
        copies = [source(f"copy{n}", 5 - n, lock) for n in range(3)]
        held = source("held", 9)
        chat.succeed(f"nix-store --realise {held} --add-root /root/held")
        fresh = source("fresh", 0, lock)
        other = add("notacopy")
        sql(other, 50)
        # A download is called `source` too, and has a deriver. One lock lies in a folder below.
        download = source("download", 9)
        chat.succeed(f"${pkgs.sqlite}/bin/sqlite3 /nix/var/nix/db/db.sqlite \"update ValidPaths set deriver = '/nix/store/00000000000000000000000000000000-x.drv' where path = '{download}'\"")
        below = source("below", 9)
        sri_of = lambda p: json.loads(chat.succeed(f"nix path-info --json {p}"))
        below_hash = next(iter(sri_of(below).values()))["narHash"]
        chat.succeed("rm -rf /tmp/s; mkdir -p /tmp/s/source/nix/shell")
        chat.succeed("echo '" + json.dumps({"nodes": {"a": {"locked": {"narHash": below_hash}}}}) + "' > /tmp/s/source/nix/shell/flake.lock")
        copies.append(chat.succeed("nix-store --add /tmp/s/source").strip())
        sql(copies[-1], 2)
        copies_only = f"{clean} --copies --state /tmp/copies/record.json"
        out = chat.succeed(f"{copies_only} --dry-run")
        assert "4 source copies" in out and there(copies) == [True] * 4, out
        out = chat.succeed(copies_only)
        print("CASE copies:", out)
        assert there(copies) == [False] * 4 and "4 deleted" in out, out
        assert there([given, below, download, held, fresh, other]) == [True] * 6

    with subtest("the locks went with the copies: their inputs are still known the next time, for 14 days"):
        chat.succeed(f"nix-store --delete {fresh}")
        chat.succeed(f"{copies_only}")
        assert there([given, below]) == [True, True]
        # A lock file that cannot be read says nothing, and no lock at all is no reason to stop.
        chat.succeed("cp /tmp/copies/locks.json /tmp/locks.keep; echo '{' > /tmp/copies/locks.json")
        assert "2 source copies" in chat.succeed(f"{copies_only} --dry-run")
        chat.succeed("${python} -c 'import json; d = json.load(open(\"/tmp/locks.keep\")); json.dump({p: [at - 15 * 86400, h] for p, (at, h) in d.items()}, open(\"/tmp/copies/locks.json\", \"w\"))'")
        assert "2 source copies" in chat.succeed(f"{copies_only} --dry-run")
        chat.succeed("cp /tmp/locks.keep /tmp/copies/locks.json")
        assert "0 source copies" in chat.succeed(f"{copies_only} --dry-run")
        fresh = source("fresh", 0, lock)

    with subtest("a path that somebody uses since we looked: only that one stays, and .links is read once"):
        many = [source(f"many{n}", 3, lock) for n in range(6)]
        chat.succeed(f"mkdir -p /tmp/bin; cat > /tmp/bin/nix-store <<'E'\n#!${pkgs.runtimeShell}\n[ \"$1\" = --delete ] && {{ echo x >> /tmp/calls; [ -e /tmp/late-done ] || {{ ${pkgs.coreutils}/bin/ln -s {many[2]} /nix/var/nix/gcroots/late; touch /tmp/late-done; }}; }}\nexec ${pkgs.nix}/bin/nix-store \"$@\"\nE\nchmod +x /tmp/bin/nix-store")
        out = chat.succeed(f"PATH=/tmp/bin:$PATH {copies_only}")
        print("CASE used meanwhile:", out, chat.succeed("wc -l < /tmp/calls"))
        assert there(many) == [False, False, True, False, False, False] and "5 deleted" in out, out
        assert chat.succeed("wc -l < /tmp/calls").strip() == "2"

    links = lambda: int(chat.succeed("find /nix/store/.links -links 1 | wc -l"))

    with subtest("the last path of a batch is held: what the others left in .links goes too"):
        chat.succeed("rm -f /tmp/calls /tmp/late-done /nix/var/nix/gcroots/late; nix-store --delete " + many[2])
        many = []
        for n in range(5):
            many.append(source(f"last{n}", 4 - n * 0.1, lock))
        chat.succeed(f"sed -i 's#ln -s /nix/store/[^ ]*#ln -s {many[4]}#' /tmp/bin/nix-store")
        assert int(chat.succeed("ls /nix/store/.links | wc -l")) >= 5, "the test has no links to leave"
        out = chat.succeed(f"PATH=/tmp/bin:$PATH {copies_only}")
        print("CASE last one held:", out, "links with one name:", links(), "calls", chat.succeed("wc -l < /tmp/calls"))
        assert there(many) == [False] * 4 + [True] and "4 deleted" in out and links() == 0, out

    with subtest("a dry run writes nothing, and counts without root too"):
        chat.succeed("rm -f /nix/var/nix/gcroots/late; cp /tmp/copies/locks.json /tmp/locks.keep; touch -d '-1 hour' /tmp/copies/locks.json; ls -la --time-style=full-iso /tmp/copies > /tmp/ls1")
        count = lambda text: int(re.search(r"(\d+) source copies", text).group(1))
        root = count(chat.succeed(f"{copies_only} --dry-run"))
        # The one that was held a moment ago is among them.
        assert root >= 1 and there(many[4:]) == [True]
        code, out = chat.execute(agent(f"{clean} --copies --state /var/lib/nowhere/record.json --dry-run"))
        # It cannot read what root has written down, so it can only count more.
        assert code == 0 and count(out) >= root, out
        chat.succeed("ls -la --time-style=full-iso /tmp/copies | cmp - /tmp/ls1; test ! -e /var/lib/nowhere")

    with subtest("many large copies, bytes enough: few calls"):
        big = []
        for n in range(6):
            big.append(source(f"big{n}", 3, lock))
            chat.succeed(f"${pkgs.sqlite}/bin/sqlite3 /nix/var/nix/db/db.sqlite \"update ValidPaths set narSize = 3000000000 where path = '{big[-1]}'\"")
            sql(big[-1], 3 + n * 0.1)
        chat.succeed("mkdir -p /tmp/sys/y/allocation/metadata /tmp/sys/y/devices/vda; echo 0 > /tmp/sys/y/allocation/global_rsv_size; echo 2097152 > /tmp/sys/y/devices/vda/size; cd /tmp/sys/y/allocation/metadata; echo 1073741824 | tee total_bytes disk_total chunk_size > /dev/null; echo 1000000000 > bytes_used; rm -f /tmp/calls; touch /tmp/late-done")
        chat.execute(f"PATH=/tmp/bin:$PATH {clean} --state /tmp/big/record.json --btrfs-room ${../../../storage/health/btrfs-room.py} --sys /tmp/sys --fs y --disk 'echo 419430400 300000000' > /tmp/big.out")
        print("CASE big:", there(big), chat.succeed("cat /tmp/big.out; wc -l < /tmp/calls"))
        # All copies, and then the rest of the garbage: a call for each part, not for each 2 GiB.
        assert not any(there(big)) and int(chat.succeed("wc -l < /tmp/calls")) <= 5
        chat.succeed("nix-store --realise ${shell} ${job} > /dev/null; true")
        other, fresh = add("notacopy2"), source("fresh2", 0, lock)
        sql(other, 50)

    with subtest("metadata of btrfs is short, bytes are not: a repair first, then copies, then the oldest, young copies before the rest"):
        old_copy, young_copy = source("oldcopy", 3, lock), fresh
        old_other, young_other = other, add("youngother")
        # 1 GiB can be given out, a tenth of it is always fine. Each path that is there takes some.
        chat.succeed("mkdir -p /tmp/sys/x/allocation/metadata /tmp/sys/x/devices/vda; echo 0 > /tmp/sys/x/allocation/global_rsv_size; echo 2097152 > /tmp/sys/x/devices/vda/size; cd /tmp/sys/x/allocation/metadata; echo 1073741824 | tee total_bytes disk_total chunk_size")
        four = f"{old_copy} {old_other} {young_copy} {young_other}"
        meta = lambda base, repair="true": chat.succeed(f"${count} {base} {four}; rm -f /tmp/record.json /tmp/rest.json /tmp/taken.json; {clean} --state /tmp/record.json --btrfs-room ${../../../storage/health/btrfs-room.py} --sys /tmp/sys --fs x --repair '{repair}' --disk 'echo 419430400 300000000; ${count} {base} {four}'")
        four_there = lambda: there([old_copy, old_other, young_copy, young_other])
        out = meta(350)
        assert four_there() == [True] * 4, out
        # The repair is enough: nothing goes.
        out = meta(500, "echo 3000000000 > /tmp/sys/x/allocation/metadata/total_bytes")
        print("CASE repaired:", out)
        assert four_there() == [True] * 4 and "asked for a repair" in out, out
        chat.succeed("echo 1073741824 > /tmp/sys/x/allocation/metadata/total_bytes")
        # Each time 855 of 1024 are used. 171 have to be left, and 256 as long as old garbage gives them: one path is enough.
        steps = []
        for base in (455, 555, 655):
            out = meta(base)
            steps.append(four_there())
            print("CASE metadata", base, steps[-1], out)
        assert steps == [[False, True, True, True], [False, False, True, True], [False, False, False, True]], steps
        assert there([held, rooted]) == [True] * 2

    with subtest("the service runs as it is installed"):
        print(chat.succeed("cat /var/lib/store-room/record.json; systemctl list-timers store-room.timer --no-pager; journalctl -u store-room --no-pager | tail -4"))
        chat.succeed("systemctl is-active store-room.timer")
        marks = json.loads(chat.succeed("su - agent -c 'cat /var/lib/store-room/marks.json'"))
        print("MEASURED marks:", marks)
        size, free = map(int, chat.succeed("stat -fc '%b %S %a' /nix/store | awk '{print $1*$2, $3*$2}'").split())
        assert marks["size"] == size and marks["floor"] == size // 10 < marks["young"] <= marks["low"] < marks["high"], marks
        # Behind what people do: the slice hangs at the root and has the weight itself.
        assert chat.succeed("systemctl show store-room -p Slice --value").strip() == "housekeeping.slice"
        chat.succeed("systemd-run --slice=housekeeping.slice sleep 60; systemd-run --slice=copies.slice sleep 60")
        assert chat.succeed("cat /sys/fs/cgroup/housekeeping.slice/cpu.weight /sys/fs/cgroup/copies.slice/cpu.weight").split() == ["20", "5"]

    with subtest("a full machine: a command that adds a path while a clean-up holds the lock is answered soon"):
        def burn(what):
            for n in range(8):
                chat.succeed(f"systemd-run --user -M agent@ --collect --unit=burn{n} ${pkgs.runtimeShell} -c 'while :; do :; done'" if what else f"systemctl --user -M agent@ stop burn{n}")
            if what:
                assert chat.succeed("sleep 1; systemctl --user -M agent@ is-active burn{0..7}").split() == ["active"] * 8

        def probe(name):
            """How long an agent waits until the store has a new path."""
            chat.succeed(f"echo {name} > /tmp/{name}; chmod a+r /tmp/{name}")
            began = time.monotonic()
            code, out = chat.execute(agent(f"timeout 90 nix-store --store daemon --add /tmp/{name}"))
            return round(time.monotonic() - began, 1), code

        def cleaning(weight):
            """The waits of all that ask while 3000 paths go."""
            chat.succeed(f"systemctl set-property --runtime housekeeping.slice CPUWeight={weight}")
            chat.succeed(f"rm -rf /tmp/many /tmp/full; mkdir -p /tmp/many /tmp/full; cd /tmp/many; for n in $(seq 3000); do echo {weight} $n > lot$n; done; nix-store --add lot* > /tmp/lot")
            chat.succeed("${pkgs.sqlite}/bin/sqlite3 /nix/var/nix/db/db.sqlite \"update ValidPaths set registrationTime = strftime('%s','now') - 40 * 86400 where path like '%-lot%'\"")
            burn(True)
            # 400 MB, of which 50 are free, whatever goes: it takes all there is, without a pause.
            chat.succeed("systemd-run --unit=lot --slice=housekeeping.slice -E PATH=/run/current-system/sw/bin -p Type=oneshot --no-block ${python} ${../store-room.py} --state /tmp/full/record.json --disk 'echo 419430400 52428800'")
            waits, left = [], lambda: int(chat.succeed("n=0; for p in $(sed -n '1~100p' /tmp/lot); do [ -e $p ] && n=$((n + 1)); done; echo $n"))
            began = time.monotonic()
            while chat.succeed("systemctl show lot -p ActiveState --value").strip() == "activating" and time.monotonic() - began < 120:
                waits.append(probe(f"p{weight}x{len(waits)}"))
            took, rest = round(time.monotonic() - began), left()
            burn(False)
            chat.wait_until_succeeds("systemctl show lot -p ActiveState --value | grep -qv activating", timeout=300)
            chat.execute("systemctl reset-failed lot")
            return waits, took, rest

        burn(True)
        alone = [probe(f"alone{n}") for n in range(3)]
        burn(False)
        low, took, rest = cleaning(20)
        print("MEASURED waits in seconds, with their exit codes; the machine full, nobody cleans:", alone)
        print(f"MEASURED while 3000 paths go, weight 20: {low}; the clean-up took {took} s, {rest} of 30 are left")
        assert low and all(code == 0 for _, code in alone + low) and rest == 0, (alone, low, rest)
        assert max(low)[0] < 30, low
        idle, took, rest = cleaning("idle")
        print(f"MEASURED the same with an idle weight: {idle}; after {took} s {rest} of 30 are left")
        chat.succeed("systemctl set-property --runtime housekeeping.slice CPUWeight=20")

    with subtest("a switch during a run neither stops it nor waits for it"):
        run = lambda: [chat.succeed(f"systemctl show store-room -p {what} --value").strip() for what in ("ActiveState", "InvocationID")]
        chat.succeed("systemctl stop store-room.timer; touch /tmp/hold; systemctl start --no-block store-room")
        chat.wait_until_succeeds("systemctl show store-room -p ActiveState --value | grep -q activating")
        before, began = run(), time.monotonic()
        chat.succeed("/run/booted-system/specialisation/full/bin/switch-to-configuration test 2>&1")
        print("MEASURED the switch, in seconds:", round(time.monotonic() - began))
        assert run() == before and "activating" in before, (before, run())
        assert "--floor-gib 1000" in chat.succeed("systemctl cat store-room")
        chat.succeed("systemctl stop store-room.timer; rm /tmp/hold")
        # It was held before its program began, and systemd takes that from the new unit: more than there is has to stay free.
        chat.wait_until_succeeds("systemctl show store-room -p ActiveState --value | grep -q '^failed'", timeout=60)
        assert run()[-1] == before[-1], (before, run())

    with subtest("below the floor it gets a full weight, gives it back, and fails so that an alarm comes"):
        chat.succeed("systemd-run --unit=watch ${pkgs.runtimeShell} -c 'while :; do ${pkgs.coreutils}/bin/cat /sys/fs/cgroup/housekeeping.slice/cpu.weight 2>/dev/null; ${pkgs.coreutils}/bin/sleep 0.05; done > /tmp/weights'")
        code, out = chat.execute("systemctl start store-room")
        print("CASE below the floor:", code, chat.succeed("journalctl -u store-room --no-pager -o cat | tail -8; sort /tmp/weights | uniq -c"))
        assert code != 0 and "100" in chat.succeed("cat /tmp/weights").split()
        assert chat.succeed("systemctl show store-room -p Result --value").strip() == "exit-code"
        assert chat.succeed("systemctl show housekeeping.slice -p CPUWeight --value").strip() == "20"
        assert abs(marks["free"] - free) < 200 * 1048576 and abs(marks["at"] - time.time()) < 86400, marks
  '';
}

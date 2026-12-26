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
    derivation {
      name = "work";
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
    specialisation.room.configuration = {
      imports = [ storeRoom ];
      # This disk is always smaller than the last defence.
      nix.settings.min-free = lib.mkForce 0;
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

    with subtest("a switch ends no command, no build and nothing of the agent's"):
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
        assert chat.succeed("cat /tmp/loop.out").split()[1] == "0"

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
        room = "rm -f /tmp/record.json; ${python} ${../store-room.py} --state /tmp/record.json --disk"
        # floor 40, low 60, high 100 MB of 400.
        print(chat.succeed(f"{room} 'FREE=170 sh /root/disk'"))
        assert all(chat.execute(f"test -e {p}")[0] == 0 for p in old), "it cleaned with room enough"
        print(chat.succeed(f"{room} 'FREE=155 sh /root/disk'"))
        left = [p for p in old if chat.execute(f"test -e {p}")[0] == 0]
        assert left == old[3:], left
        chat.succeed(f"test -e {rooted} && test -e {young} && test -e {env}")

    with subtest("young garbage goes only below the floor, and dev shells last of all"):
        print(chat.execute(f"{room} 'FREE=55 sh /root/disk'"))
        chat.fail(f"test -e {young}")
        chat.succeed(f"test -e {rooted} && test -e {env}")
        code, out = chat.execute(f"{room} 'FREE=20 sh /root/disk'")
        print(code, out)
        assert code == 1 and "something else fills this disk" in out, out
        chat.fail(f"test -e {env}")
        chat.succeed(f"test -e {rooted}")

    with subtest("the service runs as it is installed"):
        print(chat.succeed("cat /var/lib/store-room/record.json; systemctl list-timers store-room.timer --no-pager; journalctl -u store-room --no-pager | tail -4"))
        chat.succeed("systemctl is-active store-room.timer")
  '';
}

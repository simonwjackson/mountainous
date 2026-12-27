# A builder that roams, with the real launcher (forgerie-rs) and the kernel's
# battery for tests, beside one that only emulates:
#   chat    - an agent, the real front, and a launcher that asks the others.
#   tablet  - as asama and daisen are declared: roams, rule "condition", wishes.
#   server  - always there; in its entry the system is one that it emulates.
#
# It proves: the tablet gets nothing before its launcher has the role, nor
# before somebody states a limit for its battery; then it comes before the one
# that emulates; unplugged or away from home the next build goes to the server,
# and one that runs ends well; Nix itself is never offered the tablet; a
# `nix build` typed on the tablet builds nothing there.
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
      wishes = [ ];
    }
    // more;
  fleet = {
    builders.server = entry { };
    builders.tablet = entry {
      roams = true;
      gate = "home";
      rule = "condition";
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
  jobs = pkgs.writeText "jobs.nix" ''
    { salt, seconds ? "0" }: derivation {
      name = "result-''${salt}";
      system = builtins.currentSystem;
      builder = "/bin/sh";
      args = [ "-c" "${pkgs.coreutils}/bin/sleep ''${seconds}; echo ''${salt} > $out" ];
    }
  '';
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
          sandbox = false;
          trusted-users = [ "@wheel" ];
        };
        networking.firewall.enable = false;
        virtualisation.writableStore = true;
        virtualisation.memorySize = 1024;
        system.extraDependencies = [ pkgs.coreutils ];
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
  globalTimeout = 1200;
  skipLint = true;
  skipTypeCheck = true;
  nodes.server.imports = [ common ];
  nodes.tablet = {
    imports = [ common ];
    boot.kernelModules = [ "test_power" ];
    # As on asama and daisen.
    nix.settings.max-jobs = 0;
  };
  nodes.chat = {
    imports = [
      common
      (buildsThere [
        {
          name = "tablet";
          ssh = "simon@tablet";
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
    import json, time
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
    chat.succeed("printf '[[machine]]\\nname = \"tablet\"\\nssh = \"simon@tablet\"\\n[[machine]]\\nname = \"server\"\\nssh = \"simon@server\"\\n' > /home/agent/.config/forgerie-launch/machines.toml")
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

    with subtest("unplugged during a build: that one ends well, the next one goes to the server"):
        chat.succeed("su - agent -c 'cd /tmp; setsid sh -c \"nix build -f ${jobs} --argstr salt running --argstr seconds 25 --no-link 2>/tmp/running; echo \\$? > /tmp/running.code\" >/dev/null 2>&1 &'")
        tablet.wait_until_succeeds("pgrep -f '^[^ ]*sleep 25$'", timeout=60)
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

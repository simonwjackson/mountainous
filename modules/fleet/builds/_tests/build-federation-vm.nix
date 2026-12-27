# The real federation and memory-guard modules on three VMs.
#
#   fast   - an always-on builder, speedFactor 1.
#   laptop - a home-gated builder, speedFactor 9, so Nix tries it first. The
#            VM's router is not in homeMacs, so its gate refuses until a
#            manual choice turns it on.
#   client - builds nothing itself (max-jobs 0).
#
# It proves: a refusing builder makes Nix use the next one; a manual choice
# makes the preferred builder accept; a builder builds the work it receives
# itself rather than passing it on; a fleet host key may only run the gate;
# the memory guard's settings are live; and oomd ends a cgroup in system.slice
# under sustained memory pressure while SSH keeps answering.
#
# Every key here is nixpkgs' public snakeoil test key, not a fleet key.
{
  pkgs,
  federation,
  memoryGuard,
}:
let
  inherit (pkgs) lib;
  keys = import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs;
  hostKey = keys.snakeOilEd25519PublicKey;
  entry = speedFactor: gate: {
    system = pkgs.stdenv.hostPlatform.system;
    cpus = 2;
    maxJobs = 1;
    inherit speedFactor gate;
    features = [ ];
    sshUser = "simon";
    sshPort = 22;
    inherit hostKey;
    memoryHigh = "60%";
    memoryMax = "70%";
    managed = true;
    rule = "own";
    compare = true;
    emulates = { };
    roams = false;
    hasBattery = false;
    wishes = lib.optional (gate == "home") "home";
  };
  fleet = {
    builders = {
      fast = entry 1 "always";
      laptop = entry 9 "home";
    };
    hostKeys = {
      fast = hostKey;
      laptop = hostKey;
      client = hostKey;
    };
    homeMacs = [ "02:00:00:00:00:01" ];
    agentKeys = [ ];
  };
  common =
    { lib, ... }:
    {
      imports = [
        (federation fleet)
        memoryGuard
      ];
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
      users.users.simon = {
        isNormalUser = true;
        extraGroups = [ "wheel" ];
      };
      nix.settings = {
        experimental-features = [ "nix-command" ];
        trusted-users = [ "@wheel" ];
        substituters = lib.mkForce [ ];
      };
      networking.firewall.allowedTCPPorts = [ 22 ];
      environment.systemPackages = [ pkgs.pkgsStatic.busybox ];
      systemd.tmpfiles.rules = [
        "d /home/simon/.local 0755 simon users -"
        "d /home/simon/.local/bin 0755 simon users -"
        "L /home/simon/.local/bin/forgerie-launch - - - - ${launcher}"
      ];
      zramSwap.enable = true;
      virtualisation.memorySize = 1536;
      # React within seconds in the test; production keeps systemd's 30 s
      # and the NixOS module's 80% limit.
      systemd.oomd.settings.OOM.DefaultMemoryPressureDurationSec = "5s";
      systemd.slices.system.sliceConfig.ManagedOOMMemoryPressureLimit = lib.mkForce "20%";
    };
  # A derivation nobody has built: its output exists only where it ran.
  job =
    name:
    pkgs.writeShellScript "job-${name}" ''
      nix-build --no-out-link -E 'derivation { name = "${name}"; system = builtins.currentSystem; builder = "/bin/sh"; args = [ "-c" "echo ${name} > $out" ]; }' 2>&1
    '';
  # The same kind of job, built in the laptop's store through its gate, as
  # another host's Nix asks for it.
  remoteJob =
    name:
    pkgs.writeShellScript "remote-job-${name}" ''
      nix build --impure --no-link --print-out-paths -L \
        --store 'ssh-ng://simon@nix-builder-laptop?ssh-key=/etc/ssh/ssh_host_ed25519_key' \
        --expr 'derivation { name = "${name}"; system = builtins.currentSystem; builder = "/bin/sh"; args = [ "-c" "echo ${name} > $out" ]; }' 2>&1
    '';
  # The launcher's part that the gate uses, in place of the launcher: `accept`
  # writes the switch down.
  launcher = pkgs.writeShellScript "forgerie-launch" ''
    [ "$1" = accept ] || exit 0
    case $2 in on) v=true;; off) v=false;; *) v=null;; esac
    mkdir -p ~/.local/state/forgerie-launch
    echo "{\"by_hand\": $v, \"frozen\": false}" > ~/.local/state/forgerie-launch/switch.json
  '';
  # A build of about 20 s that says something each second, asked for by the
  # client and built on the laptop.
  slowJob =
    name: options:
    pkgs.writeShellScript "slow-job-${name}" ''
      nix build --impure --no-link --print-out-paths -L ${options} \
        --store 'ssh-ng://simon@nix-builder-laptop?ssh-key=/etc/ssh/ssh_host_ed25519_key' \
        --expr 'derivation { name = "${name}"; system = builtins.currentSystem; builder = "/bin/sh"; args = [ "-c" "n=0; while [ $n -lt 20 ]; do n=$((n+1)); echo tick $n; ''${builtins.storePath "${pkgs.pkgsStatic.busybox}"}/bin/busybox sleep 1; done; echo ${name} > $out" ]; }' > /root/${name}.log 2>&1
      echo "exit $?" >> /root/${name}.log
    '';
  ssh = "ssh -i /root/k -o StrictHostKeyChecking=no -o ConnectTimeout=10";
in
pkgs.testers.runNixOSTest {
  name = "build-federation";
  nodes.fast = common;
  nodes.laptop = common;
  nodes.client =
    { lib, ... }:
    {
      imports = [ common ];
      nix.settings.max-jobs = lib.mkForce 0;
    };

  testScript = ''
    import datetime
    start_all()
    for m in (fast, laptop, client):
        m.wait_for_unit("sshd.service")
        m.wait_for_unit("nix-daemon.socket")

    with subtest("memory guard settings are live"):
        assert fast.succeed("systemctl show sshd -p MemoryMin --value").strip() == "67108864"
        assert fast.succeed("systemctl show system.slice -p MemoryMin --value").strip() == "536870912"
        fast.succeed("systemctl show nix-daemon -p Environment --value | grep -q TMPDIR=/nix/var/nix/builds")
        fast.wait_until_succeeds("oomctl | grep -q /system.slice")

    with subtest("a fleet key may only run the gate"):
        client.succeed("cp /etc/ssh/ssh_host_ed25519_key /root/k && chmod 600 /root/k")
        out = client.succeed("timeout 20 ${ssh} simon@fast id </dev/null 2>&1 || true")
        assert "uid=" not in out, out

    with subtest("the laptop refuses and Nix uses the next builder"):
        reason = laptop.succeed("su simon -c 'nix-builder-gate status'")
        assert "refusing" in reason, reason
        out = client.succeed("${job "first"}")
        assert "nix-builder-laptop" in out and "cannot build on" in out, out
        path = out.strip().splitlines()[-1]
        fast.succeed(f"test -e {path}")
        laptop.fail(f"test -e {path}")

    with subtest("a manual choice makes the preferred laptop accept"):
        laptop.succeed("su simon -c 'nix-builder-gate set on' | grep -q choice-on")
        out = client.succeed("${job "second"}")
        path = out.strip().splitlines()[-1]
        laptop.succeed(f"test -e {path}")
        fast.fail(f"test -e {path}")

    with subtest("a builder builds received work itself"):
        # Fast is free and in the laptop's own builders list. With the plain
        # daemon behind the gate, the laptop's build hook sent received work
        # on to Fast, and two builders could pass one build back and forth
        # (nix-builder-gate.py, SERVE).
        out = client.succeed("${remoteJob "third"}")
        assert "nix-builder-fast" not in out, out
        path = out.strip().splitlines()[-1]
        laptop.succeed(f"test -e {path}")
        fast.fail(f"test -e {path}")

    # What a pause for a hot battery does to Nix (forgerie-rs, docs/condition.md).
    # Nothing in the fleet does it yet.
    def slow(name, job, still):
        client.succeed(f"systemd-run --unit={name} -E PATH=/run/current-system/sw/bin -E HOME=/root {job}")
        try:
            client.wait_until_succeeds(f"grep -q 'tick 3' /root/{name}.log", timeout=datetime.timedelta(seconds=60))
        except Exception:
            print("CASE log:", client.succeed(f"cat /root/{name}.log"))
            raise
        laptop.succeed("systemctl freeze nix-daemon.service")
        laptop.fail("su simon -c 'timeout 5 nix store ping'")
        client.succeed(f"sleep {still}")
        ticks = client.succeed(f"grep -c tick /root/{name}.log").strip()
        assert int(ticks) < 15, ticks
        laptop.succeed("systemctl thaw nix-daemon.service")
        client.wait_until_succeeds(f"grep -q '^exit' /root/{name}.log", timeout=datetime.timedelta(seconds=90))
        said = client.succeed(f"tail -5 /root/{name}.log")
        print(f"CASE pause {name}: {said}")
        return said

    with subtest("a build that another machine sent survives a pause of the daemon"):
        assert "exit 0" in slow("plain", "${slowJob "plain" ""}", 100)

    with subtest("what a sender's time limit does with a pause"):
        # First without one: does the limit reach the builder at all?
        client.succeed("systemd-run --wait --unit=control -E PATH=/run/current-system/sw/bin -E HOME=/root ${slowJob "control" "--option timeout 8"} || true")
        control = client.succeed("tail -3 /root/control.log")
        print("CASE limit without a pause:", control)
        slow("silent", "${slowJob "silent" "--option max-silent-time 30"}", 60)
        slow("limited", "${slowJob "limited" "--option timeout 60"}", 70)

    with subtest("oomd ends a cgroup under sustained pressure while SSH answers"):
        fast.succeed(
            "systemd-run --unit=hog -p MemoryHigh=64M "
            "${pkgs.stress-ng}/bin/stress-ng --vm 2 --vm-bytes 400M --vm-keep --timeout 300"
        )
        fast.wait_until_succeeds("journalctl -u systemd-oomd | grep -q hog.service", timeout=datetime.timedelta(seconds=180))
        fast.wait_until_fails("systemctl is-active hog", timeout=datetime.timedelta(seconds=30))
        # The login reaches the gate, which starts the daemon; with no input
        # the daemon reports end-of-file. That proves sshd and the gate answered.
        out = client.succeed("timeout 20 ${ssh} simon@fast </dev/null 2>&1 || true")
        assert "end-of-file" in out, out
  '';
}

# Something eats all memory on a machine like the chat server: as root in a session, and as an agent's command. Who goes, and who stays?
{ lib, pkgs, memory }:
let
  # Takes MiB, and keeps them.
  eater = pkgs.writeScript "eater" ''
    #!${pkgs.python3}/bin/python3
    import sys,time
    x=[]
    for i in range(int(sys.argv[1])//16): x.append(bytearray(b"x")*(16<<20)); time.sleep(0.005)
    print("ate all",flush=True); time.sleep(600)
  '';
  # As Forgerie's runner starts one: with a higher score than its own.
  agent = pkgs.writeShellScript "agent" ''
    read -r s </proc/self/oom_score_adj; echo $((s + 600)) >/proc/self/oom_score_adj; exec ${eater} 9000
  '';
in
pkgs.testers.runNixOSTest {
  name = "forgerie-memory";
  nodes.machine = {
    imports = [ (memory { user = "forgerie"; uid = 1001; }) ];
    virtualisation.memorySize = 3072;
    zramSwap.enable = true;
    # Test machines panic at a shortage; real ones end a process.
    boot.kernel.sysctl."vm.panic_on_oom" = lib.mkForce 0;
    services.etcd.enable = true;
    services.openssh.enable = true;
    users.users.forgerie = {
      isNormalUser = true;
      uid = 1001;
      linger = true;
    };
    # Smaller, as the machine is.
    systemd.slices.user-0.sliceConfig.MemoryMax = lib.mkForce "600M";
    systemd.slices.user-0.sliceConfig.MemorySwapMax = lib.mkForce "100M";
    systemd.user.services.forgerie-rs-server = {
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = "forgerie";
      serviceConfig = {
        ExecStart = "${eater} 300";
        OOMPolicy = "continue";
      };
    };
  };
  testScript = ''
    def score(p): return int(machine.succeed(f"cat /proc/{p}/oom_score_adj"))
    def user(c): return f"systemd-run --user -M forgerie@ --quiet {c}"
    machine.wait_for_unit("multi-user.target"); machine.wait_for_unit("etcd.service")
    machine.wait_until_succeeds("systemctl --user -M forgerie@ is-active forgerie-rs-server")
    units = ["sshd", "etcd", "systemd-journald"]
    def pids(): return [machine.succeed(f"systemctl show {u} -p MainPID --value").strip() for u in units] + [machine.succeed("systemctl --user -M forgerie@ show forgerie-rs-server -p MainPID --value").strip()]
    before = pids(); print(before, [score(p) for p in before])
    with subtest("the scores"):
        assert [score(p) for p in before] == [-1000, -500, -500, -500], [score(p) for p in before]
    with subtest("root's session ends alone, at its limit"):
        # As a login: in a session below user-0.slice.
        machine.succeed("mkdir -p /root/.ssh; ssh-keygen -q -t ed25519 -N \"\" -f /root/.ssh/id_ed25519; cp /root/.ssh/id_ed25519.pub /root/.ssh/authorized_keys")
        out = machine.fail("ssh -o StrictHostKeyChecking=no root@localhost 'cat /proc/self/cgroup; exec ${eater} 2500' 2>&1"); print(out)
        assert "user-0.slice" in out and "ate all" not in out
        said = machine.succeed("journalctl -k --no-pager | grep -E 'oom-kill:|Killed process'"); print(said)
        assert "CONSTRAINT_MEMCG" in said and "global_oom" not in said
        assert pids() == before
    with subtest("an agent's command goes before root's and before the server"):
        machine.succeed("systemd-run --quiet --unit=small ${eater} 60")
        machine.succeed(user("--unit=hungry ${agent}"))
        machine.wait_until_fails("systemctl --user -M forgerie@ is-active hungry", timeout=300)
        print(machine.succeed("journalctl -k --no-pager | grep -E 'oom-kill:|Killed process' | tail -4; journalctl -u systemd-oomd --no-pager | tail -3"))
        machine.succeed("journalctl -b --no-pager | grep -E 'hungry.service.*(oom-kill|oomd killed)|systemd-oomd killed.*hungry|Killed process.*oom_score_adj:100$'")
        machine.succeed("systemctl is-active small"); assert pids() == before
    with subtest("a server that an old manager started is lowered"):
        machine.succeed(f"echo 200 >/proc/{before[3]}/oom_score_adj"); machine.succeed("systemctl start forgerie-stays"); assert score(before[3]) == -500
        for unit in ["app.slice", "forgerie-rs-server.service"]:
            assert machine.succeed(f"systemctl --user -M forgerie@ show {unit} -p MemoryLow --value").strip() == "3221225472"
        assert pids() == before
  '';
}

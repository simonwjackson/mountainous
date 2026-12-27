# A builder that runs out of memory during a build: the result does not count,
# nobody can use it, and the next try is a good one. `bare` is the same machine
# without the hooks, and shows that the danger is real.
{ pkgs, whole }:
let
  inherit (pkgs) lib;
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
  globalTimeout = 900;
  nodes.bare = common;
  nodes.builder.imports = [
    common
    whole
  ];
  testScript = ''
    import time
    start_all()
    for m in (bare, builder):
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
        return (out.strip() if code == 0 else None), entry, said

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

    with subtest("a restart of the daemon cuts nothing off"):
        begin(builder, "restart", 12)
        builder.succeed("systemctl restart nix-daemon")
        assert result(builder, "restart") == ("yes", "1", "code 0")

    with subtest("what it costs"):
        times = {}
        for m in (bare, builder):
            began = time.time()
            m.succeed("su - simon -c 'nix build -f ${small} --argstr salt a --no-link'")
            times[m.name] = time.time() - began
        print(f"MEASURED 40 builds of nothing: {times['bare']:.1f} s without, {times['builder']:.1f} s with the hooks")
  '';
}

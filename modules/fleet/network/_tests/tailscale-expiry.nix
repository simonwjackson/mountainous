# A tailnet of our own (Headscale). The key of one node, `ending`, ends. Another node got
# a new name after the two that look, `old` and `new`, had their whole list. Who still
# knows the new name?
{
  new,
  old,
  pkgs,
}:
let
  derp = pkgs.writeText "derp.yaml" ''
    regions:
      900:
        regionid: 900
        regioncode: none
        regionname: none
        nodes:
          - name: 900a
            regionid: 900
            hostname: localhost
            ipv4: 127.0.0.1
  '';
in
pkgs.testers.runNixOSTest {
  name = "tailscale-expiry";
  nodes.machine = {
    virtualisation.memorySize = 2048;
    services.headscale = {
      enable = true;
      port = 8080;
      settings = {
        server_url = "http://127.0.0.1:8080";
        prefixes.v4 = "100.64.0.0/10";
        derp = {
          urls = [ ];
          paths = [ derp ];
          auto_update_enabled = false;
        };
        dns = {
          base_domain = "tail.test";
          magic_dns = true;
          override_local_dns = false;
        };
      };
    };
    environment.systemPackages = [ pkgs.jq ];
  };
  testScript = ''
    import json
    import time

    start_all()
    machine.wait_for_unit("headscale")
    machine.wait_for_open_port(8080)
    machine.succeed("headscale users create test")
    key = machine.succeed("headscale preauthkeys -u 1 create --reusable --expiration 1h").strip().split()[-1]
    program = {"old": "${old}", "new": "${new}"}

    def cli(name, command):
        return f"{program.get(name, program['new'])}/bin/tailscale --socket=/run/ts-{name}.sock {command}"

    def join(name):
        machine.succeed(
            f"systemd-run --unit=ts-{name} {program.get(name, program['new'])}/bin/tailscaled"
            f" --tun=userspace-networking --port=0 --statedir=/var/lib/ts-{name} --socket=/run/ts-{name}.sock"
        )
        machine.wait_until_succeeds(f"test -S /run/ts-{name}.sock", timeout=30)
        machine.succeed("timeout 60 " + cli(name, f"up --login-server=http://127.0.0.1:8080 --auth-key={key} --hostname={name}"))

    def knows(name):
        status = json.loads(machine.succeed(cli(name, "status --json")))
        return sorted(peer["DNSName"].split(".")[0] for peer in (status["Peer"] or {}).values())

    join("ending")
    nodes = json.loads(machine.succeed("headscale nodes list -o json"))
    end = int(machine.succeed("date +%s")) + 75
    machine.succeed(f"headscale nodes expire -i {nodes[0]['id']} --expiry $(date -u -d @{end} +%Y-%m-%dT%H:%M:%SZ)")
    join("old")
    join("new")
    join("later")
    for name in ("old", "new"):
        machine.wait_until_succeeds(cli(name, "ip -4 later"), timeout=30)
    # A join sends everybody the whole list here. A new name goes out alone.
    ids = {n["given_name"]: n["id"] for n in json.loads(machine.succeed("headscale nodes list -o json"))}
    machine.succeed(f"headscale nodes rename -i {ids['later']} moved")
    for name in ("old", "new"):
        machine.wait_until_succeeds(cli(name, "ip -4 moved"), timeout=30)
        print(name, "before:", knows(name))
    assert int(machine.succeed("date +%s")) < end, "too slow: the key had ended already"

    # Headscale sends the whole list when a key ends too, which would hide it. So it
    # says nothing from here on. Tailscale looks by itself, 10 s after the end.
    machine.succeed("systemctl kill --signal=STOP headscale")
    for name in ("old", "new"):
        machine.wait_until_succeeds(f"journalctl -u ts-{name} | grep 'expiry timer triggered'", timeout=150)
    time.sleep(3)
    for name in ("old", "new"):
        print(name, "after:", knows(name))
    assert "moved" not in knows("old"), "the old one keeps it too: this shows nothing"
    assert "moved" in knows("new")
    machine.succeed(cli("new", "ip -4 moved"))
    machine.fail(cli("old", "ip -4 moved"))
  '';
}

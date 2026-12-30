# The move is broken off and tried again: the old server ran in between, and what
# it saved has to be in the vault that starts in the end.
off_log = "/tmp/between"


def forget_requests():
    cloud.succeed("systemctl restart fake-tailscale")
    cloud.wait_for_open_port(8000)


def offline(m):
    online(m.succeed("hostname").strip(), False)


def line(m, text):
    code, out = m.execute(f"({text}) 2>&1")
    print("LINE", m.name, "|", text, "| exit", code, "|", " / ".join(out.strip().splitlines())[:500])
    return code, out


def plain(log):
    """The old server, up again for some seconds, saves logins."""
    aka.succeed(
        f"systemd-run -q --unit old --collect -E DATA_FOLDER=/root/plain -E ROCKET_PORT=9000 -E ROCKET_ADDRESS=0.0.0.0 "
        f"-E WEB_VAULT_ENABLED=false -E I_REALLY_WANT_VOLATILE_STORAGE=true {SERVER}")
    cloud.wait_until_succeeds(f"curl -fs http://{IP['aka']}:9000/alive", timeout=60)
    cloud.succeed(f"{WRITER} write aka=http://{IP['aka']}:9000 {log} 8", timeout=90)
    aka.succeed("systemctl stop old")


with subtest("the way back: everybody stops, and leaves"):
    for m in (fuji, yari, aka):
        m.succeed("systemctl stop vault-keeper-vault")
        offline(m)
    aka.succeed("mkdir -p /root/plain; vault copy /root/plain")
    yari.succeed("mkdir -p /root/plain; vault copy /root/plain")
    time.sleep(20)
    code, out = line(yari, "vault leave")
    assert code == 0, out

with subtest("the first try, broken off before `free`"):
    line(fuji, "vault leave")
    code, out = line(aka, "vault leave")
    assert "the voters have no record" in out, out
    # The runbook has it typed again when that sentence did not come.
    code, out = line(aka, "vault leave")
    assert code == 0 and "the voters have no record" in out, out
    forget_requests()
    assert line(aka, "vault import /root/plain && systemctl start vault-keeper-vault")[0] == 0
    time.sleep(5)
    # `free` was forgotten: the old server's node has the name. The voters and the
    # other machines hear nothing of a try that cannot work.
    old = "http://localhost:8000/device/old"
    cloud.succeed(f"curl -fs --json '{{\"name\": \"vault\", \"online\": false}}' {old}/plain-server")
    for text in ("vault here", "vault here anyway"):
        code, out = line(aka, text)
        assert code != 0 and "nothing was started" in out and "has the name vault" in out, out
        assert "The voters have no record" in line(aka, "vault status")[1]
    cloud.succeed(f"curl -fs -X DELETE {old}")
    aka.succeed("systemctl stop vault-keeper-vault")
    plain(off_log)

with subtest("the second try without `leave`: nothing starts the old copy"):
    assert line(aka, "vault import /root/plain && touch /root/went-on")[0] != 0
    aka.fail("test -e /root/went-on")
    aka.succeed("systemctl start vault-keeper-vault")
    time.sleep(8)
    for text in ("vault here", "vault here anyway"):
        code, out = line(aka, text)
        assert code != 0 and "import" in out, out
    # Also when the machine starts again.
    aka.succeed("systemctl restart vault-keeper-vault")
    time.sleep(8)
    assert line(aka, "vault here anyway")[0] != 0
    assert answers() == []

with subtest("also when `import` stopped before it looked at the copy"):
    assert line(aka, "vault import /root/plain")[0] != 0
    assert line(aka, "vault here anyway")[0] != 0

with subtest("with `leave` before it, everything is there"):
    aka.succeed("systemctl stop vault-keeper-vault")
    offline(aka)
    assert "the voters have no record" in line(aka, "vault leave")[1]
    forget_requests()
    code, out = line(aka, "vault import /root/plain && systemctl start vault-keeper-vault && vault free && vault here")
    assert code == 0, out
    assert lost(off_log) == 0
    for m in (yari, fuji):
        m.succeed("systemctl start vault-keeper-vault")
    wait_ready("yari")
    wait_ready("fuji")

with subtest("the voters know a vault: import refuses, and the vault goes on"):
    fuji.succeed("systemctl stop vault-keeper-vault")
    offline(fuji)
    fuji.succeed("mkdir -p /root/plain; vault copy /root/plain")
    assert line(fuji, "vault leave")[0] == 0
    code, out = line(fuji, "vault import /root/plain")
    assert code != 0 and "aka" in out, out
    # Typed by mistake where the keeper only waits: it can still take over.
    assert line(yari, "vault import /root/plain")[0] != 0
    log = save("goes-on", 6)
    print(yari.succeed("vault here"))
    wait_holder("yari")
    assert lost(log) == 0 and lost(off_log) == 0

with subtest("a machine that was away while the others left starts nothing alone"):
    aka.succeed("systemctl stop vault-keeper-vault")
    yari.succeed("systemctl stop vault-keeper-vault")
    offline(aka)
    offline(yari)
    time.sleep(20)
    code, out = line(fuji, "vault import /root/plain")
    assert code != 0 and "the voters have a record" in out, out
    code, out = line(yari, "vault leave")
    assert "the voters have no record" in out, out
    forget_requests()
    online("aka", True)
    aka.succeed("systemctl start vault-keeper-vault")
    time.sleep(8)
    assert line(aka, "vault here")[0] != 0
    time.sleep(30)
    assert answers() == []

with subtest("only root and the keeper reach the server behind the keeper's back"):
    port = "curl -s -m 3 -o /dev/null http://127.0.0.1:8222/alive"
    assert line(aka, "vault here anyway")[0] == 0
    aka.succeed(port)
    aka.fail(f"runuser -u nobody -- {port}")
    aka.succeed("systemctl stop vault-keeper-vault")
    aka.fail("iptables -S OUTPUT | grep 8222")

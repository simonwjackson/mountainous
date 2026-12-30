# What every scenario of vault-keeper-vm.nix starts with: three machines that
# hold copies of one vault, and the ways to hurt them.
import json
import time

hosts = {"aka": aka, "yari": yari, "fuji": fuji}
results = []
dead = set()  # Asking a machine that is off would start it.


def up():
    return [m for n, m in hosts.items() if n not in dead]



def holder():
    for m in up():
        code, out = m.execute("timeout 8 vault status")
        if code == 0:
            for line in out.splitlines():
                if line.startswith("Voters: ") and " holds the vault, term" in line:
                    return line.split()[1]
    return None


def wait_holder(want, seconds=120):
    start = time.time()
    while time.time() - start < seconds:
        if holder() == want and cloud.execute(f"curl -fs -m 2 http://{ADDRESS[want]}/api/config")[0] == 0:
            return time.time() - start
        time.sleep(0.5)
    for m in up():
        print(m.execute("journalctl -u vault-keeper-vault -n 40 --no-pager; timeout 8 vault status")[1])
    raise Exception(f"the vault did not come to {want}")


def wait_ready(name, seconds=90):
    start = time.time()
    while time.time() - start < seconds:
        for m in up():
            if f"{name}: ready to take over" in m.execute("timeout 8 vault status")[1]:
                return
        time.sleep(0.5)
    raise Exception(f"{name} is not ready")


ADDRESS = {pair.split("=")[0]: pair.split("//")[1] for pair in URLS.split(",")}
IP = {name: address.split(":")[0] for name, address in ADDRESS.items()}


def case(title, turns, act):
    """Run `act` while the writer saves; then nothing may be lost."""
    log = "/tmp/" + title.replace(" ", "-")
    cloud.succeed(f"systemd-run -q --unit writer --collect {WRITER.replace('python3', PYTHON)} write {URLS} {log}")
    time.sleep(4)
    act()
    # Until the writer saves again.
    cloud.wait_until_succeeds(f"test $(grep -c saved {log}) -gt 0 && tail -n 40 {log} | grep -q saved", timeout=60)
    time.sleep(4)
    cloud.succeed(f"touch {log}.stop")
    cloud.wait_until_fails("systemctl is-active writer", timeout=30)
    out = json.loads(cloud.succeed(f"{WRITER} check {URLS} {log}"))
    results.append({"case": title, **out})
    print("RESULT", json.dumps(results[-1]))
    assert out["lost"] == 0, out
    assert out["told"] > 10, out
    assert out["turns"] == turns, out


def cut(m, others):
    m.succeed("iptables -N cut; iptables -I INPUT -j cut; iptables -I OUTPUT -j cut")
    for o in others:
        m.succeed(f"iptables -A cut -s {o} -j DROP; iptables -A cut -d {o} -j DROP")


def heal(m):
    m.succeed("iptables -F cut")


start_all()
PYTHON = cloud.succeed("readlink -f $(which python3)").strip()
for m in (rakku, yari, fuji):
    m.wait_for_unit("etcd.service", timeout=60)
for m in hosts.values():
    m.wait_for_unit("vault-keeper-vault.service")
cloud.wait_for_unit("fake-tailscale.service")

with subtest("no machine starts an empty vault"):
    time.sleep(8)
    assert holder() is None

with subtest("the first copy comes from a folder"):
    aka.succeed("mkdir -p /tmp/seed")
    aka.succeed(
        f"systemd-run -q --unit seed --collect -E DATA_FOLDER=/tmp/seed -E ROCKET_PORT=9000 -E ROCKET_ADDRESS=0.0.0.0 "
        f"-E SIGNUPS_ALLOWED=true -E WEB_VAULT_ENABLED=false -E I_REALLY_WANT_VOLATILE_STORAGE=true {SERVER}")
    aka.succeed("iptables -I INPUT -p tcp --dport 9000 -j ACCEPT")
    cloud.wait_until_succeeds(f"curl -fs http://{IP['aka']}:9000/alive", timeout=60)
    cloud.succeed(f"{WRITER} seed http://{IP['aka']}:9000")
    aka.succeed("systemctl stop seed; systemctl stop vault-keeper-vault; chown -R vault-keeper /tmp/seed")
    config = aka.succeed("systemctl cat vault-keeper-vault | grep -o '/nix/store/[^ ]*json'").strip()
    aka.succeed(f"runuser -u vault-keeper -- env PATH=$PATH {KEEPER} import {config} /tmp/seed")
    aka.succeed("systemctl start vault-keeper-vault")
    # The voters do not know the vault yet, so nobody starts it unasked.
    time.sleep(8)
    assert holder() is None
    print(aka.succeed("vault here"))
    wait_holder("aka")
    wait_ready("yari")
    wait_ready("fuji")


CLOUD = "192.168.1.2"
D = "/var/lib/vault-keeper-vault"


def save(name, seconds=20):
    for i in range(6):
        log = f"/tmp/{name}-{i}"
        cloud.succeed(f"{WRITER} write {URLS} {log} {seconds}", timeout=seconds + 60)
        n = int(cloud.succeed(f"grep -c saved {log} || true"))
        print("SAVE", name, "told saved:", n, "by", cloud.succeed(f"awk -F'\\t' '$2==\"saved\"{{print $4}}' {log} | sort | uniq -c").strip())
        if n:
            return log
    raise Exception("nothing was saved")


def lost(log):
    code, out = cloud.execute(f"{WRITER} check {URLS} {log} 2>/dev/null")
    print("CHECK", log, code, out.strip()[:300])
    return json.loads(out)["lost"]


def online(name, on):
    cloud.succeed(f"curl -fs --json '{{\"online\": {str(on).lower()}}}' http://localhost:8000/device/{name}/online")


def oracle(on):
    for n, m in (("yari", yari), ("fuji", fuji)):
        if on:
            m.unblock(); dead.discard(n)
        else:
            m.block(); dead.add(n)
        online(n, on)


def off(m, name):
    m.crash(); dead.add(name); online(name, False)


def on_(m, name):
    m.start(); dead.discard(name); m.wait_for_unit("vault-keeper-vault.service"); online(name, True)


def answers():
    return [n for n in ADDRESS if cloud.execute(f"curl -fs -m 2 http://{ADDRESS[n]}/api/config")[0] == 0]


def look():
    print("LOOK holder", holder(), "answers", answers())
    for n, m in hosts.items():
        if n in dead:
            continue
        print("SAVE", n, "| aside:", m.execute(f"ls {D}/aside | tr '\\n' ' '")[1], "| alerts:", m.execute("journalctl -u vault-keeper-vault --no-pager -o cat | grep '^alert' | cut -c1-260")[1])
        print("STATUS", n, m.execute("timeout 8 vault status")[1])


wait_ready("yari")


def alerts(m, word):
    return word in m.execute("journalctl -u vault-keeper-vault --no-pager -o cat | grep '^alert'")[1]


def aside(m, log):
    """How many of the logins that were told to be saved lie in what this machine set aside?"""
    told = cloud.succeed(f"awk -F'\t' '$2==\"saved\"{{print $6}}' {log}").split()
    there = m.succeed(f"for f in {D}/aside/*/db.sqlite3; do test -e $f && sqlite3 $f 'select uuid from ciphers'; done; true").split()
    return len(told), len(set(told) & set(there))

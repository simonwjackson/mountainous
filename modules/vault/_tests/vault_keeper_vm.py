# The script of vault-keeper-vm.nix.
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
    wait_holder("aka")
    wait_ready("yari")
    wait_ready("fuji")

with subtest("a move by hand"):
    case("move", ["aka", "yari"], lambda: print(yari.succeed("vault move yari")))
    case("move back", ["yari", "aka"], lambda: (wait_ready("aka"), print(aka.succeed("vault here"))))
    wait_ready("yari")

with subtest("the keeper is killed: the same machine goes on"):
    case("keeper killed", ["aka"], lambda: (aka.succeed("systemctl kill -s KILL vault-keeper-vault"), time.sleep(2), wait_holder("aka")))
    assert aka.succeed("(grep -l -a '^DATA_FOLDER=' -z /proc/[0-9]*/environ 2>/dev/null || true) | wc -l").strip() == "1"
    wait_ready("yari")


def crash():
    aka.crash()
    dead.add("aka")
    wait_holder("yari")




def backup():
    """The commands of vault-backup.nix. How many logins are in it?"""
    aka.succeed("rm -rf /root/copy /root/dump; mkdir -m 700 /root/copy /root/dump; mkdir -p /root/about; echo 1 >/root/about/x")
    config = aka.succeed("systemctl cat vault-keeper-vault | grep -o '/nix/store/[^ ]*json'").strip()
    aka.succeed(f"{KEEPER} export {config} /root/copy && vault-dump /root/dump /root/copy /nonexistent /root/about")
    aka.succeed("test -s /root/dump/data/rsa_key.pem")
    return int(aka.succeed("sqlite3 /root/dump/data/db.sqlite3 'select count(*) from ciphers'"))


def saved(log):
    return int(cloud.succeed(f"grep -c '\tsaved\t' {log} || true"))


with subtest("an invitation reaches the other machines, and leaves nothing open"):
    print(aka.succeed("vault-invite new@example.invalid"))
    aka.succeed("test ! -e /run/vault-keeper-vault-invite")
    assert "404" in cloud.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' http://{ADDRESS['aka']}/admin")
    for m in (aka, yari):
        config = m.succeed("systemctl cat vault-keeper-vault | grep -o '/nix/store/[^ ]*json'").strip()
        m.succeed(f"mkdir -p /root/invited; {KEEPER} export {config} /root/invited")
        m.succeed("test $(sqlite3 /root/invited/db.sqlite3 'select count(*) from invitations') = 1")
    print(yari.fail("vault-invite other@example.invalid 2>&1"))
    yari.succeed("test ! -e /run/vault-keeper-vault-invite")

with subtest("the backup goes on while another machine holds the vault"):
    before = backup()

    def elsewhere():
        aka.succeed("vault move yari")
        time.sleep(3)
        told = saved("/tmp/backup")
        inside = backup() - before
        print(f"BACKUP told {told}, in the copy {inside}")
        assert inside >= told > 0

    case("backup", ["aka", "yari"], elsewhere)
    cut(aka, ["192.168.1.3", "192.168.1.4", "192.168.1.5"])
    config = aka.succeed("systemctl cat vault-keeper-vault | grep -o '/nix/store/[^ ]*json'").strip()
    print(aka.fail(f"mkdir -p /root/late; timeout 60 {KEEPER} export {config} /root/late 2>&1"))
    aka.fail("test -e /root/late/db.sqlite3")
    heal(aka)
    wait_ready("aka")
    aka.succeed("vault here; iptables -D INPUT -j cut; iptables -D OUTPUT -j cut; iptables -X cut")
    wait_ready("yari")

with subtest("the holder loses its power"):
    case("power", ["aka", "yari"], crash)

with subtest("it comes back, takes a fresh copy, and does not take the vault"):
    aka.start()
    dead.clear()
    aka.wait_for_unit("vault-keeper-vault.service")
    wait_ready("aka")
    assert holder() == "yari"
    case("home again", ["yari", "aka"], lambda: print(aka.succeed("vault here")))
    wait_ready("yari")


def network():
    everybody = [a for a in MACHINES if a != IP["aka"]]
    cut(aka, everybody)
    wait_holder("yari")


MACHINES = ["192.168.1.3", "192.168.1.4", "192.168.1.5"]
with subtest("the holder is cut off from the other machines, but not from the people"):
    case("cut off", ["aka", "yari"], network)
    heal(aka)
    wait_ready("aka")
    print(aka.succeed("ls /var/lib/vault-keeper-vault/aside /var/lib/vault-keeper-vault"))
    aka.succeed("vault here")
    wait_ready("yari")


def freeze_all():
    aka.succeed("echo 1 >/sys/fs/cgroup/system.slice/vault-keeper-vault.service/cgroup.freeze")
    wait_holder("yari")
    time.sleep(3)
    aka.succeed("echo 0 >/sys/fs/cgroup/system.slice/vault-keeper-vault.service/cgroup.freeze")
    time.sleep(6)


with subtest("the holder freezes, and wakes after its time"):
    # The outside watchdog is off, so that the holder really wakes up.
    aka.succeed("mkdir -p /run/systemd/system/vault-keeper-vault.service.d; printf '[Service]\\nWatchdogSec=0\\n' >/run/systemd/system/vault-keeper-vault.service.d/test.conf; systemctl daemon-reload; systemctl restart vault-keeper-vault")
    wait_holder("aka")
    wait_ready("yari")
    case("frozen", ["aka", "yari"], freeze_all)
    aka.succeed("rm -r /run/systemd/system/vault-keeper-vault.service.d; systemctl daemon-reload; systemctl restart vault-keeper-vault")
    wait_ready("aka")
    aka.succeed("vault here")
    wait_ready("yari")

with subtest("a frozen holder is killed without the network"):
    aka.succeed("kill -STOP $(systemctl show -p MainPID --value vault-keeper-vault)")
    aka.wait_until_succeeds("journalctl -u vault-keeper-vault | grep -q 'Watchdog timeout'", timeout=20)
    wait_holder("aka")
    wait_ready("yari")
    wait_ready("fuji")

with subtest("the last machine gives the vault back by itself"):
    fuji.succeed("vault move fuji")
    case("visitor leaves", ["fuji", "aka"], lambda: wait_holder("aka", 150))
    wait_ready("yari")
    wait_ready("fuji")


def oracle_away():
    yari.block()
    fuji.block()
    dead.update(("yari", "fuji"))
    for name in ("yari", "fuji"):
        cloud.succeed(f"curl -fs --json '{{\"online\": false}}' http://localhost:8000/device/{name}/online")
    aka.wait_until_fails(f"curl -fs -m 2 http://{ADDRESS['aka']}/api/config", timeout=60)
    print(aka.succeed("vault here"))


with subtest("Oracle is away: one command starts the vault"):
    case("by hand", ["aka"], oracle_away)
    aka.succeed("systemctl kill -s KILL vault-keeper-vault")
    aka.wait_until_succeeds(f"curl -fs -m 2 http://{ADDRESS['aka']}/api/config", timeout=60)


def oracle_back():
    yari.unblock()
    fuji.unblock()
    dead.clear()
    for name in ("yari", "fuji"):
        cloud.succeed(f"curl -fs --json '{{\"online\": true}}' http://localhost:8000/device/{name}/online")
    wait_holder("aka", 150)
    wait_ready("yari")
    wait_ready("fuji")


with subtest("Oracle returns: nobody else starts it"):
    case("oracle back", ["aka"], oracle_back)
    aka.fail("test -e /var/lib/vault-keeper-vault/by-hand")

with subtest("every copy is the same"):
    time.sleep(3)
    sums = {n: m.succeed("sha256sum /var/lib/vault-keeper-vault/copy/db-*.sqlite3 | cut -d' ' -f1").strip() for n, m in hosts.items()}
    print(sums)
    assert len(set(sums.values())) == 1, sums

print("ALL", json.dumps(results))

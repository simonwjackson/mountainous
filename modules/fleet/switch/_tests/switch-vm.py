# The cases; switch-vm.nix gives `old`, `new` and `quick`.
def case(name, start):
    print(f"CASE ok: {name} ({time.monotonic() - start:.0f} s)")


def there():
    return target.succeed("readlink -f /run/current-system").strip()


def starts():
    """What the boot loader is told, and the profile."""
    entry = target.succeed("awk '$1 == \"default\" { print $2 }' /boot/loader/loader.conf").strip()
    loader = re.search(r"init=(\S+)/init", target.succeed(f"cat /boot/loader/entries/{entry}"))[1]
    profile = target.succeed("readlink -f /nix/var/nix/profiles/system").strip()
    assert loader == profile, (loader, profile)
    return loader


def reached():
    hub.wait_until_succeeds("ssh -F /dev/null -o BatchMode=yes -o ConnectTimeout=5 -o HostKeyAlias=target root@$(tailscale ip -4 target) true", timeout=120)


def nothing_left():
    # The record is written first; the machine is done when /run says so too (it is empty after a start).
    # After going back it first watches its units for 30 s.
    target.wait_until_succeeds("[ ! -e /run/fleet-switch ] || grep -xE 'good|back|left|alarm' /run/fleet-switch/state", timeout=120)
    target.succeed("! systemctl is-active fleet-switch-back.timer")
    target.succeed("cat /proc/sys/kernel/panic | grep -x 0; [ ! -e /run/fleet-switch/watchdog ]")
    target.succeed("busctl get-property org.freedesktop.systemd1 /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager RuntimeWatchdogUSec | grep -x 't 0'")


def restarted():
    """The machine restarts by itself: the shell of the test is a new one then."""
    target.connected = False
    target.wait_for_unit("multi-user.target")


def switch(name, wanted, minutes="2", more="", restarts=False):
    began = time.monotonic()
    code, out = hub.execute(f"fleet switch target --system {new.get(name, name)} --minutes {minutes} {quick} {more} 2>&1", timeout=1000)
    print(out)
    assert code == wanted, f"{name}: {code}, wanted {wanted}"
    if restarts:
        restarted()
    return out, began


def went_back(name, words, **more):
    out, began = switch(name, 1, **more)
    assert re.search(words, out), f"{name}: no '{words}'"
    assert there() == old and starts() == old
    target.succeed("systemctl is-active web.service sshd.service tailscaled.service")
    nothing_left()
    reached()
    case(f"{name}: it goes back", began)


def begin(name, more=""):
    """In the background, until the machine runs it."""
    hub.succeed(f"fleet switch target --system {new[name]} {quick} {more} >/tmp/out 2>&1 & echo $! >/tmp/pid")
    target.wait_until_succeeds(f"[ $(readlink -f /run/current-system) = {new[name]} ] && [ -s /run/fleet-switch/code ]", timeout=100)


def booted_since(boot):
    return target.succeed("cat /proc/sys/kernel/random/boot_id").strip() != boot


hub.start()
target.start(allow_reboot=True)
hub.wait_for_unit("headscale")
hub.wait_for_open_port(443)
hub.succeed("headscale users create test")
key = hub.succeed("headscale preauthkeys -u 1 create --reusable").strip().splitlines()[-1]
for machine in (hub, target):
    machine.wait_for_unit("tailscaled")
    machine.succeed(f"timeout 60 tailscale up --login-server https://hub --auth-key {key}")
hub.succeed("install -d -m 700 /root/.ssh; install -m 600 KEYFILE /root/.ssh/id_ed25519")
target.wait_for_unit("multi-user.target")
print(target.send_monitor_command("info block"))
print(target.send_monitor_command("block_resize drive1 16G"))
print(target.succeed("root=$(findmnt -no SOURCE /); part=$(cat /sys/class/block/$(basename $(readlink -f $root))/partition); growpart /dev/vda $part; resize2fs $root; df -h / /boot"))
host = target.succeed("cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub").strip()
hub.succeed(f"echo 'target {host}' >/root/.ssh/known_hosts")
hub.succeed("mkdir -p $MOUNTAINOUS/modules/hosts; cd $MOUNTAINOUS; echo '{ }' >modules/hosts/target.nix; git init -q; git add .; git -c user.name=t -c user.email=t@t commit -qm t")
target.wait_until_succeeds("systemctl --user -M ann@ is-active hers.service", timeout=60)
reached()
assert there() == old and starts() == old
generations = lambda: target.succeed("ls -d /nix/var/nix/profiles/system-*-link").split()

with subtest("what is refused, and changes nothing"):
    out, began = switch("other-start", 2)
    assert "what only a start of the machine can try: kernel-params" in out
    out, _ = switch("/nix/store/00000000000000000000000000000000-nixos-system-target-1", 2)
    code, out = hub.execute(f"MOUNTAINOUS=/nowhere fleet switch target --system {new['good']} --prepare 2>&1")
    assert code == 0 and "cannot read modules/hosts/target.nix" in out and "does not restart by itself" in out, out
    code, out = hub.execute("fleet switch fuji abc 2>&1")
    assert code == 2 and "forgerie-update" in out
    assert there() == old and starts() == old
    case("another kernel's start, a system that is not there, fuji: refused", began)

with subtest("too little room: refused before anything changes"):
    began = time.monotonic()
    fill = lambda at, leaves: target.succeed(f"fallocate -l $(($(df -B1 --output=avail {at} | tail -n 1) - {leaves} * 1048576)) {at}/filled; df -h {at}")
    fill("/", 500)
    out, _ = switch("good", 2)
    assert re.search(r"too little room on /: 0.5 GiB free, 1.0 GiB needed", out), out
    target.succeed("rm /filled")
    target.succeed("head -c $(($(df -B1 --output=avail /boot | tail -n 1) - 20 * 1048576)) /dev/zero >/boot/filled; sync")
    out, _ = switch("good", 2, more="--prepare")
    assert "too little room on /boot" in out, out
    target.succeed("rm /boot/filled; [ ! -e /run/fleet-switch ]")
    assert there() == old and starts() == old
    case("too little room on / or /boot: refused, with the numbers", began)

with subtest("votes of the vault: another's that stays away holds a switch back, unless somebody says why"):
    began = time.monotonic()
    away = lambda which, when="": target.succeed(f"rm -f /run/votes-asked; echo {which} >/run/vote-away{when}")
    all_there = lambda: target.succeed("rm -f /run/vote-away* /run/votes-asked")
    away("100.64.0.9")
    out, _ = switch("good", 2)
    assert "other votes do not answer: third." in out and "100.64" not in out, out
    target.succeed("grep -x 3 /run/votes-asked; [ ! -e /run/fleet-switch ]")
    out, _ = switch("good", 0, more="--prepare")
    assert "would be REFUSED now" in out and "do not answer: third" in out, out
    for words in ("''", "' '", "'?'"):
        out, _ = switch("good", 2, more=f"--votes-away {words}")
        assert "needs words" in out, out
    target.succeed("[ ! -e /run/fleet-switch ]")
    assert there() == old and starts() == old
    case("another vote is away: refused by name, --prepare says so, and the flag needs words", began)

    began = time.monotonic()
    out, _ = switch("good", 0, minutes="4", more="""--votes-away 'its disk is 100% full, $HOME "too"'""")
    assert out.index("NO MAJORITY until etcd is back on target") < out.index("the vault has NO MAJORITY until etcd is back here"), out
    reason = """third: its disk is 100% full, $HOME "too\""""
    status = hub.succeed("fleet status target")
    assert f"votes-away: {reason}" in status, status
    target.succeed("grep -F 'it was switched all the same: its disk is 100% full, $HOME \"too\"' /nix/var/fleet-switch/log")
    # Back to the older system, after the confirmation: a new switch, so it asks too.
    out, _ = switch(old, 2)
    assert "other votes do not answer: third." in out, out
    out, _ = switch(old, 0, minutes="4", more="--votes-away 'the new one is no good'")
    assert there() == old and starts() == old
    all_there()
    case("another vote is away, with a reason: GOOD, also to the older system; the reason is in the record and the log", began)

    began = time.monotonic()
    away("100.64.0.1")  # its etcd runs, and does not answer
    out, _ = switch("good", 0)
    assert "MAJORITY" not in out, out
    assert "votes-away" not in hub.succeed("fleet status target")
    all_there()
    target.succeed("systemctl stop etcd")
    switch(old, 0)
    target.succeed("systemctl start etcd")
    # An election: nobody answers once, then another one is slow.
    all_there()
    target.succeed("printf '100.64.0.1\n100.64.0.8\n100.64.0.9\n' >/run/vote-away-1; echo 100.64.0.8 >/run/vote-away-2; echo 100.64.0.9 >/run/vote-away-3")
    out, _ = switch("good", 0)
    target.succeed("grep -x 3 /run/votes-asked")
    all_there()
    switch(old, 0)
    assert there() == old and starts() == old
    case("its own vote is broken or stopped, or the votes elect: GOOD without a word", began)

with subtest("the other votes go away in the middle: the way back never asks them"):
    began = time.monotonic()
    begin("good", "--minutes 4 --calm 60")
    target.succeed("echo 100.64.0.9 >/run/vote-away")
    hub.succeed("fleet back target")
    hub.wait_until_succeeds("! pgrep -f [f]leet.py", timeout=200)
    assert there() == old and starts() == old
    nothing_left()
    target.succeed("rm /run/vote-away")
    # By itself too: what it is there for stops, and nobody asks for the way back.
    begin("good", "--minutes 4 --calm 60")
    target.succeed("echo 100.64.0.9 >/run/vote-away; systemctl stop web.service")
    hub.wait_until_succeeds("! pgrep -f [f]leet.py", timeout=200)
    assert there() == old and starts() == old
    target.succeed("systemctl is-active web.service")
    nothing_left()
    # And with no caller at all, when the time is up.
    target.succeed("rm /run/vote-away")
    begin("good", "--minutes 1.5 --calm 60")
    target.succeed("echo 100.64.0.9 >/run/vote-away")
    hub.succeed("pkill -9 -f [f]leet.py")
    target.wait_until_succeeds(f"[ $(readlink -f /run/current-system) = {old} ]", timeout=200)
    nothing_left()
    assert there() == old and starts() == old
    target.succeed("rm /run/vote-away")
    case("the other votes go away during a switch: it goes back by hand, by itself, and without a caller", began)

with subtest("a folder bound to another place is no change of the disks"):
    out, began = switch("more-disk", 2)
    assert "what only a start of the machine can try: etc/fstab" in out, out
    target.succeed("mkdir -p /var/kept")
    out, _ = switch("more-bound", 0)
    target.succeed("findmnt /var/lib/bound")
    switch(old, 0)
    case("a new bind mount: GOOD, and mounted; another file system: refused", began)

with subtest("not well: it goes back"):
    # What restarted while the machine started has to be long ago: the case is a machine with nothing on that list.
    time.sleep(125)
    went_back("other-loops", "restless.service started again")
    target.succeed("[ -e /run/fleet-switch/looping ] && [ ! -s /run/fleet-switch/looping ]")
    went_back("no-ssh", "not reached over the tailnet by ssh")
    went_back("no-tailnet", "not reached over the tailnet by ssh")
    went_back("web-fails", "web.service failed")
    went_back("web-loops", "web.service (started again|is activating)|does not answer")
    went_back("web-silent", "http:8080/ does not answer")
    went_back("start-hangs", "the switch itself ended with 124")
    went_back("no-entry", "could not be entered for the next start")

with subtest("a service that no target starts stops with what it needs"):
    out, began = switch("helper-changes", 0, more="--never-restart")
    assert re.search(r"did not come back by itself, and was started once: leaner\.service", out), out
    assert not re.search(r"^would .*leaner", out, re.M), "the dry run says it now"
    assert "does not restart by itself" in out, out
    target.succeed("systemctl is-active leaner.service helper.service", "grep -x no /run/fleet-switch/restart", "grep -x leaner.service /run/fleet-switch/others")
    # It needs longer than its start is waited for: it is there in the end, and that is what counts. Two jobs end meanwhile.
    target.succeed("systemctl start long-job.service timed-job.service")
    time.sleep(125)
    target.succeed("touch /run/leaner-slow; systemctl is-active long-job.service timed-job.service")
    out, _ = switch(old, 0, minutes="5", more="--patience 120")
    assert re.search(r"was started once: leaner\.service", out) and not re.search(r"was started once:.*-job", out), out
    target.succeed("rm /run/leaner-slow; systemctl is-active leaner.service")
    for job in ("long-job", "timed-job"):
        target.succeed(f"! systemctl is-active {job}.service", f"[ $(wc -l </run/runs-of-{job}) = 1 ]", f"! grep {job} /run/fleet-switch/others")
    switch("helper-changes", 0)
    target.succeed("systemctl start leaner.service")  # it ran too short a time to be on the list
    time.sleep(125)
    target.succeed("touch /run/leaner-bad")
    out, _ = switch(old, 1)
    assert "leaner.service" in out and there() == starts() == new["helper-changes"], out
    target.succeed("rm /run/leaner-bad; systemctl reset-failed leaner.service; systemctl start leaner.service")
    time.sleep(125)
    switch(old, 0)
    target.succeed("systemctl is-active leaner.service")
    case("a service over D-Bus or by hand stops with what it needs: started once, and named, also when it is slow; a job does not run twice; when it cannot start: back", began)

with subtest("a unit has only stopped"):
    went_back("quiet-ends", "quiet.service ran before and does not run")
    # It was started again a moment ago, on the way back.
    out, began = switch("quiet-ends", 0)
    target.succeed("! systemctl is-active quiet.service", "! grep -x quiet.service /run/fleet-switch/ran")
    switch(old, 0)
    case("the same, but it ran only since a moment ago: GOOD", began)
    time.sleep(125)
    target.succeed("systemctl is-active quiet.service; systemctl start on-demand.service; systemctl is-active dropped.service")
    out, began = switch("fewer", 0)
    assert re.search(r"does NOT have it any more:.* dropped\.service", out), out
    target.succeed("! systemctl is-active dropped.service", "! systemctl is-active on-demand.service", "! grep -E 'dropped|on-demand.service' /run/fleet-switch/ran")
    target.succeed("grep -x quiet.service /run/fleet-switch/ran", "grep -x with-socket.service /run/fleet-switch/ran")
    switch(old, 0)
    case("what the new system drops, or a socket starts when needed, may stop: GOOD, and it was named before", began)

with subtest("a unit of the system before takes longer than two minutes to come back"):
    boot = target.succeed("cat /proc/sys/kernel/random/boot_id").strip()
    target.succeed("touch /run/slow-up")
    out, began = switch("slow-back", 1, minutes="4")
    assert "slow-up.service" in out and time.monotonic() - began > 150, out
    assert not booted_since(boot) and there() == old and starts() == old
    target.succeed("systemctl is-active slow-up.service; rm /run/slow-up")
    case("a unit needs three minutes to come back: the machine waits, and does not restart", began)

for every in (2, 20):
    with subtest(f"after going back a unit crashes every {every} s"):
        boot = target.succeed("cat /proc/sys/kernel/random/boot_id").strip()
        target.succeed(f"echo {every} >/run/brittle; echo >/nix/var/fleet-switch/log")
        # Not well at any time before the restart, which takes the reason away.
        out, began = switch("brittle-back", 1, minutes="4", restarts=True)
        assert booted_since(boot) and there() == old and starts() == old
        target.succeed("grep 'brittle.service does not run, or starts again and again' /nix/var/fleet-switch/log")
        target.wait_until_succeeds("systemctl is-active brittle.service web.service", timeout=60)
        reached()
        case(f"after going back a unit crashes every {every} s: it is not taken for well", began)

with subtest("sshd begins anew by chance just before the switch"):
    # In the ten seconds in which the machine looks what runs.
    target.succeed("systemd-run -E PATH=/run/current-system/sw/bin sh -c 'rm -rf /run/fleet-switch; until [ -e /run/fleet-switch/looping ]; do sleep 0.2; done; sleep 3; systemctl restart sshd; touch /run/sshd-anew'")
    out, began = switch("good", 0)
    target.succeed("[ -e /run/sshd-anew ]; grep -x sshd.service /run/fleet-switch/units && grep -x tailscaled.service /run/fleet-switch/units")
    switch(old, 0)
    case("sshd begins anew just before the switch: it stays in the list of what has to come back", began)

with subtest("the system before names nothing that answers"):
    out, began = switch("names-nothing", 0)
    out, _ = switch("web-silent", 1)
    assert re.search(r"has the system before again, reached over the tailnet by ssh, http:8080/", out), out
    target.succeed("systemctl stop web.service")
    out, _ = switch(old, 0)
    assert "SILENT ALREADY, before the switch: http:8080/ does not answer" in out, out
    assert there() == starts() == old
    case("no names before: asked for what the new one names; silent before: said, and GOOD once it answers", began)

with subtest("units of an account"):
    hers = lambda: target.succeed("systemctl --user -M ann@ show hers.service -p InvocationID").strip()
    before = hers()
    out, began = switch("her-units", 0, more="--prepare")
    assert re.search(r"would restart these units of ann, which the dry run does not say: hers\.service", out), out
    assert re.search(r"would stop these units of ann, which the new system does not have: hers-too\.service", out), out
    assert hers() == before
    # Her systemd hangs: nothing waits for it, and it is said.
    pid = target.succeed("systemctl show user@$(id -u ann).service -p MainPID --value").strip()
    target.succeed(f"kill -STOP {pid}")
    asked = time.monotonic()
    out, _ = switch("her-units", 0, more="--prepare")
    asked = time.monotonic() - asked
    target.succeed(f"kill -CONT {pid}")
    assert "could not ask ann" in out and "of ann, which" not in out and asked < 60, (asked, out)
    target.wait_until_succeeds("systemctl --user -M ann@ is-active hers.service", timeout=30)
    switch("her-units", 0)
    assert hers() != before
    target.succeed("! systemctl --user -M ann@ is-active hers-too.service")
    out, _ = switch("her-units", 0)
    assert "of ann" not in out, out
    switch(old, 0)
    case("what a switch restarts and stops of an account's units is named, and so it is; one whose systemd hangs holds nothing up", began)

with subtest("a unit that starts again and again already"):
    target.succeed("systemctl start loops-already.service")
    target.wait_until_succeeds("systemctl show loops-already.service -p NRestarts | grep -vx NRestarts=0", timeout=30)
    out, began = switch("good", 0)
    assert re.search(r"starts again and again already.*loops-already\.service", out), out
    target.succeed("systemctl stop loops-already.service")
    switch(old, 0)
    case("a unit that kept starting again before the switch: named, and GOOD", began)

with subtest("the caller is killed in the middle"):
    began = time.monotonic()
    begin("good", "--minutes 1")
    hub.succeed("pkill -9 -f [f]leet.py")
    target.wait_until_succeeds("grep -x state=back /nix/var/fleet-switch/record", timeout=120)
    assert there() == old and starts() == old
    nothing_left()
    assert "not confirmed within 60 s" in hub.succeed("fleet status target")
    case("the caller is killed: it goes back when the time is up", began)

with subtest("the power goes in the middle"):
    began = time.monotonic()
    begin("good", "--minutes 4")
    target.crash()
    target.start(allow_reboot=True)
    target.wait_for_unit("multi-user.target")
    assert there() == old and starts() == old
    hub.wait_until_succeeds("! pgrep -f [f]leet.py", timeout=300)
    out = hub.succeed("cat /tmp/out")
    print(out)
    assert "the machine restarted before the switch was confirmed" in out
    nothing_left()
    case("the power goes in the middle: it starts with the system before", began)

with subtest("the power goes between the profile and the boot loader"):
    began = time.monotonic()
    begin("good", "--minutes 4")
    hub.succeed("pkill -9 -f [f]leet.py")
    target.succeed(f"sed -i 's/^state=.*/state=confirming/; s/^entered=.*/entered=yes/' /nix/var/fleet-switch/record; nix-env -p /nix/var/nix/profiles/system --set {new['good']}; sync")
    target.crash()
    target.start(allow_reboot=True)
    target.wait_for_unit("multi-user.target")
    reached()
    assert "state: back" in hub.succeed("fleet status target")
    assert there() == old and starts() == old
    case("the power goes in the confirmation: the system before, and its profile", began)

with subtest("two at once"):
    began = time.monotonic()
    begin("good", "--minutes 3 --calm 25")
    out, _ = switch("good2", 2)
    assert "another switch is under way" in out
    hub.wait_until_succeeds("! pgrep -f [f]leet.py", timeout=200)
    assert "GOOD" in hub.succeed("cat /tmp/out") and there() == starts() == new["good"]
    out, _ = switch(old, 0)
    assert there() == starts() == old
    hub.succeed(f"for s in {new['good']} {new['good2']}; do (fleet switch target --system $s --minutes 2 {quick} >/tmp/out.$(basename $s) 2>&1 && echo 0 >>/tmp/codes || echo $? >>/tmp/codes) & done; wait", timeout=300)
    codes = sorted(hub.succeed("cat /tmp/codes").split())
    print(hub.succeed("tail -n 5 /tmp/out.*"))
    assert codes == ["0", "2"], codes
    assert there() == starts() and there() in (new["good"], new["good2"])
    switch(old, 0)
    case("two at once: one is refused", began)

with subtest("somebody installs another system meanwhile: it is left"):
    began = time.monotonic()
    begin("good", "--minutes 3 --calm 60")
    target.execute(f"{new['good2']}/bin/switch-to-configuration test")
    hub.wait_until_succeeds("! pgrep -f [f]leet.py", timeout=200)
    out = hub.succeed("cat /tmp/out")
    print(out)
    assert "was cut" not in out and "somebody installed another system meanwhile" in out and there() == new["good2"] and starts() == old
    nothing_left()
    out, _ = switch("good", 2)
    assert "no sure way back" in out
    target.succeed(f"{old}/bin/switch-to-configuration test || [ $? = 4 ]")
    case("another system meanwhile: it is left alone, and the next switch is refused", began)

# From here to the next mark: the cases of the review of 5fe8d1e6.
def by_hand():
    """The system before again, whatever a case left."""
    hub.execute("pkill -9 -f [f]leet.py")
    target.execute(f"systemctl stop fleet-switch-back.timer || true; mount -o remount,rw /boot; nix-env -p /nix/var/nix/profiles/system --set {old}; {old}/bin/switch-to-configuration switch")
    target.succeed("rm -rf /run/fleet-switch /nix/var/fleet-switch /run/slow /run/systemd/system/web.service.d")
    assert there() == starts() == old


def boot_id():
    return target.succeed("cat /proc/sys/kernel/random/boot_id").strip()


with subtest("a second caller names the system that is still tried"):
    began = time.monotonic()
    begin("good", "--minutes 4 --calm 100")
    for more in ("", "--prepare"):
        out, _ = switch("good", 2, more=more)
        assert "another switch is under way" in out
    hub.succeed("fleet back target")
    hub.wait_until_succeeds("! pgrep -f [f]leet.py", timeout=100)
    assert there() == starts() == old
    case("the same system by a second caller: refused, not GOOD", began)
    by_hand()

with subtest("the timer is gone"):
    began = time.monotonic()
    begin("good", "--minutes 4 --calm 100")
    hub.succeed("pkill -9 -f [f]leet.py")
    target.succeed("systemctl stop fleet-switch-back.timer")
    assert "NOTHING brings it back by itself" in hub.succeed("fleet status target")
    out, _ = switch("good2", 2)
    assert "fleet back" in out
    hub.succeed("fleet back target")
    target.wait_until_succeeds("grep -x state=back /nix/var/fleet-switch/record", timeout=100)
    assert there() == starts() == old
    begin("good", "--minutes 4 --calm 100")
    target.succeed("systemctl stop fleet-switch-back.timer")
    hub.wait_until_succeeds("! pgrep -f [f]leet.py", timeout=100)
    assert "timer is gone" in hub.succeed("cat /tmp/out") and there() == starts() == old
    case("the timer is gone: `fleet back` works, and a caller notices", began)
    by_hand()

with subtest("cut while it stops units"):
    target.succeed("touch /run/slow")
    out, began = switch("stop-hangs", 1, minutes="1")
    assert there() == starts() == old
    target.succeed("systemctl is-active web.service slow.service")
    case("cut while it stops units: it goes back", began)
    by_hand()

with subtest("a boot loader that cannot be read"):
    out, began = switch("other-loader", 1)
    assert "GOOD:" not in out and there() == starts() == old
    case("a boot loader that cannot be read: it goes back", began)
    by_hand()

with subtest("somebody compares while it goes back"):
    began, boot = time.monotonic(), boot_id()
    begin("good", "--minutes 1")
    hub.succeed("pkill -9 -f [f]leet.py")
    target.succeed("systemd-run --unit=holder -E PATH=/run/current-system/sw/bin sh -c 'flock /run/nixos/switch-to-configuration.lock sleep 80'")
    out, _ = switch("good2", 2, more="--prepare")
    assert "another switch is under way" in out
    target.wait_until_succeeds("grep -x state=back /nix/var/fleet-switch/record", timeout=150)
    assert boot_id() == boot and there() == starts() == old
    case("somebody holds the lock when it goes back: it waits, and does not restart", began)
    by_hand()

with subtest("/boot turns read-only in the confirmation"):
    out, began = switch("boot-read-only", 3)
    assert "the next start would bring another one" in out and there() == old
    assert f"starts with: {new['boot-read-only']}" in hub.succeed("fleet status target")
    case("/boot turns read-only in the confirmation: an alarm, not 'back'", began)
    by_hand()

with subtest("a start with a system that nobody confirmed"):
    began = time.monotonic()
    begin("good", "--minutes 4 --calm 100")
    hub.succeed("pkill -9 -f [f]leet.py")
    target.succeed(f"nix-env -p /nix/var/nix/profiles/system --set {new['good']}; {new['good']}/bin/switch-to-configuration boot; sync")
    target.crash()
    target.start(allow_reboot=True)
    target.wait_for_unit("multi-user.target")
    reached()
    assert "state: alarm" in hub.succeed("fleet status target") and there() == new["good"]
    case("a start with a system that nobody confirmed: an alarm, not 'found well'", began)
    by_hand()

def choose(name):
    """As `nixos-rebuild boot` does."""
    target.succeed(f"nix-env -p /nix/var/nix/profiles/system --set {new[name]}; {new[name]}/bin/switch-to-configuration boot; sync")


for name in ("good2", "good"):
    with subtest(f"somebody chooses {name} for the next start, while good is tried"):
        began = time.monotonic()
        begin("good", "--minutes 1 --calm 100")
        hub.succeed("pkill -9 -f [f]leet.py")
        choose(name)
        target.wait_until_succeeds("grep -x state=left /nix/var/fleet-switch/record", timeout=150)
        out = hub.succeed("fleet status target")
        assert "which somebody chose meanwhile" in out and "was checked: its units run, and a neighbour" in out
        assert there() == old and starts() == new[name]
        nothing_left()
        case(f"somebody chose {name} for the next start: it goes back, and leaves that", began)
        by_hand()

with subtest("somebody chooses the next start after a restart in the middle"):
    began = time.monotonic()
    begin("good", "--minutes 4 --calm 100")
    hub.succeed("pkill -9 -f [f]leet.py")
    target.crash()
    target.start(allow_reboot=True)
    target.wait_for_unit("multi-user.target")
    choose("good2")
    reached()
    out = hub.succeed("fleet status target")
    assert "state: left" in out and "which somebody chose meanwhile" in out and "NOT checked" in out
    assert there() == old and starts() == new["good2"]
    case("the same after a restart in the middle: left alone too", began)
    by_hand()

with subtest("the system before is not well, another one was chosen, and the machine can be reached"):
    began, boot = time.monotonic(), boot_id()
    begin("good", "--minutes 1 --calm 100")
    hub.succeed("pkill -9 -f [f]leet.py")
    choose("good2")
    target.succeed("mkdir -p /run/systemd/system/web.service.d; printf '[Service]\\nExecStartPre=/run/current-system/sw/bin/false\\n' >/run/systemd/system/web.service.d/broken.conf; systemctl daemon-reload")
    target.wait_until_succeeds("grep -x state=alarm /nix/var/fleet-switch/record", timeout=300)
    assert "It can still be reached, so it does not restart" in hub.succeed("fleet status target")
    assert boot_id() == boot and there() == old and starts() == new["good2"]
    nothing_left()
    case("the system before is not well, another is chosen, the machine is reached: an alarm, no restart", began)
    by_hand()

with subtest("the same, but nobody reaches the machine"):
    began, boot = time.monotonic(), boot_id()
    begin("network-stays-broken", "--minutes 1 --calm 100")
    hub.succeed("pkill -9 -f [f]leet.py")
    choose("good2")
    # The network of the test goes; its own shell does not.
    target.wait_until_succeeds("grep -x state=going-back /nix/var/fleet-switch/record", timeout=100)
    hub.wait_until_succeeds("ssh -F /dev/null -o BatchMode=yes -o ConnectTimeout=5 -o HostKeyAlias=target root@$(tailscale ip -4 target) 'grep -x state=alarm /nix/var/fleet-switch/record'", timeout=500)
    restarted()
    second = boot_id()
    assert second != boot and there() == starts() == new["good2"]
    out = hub.succeed("fleet status target")
    assert "restarted, once, into" in out and "NOT checked" in out and "started anew" in out
    time.sleep(100)
    assert boot_id() == second, "it restarted again"
    case("the same, but nobody reaches the machine: one restart into the chosen one, and no second", began)
    by_hand()

def no_way_back(words):
    code, out = hub.execute("fleet back target 2>&1")
    print(out)
    assert code == 2 and words in out and "it goes back:" not in out, (code, out)


with subtest("the last step is killed after the disk says good, and before /run does"):
    began = time.monotonic()
    switch("good", 0)
    target.succeed("echo confirming >/run/fleet-switch/state; touch /run/fleet-switch/panic; echo 10 >/proc/sys/kernel/panic")
    no_way_back("nothing is under way: good: confirmed")
    target.succeed("grep -x good /run/fleet-switch/state")
    nothing_left()
    assert "fleet back" not in hub.succeed("fleet status target")
    no_way_back("nothing is under way: good: confirmed")
    assert there() == starts() == new["good"]
    case("killed after the disk says good: it stays good, and `fleet back` does nothing and says so", began)
    by_hand()

HOLD = "systemd-run --unit=holder -E PATH=/run/current-system/sw/bin flock /run/nixos/switch-to-configuration.lock sleep"

with subtest("somebody chooses another system while the confirmation waits"):
    began = time.monotonic()
    begin("good", "--minutes 4")
    target.succeed(f"{HOLD} 300")
    target.wait_until_succeeds("grep -x state=confirming /nix/var/fleet-switch/record", timeout=60)
    target.succeed(f"sleep 2; nix-env -p /nix/var/nix/profiles/system --set {new['good2']}; systemctl stop holder")
    hub.wait_until_succeeds("! pgrep -f [f]leet.py", timeout=200)
    print(hub.succeed("cat /tmp/out"))
    target.succeed("grep -x state=left /nix/var/fleet-switch/record")
    assert there() == old and target.succeed("readlink -f /nix/var/nix/profiles/system").strip() == new["good2"]
    case("another system is chosen while the confirmation waits: left alone", began)
    by_hand()

with subtest("somebody asks for the way back while it is confirmed"):
    began = time.monotonic()
    begin("good", "--minutes 4")
    target.succeed(f"{HOLD} 300")
    target.wait_until_succeeds("grep -x state=confirming /nix/var/fleet-switch/record", timeout=60)
    no_way_back("it is being confirmed right now")
    target.succeed("systemctl stop holder")
    hub.wait_until_succeeds("! pgrep -f [f]leet.py", timeout=100)
    assert "GOOD" in hub.succeed("cat /tmp/out") and there() == starts() == new["good"]
    nothing_left()
    case("`fleet back` while it is confirmed: refused, and it is confirmed", began)
    by_hand()

with subtest("the confirmation cannot get the lock"):
    began = time.monotonic()
    begin("good", "--minutes 4 --calm 15")
    target.succeed("echo 40 >/run/fleet-switch/limit", f"{HOLD} 120")
    target.wait_until_succeeds("grep -x state=confirming /nix/var/fleet-switch/record", timeout=60)
    waits = time.monotonic()
    target.wait_until_succeeds("! grep -x state=confirming /nix/var/fleet-switch/record", timeout=100)
    waits = time.monotonic() - waits
    assert 25 < waits < 55, waits
    hub.wait_until_succeeds("! pgrep -f [f]leet.py", timeout=250)
    print(hub.succeed("cat /tmp/out"))
    target.succeed("grep -x state=back /nix/var/fleet-switch/record")
    assert there() == starts() == old
    case(f"the lock is held for too long: the confirmation gives up in its own time ({waits:.0f} of 40 s), and it goes back", began)
    by_hand()
# The end of the review's cases.

with subtest("the system before does not get well: the machine restarts"):
    out, began = switch("network-stays-broken", 1, restarts=True)
    assert there() == old and starts() == old
    assert "The machine restarts" in target.succeed("cat /nix/var/fleet-switch/log")
    reached()
    case("the network stays broken after going back: the machine restarts", began)

with subtest("a machine that never restarts by itself"):
    out, began = switch("never-restarts", 3)
    target.succeed("grep -x state=alarm /nix/var/fleet-switch/record")
    assert there() == old and starts() == old
    target.crash()
    target.start(allow_reboot=True)
    target.wait_for_unit("multi-user.target")
    reached()
    case("the same where a restart is not allowed: an alarm, and no restart", began)

for name in ("panics", "kernel-hangs", "systemd-hangs"):
    with subtest(name):
        if name == "systemd-hangs":  # and no watchdog in the hardware
            target.succeed("rmmod i6300esb; [ ! -e /dev/watchdog0 ]")
        boot = target.succeed("cat /proc/sys/kernel/random/boot_id").strip()
        out, began = switch(name, 1, minutes="4", restarts=True)
        assert booted_since(boot) and there() == old and starts() == old
        reached()
        case(f"{name}: the machine restarts with the system before", began)

with subtest("a good one, and back to the one before"):
    before = generations()
    target.succeed("rmmod i6300esb")  # so the kernel's own watchdog is used, and has to go again
    out, began = switch("good", 0)
    assert "GOOD" in out and there() == starts() == new["good"]
    target.succeed("journalctl -b -g \"Using hardware watchdog.*Software Watchdog\"", "! lsmod | grep softdog")
    nothing_left()
    target.shutdown()
    target.start(allow_reboot=True)
    target.wait_for_unit("multi-user.target")
    assert there() == new["good"]
    reached()
    switch("good", 0)
    switch(old, 0)
    assert there() == starts() == old
    assert set(before) <= set(generations())
    target.succeed(*[f"[ -e {path} ]" for path in new.values()])
    case("a good one stays, also after a restart; nothing was deleted", began)

print(target.succeed("cat /nix/var/fleet-switch/log"))

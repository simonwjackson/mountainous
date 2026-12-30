# The voters lose their data while aka is off and yari has newer logins.
off(aka, "aka")
wait_holder("yari")
wait_ready("fuji")
log = save("on-yari")
voters = (rakku, yari, fuji)
for m in voters:
    m.succeed("systemctl stop etcd")
time.sleep(30)
for m in voters:
    m.succeed("rm -rf /var/lib/etcd/*")
on_(aka, "aka")
for m in (yari, fuji):
    m.succeed("systemctl stop vault-keeper-vault")
for m in voters:
    m.execute("systemctl start --no-block etcd")
time.sleep(12)
for m in (yari, fuji):
    m.succeed("systemctl start vault-keeper-vault")
with subtest("nobody starts a vault that the voters do not know"):
    time.sleep(40)
    look()
    assert answers() == []
    print(aka.fail("vault here"))
with subtest("the machine with the newest copy starts it by hand"):
    print(yari.succeed("vault here"))
    wait_holder("yari")
    wait_ready("aka")
    assert lost(log) == 0
